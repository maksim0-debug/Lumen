import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/address_models.dart';
import '../models/dtek_region.dart';
import 'app_logger.dart';
import 'dtek_house_parser.dart';
import 'emergency_status_parser.dart';
import 'emergency_status_service.dart';
import 'parser_service.dart';
import 'parser_transport_policy.dart';

/// Result returned from a single WebView-backed DTEK session bootstrap + optional AJAX call.
class DtekWebViewAddressResponse {
  final Map<String, List<String>>? streets;
  final Map<String, dynamic>? homeNumJson;
  final String? cekText;
  final String? csrfToken;
  final String? updateFact;
  final String? pageHtml;

  const DtekWebViewAddressResponse({
    this.streets,
    this.homeNumJson,
    this.cekText,
    this.csrfToken,
    this.updateFact,
    this.pageHtml,
  });
}

/// Fetches the DTEK city/street catalog (`DisconSchedule.streets`) and live
/// house-level outage statuses (`POST /ua/ajax` `method=getHomeNum`).
///
/// Strategy:
/// 1. Fast direct HTTP reusing `ParserService`'s captured session cookies, User-Agent, and CSRF token.
/// 2. Automatic `HeadlessInAppWebView` fallback when WAF/403/400/missing CSRF occurs, executing
///    the same-origin AJAX call inside the authenticated DTEK document and refreshing session metadata.
class DtekAddressService {
  static final Map<DtekRegion, DtekAddressService> _instances = {};

  factory DtekAddressService() =>
      DtekAddressService.forRegion(DtekRegion.krem);

  factory DtekAddressService.forRegion(DtekRegion region) =>
      _instances.putIfAbsent(
        region,
        () => DtekAddressService._internal(region: region),
      );

  DtekAddressService._internal({this.region = DtekRegion.krem})
      : _parser = ParserService.forRegion(region),
        _httpClientFactory = HttpClient.new,
        _webViewExecutor = null,
        _cacheFileFactory = (() => _defaultCacheFileFor(region)),
        _now = DateTime.now;

  @visibleForTesting
  DtekAddressService.forTesting({
    this.region = DtekRegion.krem,
    ParserService? parser,
    HttpClient Function()? httpClientFactory,
    Future<DtekWebViewAddressResponse> Function({
      String? city,
      String? street,
      bool includeStreets,
    })? webViewExecutor,
    Future<File> Function()? cacheFileFactory,
    DateTime Function()? now,
  })  : _parser = parser ??
            // ignore: invalid_use_of_visible_for_testing_member
            ParserService.forTesting(region: region),
        _httpClientFactory = httpClientFactory ?? HttpClient.new,
        _webViewExecutor = webViewExecutor,
        _cacheFileFactory = cacheFileFactory,
        _now = now ?? DateTime.now;

  static final Uri shutdownsUri = DtekRegionConfig.krem.shutdownsUri;
  static final Uri ajaxUri = DtekRegionConfig.krem.ajaxUri;

  static const Duration catalogTtl = Duration(hours: 24);
  static const Duration streetCacheTtl = Duration(seconds: 60);
  static const Duration httpTimeout = Duration(seconds: 15);
  static const Duration webViewTimeout = Duration(seconds: 40);

  final DtekRegion region;
  final ParserService _parser;
  final HttpClient Function() _httpClientFactory;
  final Future<DtekWebViewAddressResponse> Function({
    String? city,
    String? street,
    bool includeStreets,
  })? _webViewExecutor;
  final Future<File> Function()? _cacheFileFactory;
  final DateTime Function() _now;

  DtekRegionConfig get regionConfig => DtekRegionConfig.forRegion(region);
  Uri get targetShutdownsUri => regionConfig.shutdownsUri;
  Uri get targetAjaxUri => regionConfig.ajaxUri;

  Map<String, List<String>>? _memoryCatalog;
  DateTime? _catalogUpdatedAt;
  String _cachedCekText = '';

  final Map<String, ({Map<String, HouseOutageStatus> houses, DateTime at})>
      _streetCache = {};
  final Map<String, Future<Map<String, HouseOutageStatus>>> _inflightStreets =
      {};
  Future<Map<String, List<String>>>? _inflightCatalog;

  static Future<File> _defaultCacheFileFor(DtekRegion region) async {
    final dir = await getApplicationSupportDirectory();
    await dir.create(recursive: true);
    return File(p.join(dir.path, DtekRegionConfig.forRegion(region).streetsCacheFile));
  }

  /// Clears short-term in-memory street cache (e.g., on manual refresh).
  void clearStreetCache() => _streetCache.clear();

  /// Returns cached cities/streets immediately if available, or fetches from DTEK.
  Future<Map<String, List<String>>> fetchStreetsCatalog({
    bool forceRefresh = false,
  }) async {
    if (!forceRefresh) {
      if (_memoryCatalog != null &&
          _memoryCatalog!.isNotEmpty &&
          _catalogUpdatedAt != null &&
          _now().difference(_catalogUpdatedAt!) < catalogTtl) {
        return _memoryCatalog!;
      }
      final fromDisk = await _readCatalogFromDisk();
      if (fromDisk != null && fromDisk.streets.isNotEmpty) {
        _memoryCatalog = fromDisk.streets;
        _catalogUpdatedAt = fromDisk.updatedAt;
        if (_now().difference(fromDisk.updatedAt) < catalogTtl) {
          return _memoryCatalog!;
        }
      }
    }

    if (_inflightCatalog != null) return _inflightCatalog!;
    final task = _loadCatalogFromNetwork().whenComplete(() {
      _inflightCatalog = null;
    });
    _inflightCatalog = task;
    return task;
  }

  /// Fetches all houses and their current outage statuses for a `(city, street)` pair.
  Future<Map<String, HouseOutageStatus>> fetchHousesForStreet({
    required String city,
    required String street,
    bool forceRefresh = false,
  }) async {
    final effectiveCity = city.trim().isNotEmpty
        ? city
        : (regionConfig.fixedCityName ?? '');
    final key =
        '${region.id}|${effectiveCity.trim().toLowerCase()}|${street.trim().toLowerCase()}';
    if (!forceRefresh) {
      final cached = _streetCache[key];
      if (cached != null && _now().difference(cached.at) < streetCacheTtl) {
        return cached.houses;
      }
    }

    final existing = _inflightStreets[key];
    if (existing != null) return existing;

    final task =
        _fetchHousesInternal(city: effectiveCity, street: street).then((map) {
      if (map.isNotEmpty) {
        _streetCache[key] = (houses: map, at: _now());
      }
      return map;
    }).whenComplete(() {
      _inflightStreets.remove(key);
    });
    _inflightStreets[key] = task;
    return task;
  }

  /// Fetches the live [HouseOutageStatus] for a specific [SavedAddress].
  Future<HouseOutageStatus?> fetchStatusForAddress(
    SavedAddress address, {
    bool forceRefresh = false,
  }) async {
    final houses = await fetchHousesForStreet(
      city: address.city,
      street: address.street,
      forceRefresh: forceRefresh,
    );
    return DtekHouseParser.findHouseInStreetMap(houses, address.house);
  }

  Future<Map<String, List<String>>> _loadCatalogFromNetwork() async {
    if (_parser.isInteractiveChallengePaused(_now())) {
      if (_memoryCatalog != null && _memoryCatalog!.isNotEmpty) {
        return _memoryCatalog!;
      }
      throw const DtekVerificationRequiredException();
    }

    // 1. Try fast HTTP GET of shutdowns page or POST getStreets if session exists.
    try {
      final direct = await _tryDirectFetchCatalog();
      if (direct != null && direct.isNotEmpty) {
        await _persistCatalog(direct);
        return direct;
      }
    } on DtekVerificationRequiredException {
      if (_memoryCatalog != null && _memoryCatalog!.isNotEmpty) {
        return _memoryCatalog!;
      }
      rethrow;
    } catch (error) {
      AppLogger.w('Direct DTEK catalog fetch failed; falling back to WebView',
          tag: 'AddressService', error: error.runtimeType);
    }

    if (_parser.isInteractiveChallengePaused(_now())) {
      if (_memoryCatalog != null && _memoryCatalog!.isNotEmpty) {
        return _memoryCatalog!;
      }
      throw const DtekVerificationRequiredException();
    }

    // 2. Fallback to HeadlessInAppWebView to pass Incapsula WAF and read DisconSchedule.streets.
    final webResult = await _executeWebView(includeStreets: true);
    final streets = webResult.streets;
    if (streets != null && streets.isNotEmpty) {
      if (webResult.cekText != null && webResult.cekText!.isNotEmpty) {
        _cachedCekText = webResult.cekText!;
      }
      await _persistCatalog(streets);
      return streets;
    }

    // 3. Last resort: return stale disk cache if available rather than failing completely.
    if (_memoryCatalog != null && _memoryCatalog!.isNotEmpty) {
      return _memoryCatalog!;
    }
    throw StateError('Не вдалося завантажити довідник адрес ДТЕК');
  }

  Future<Map<String, HouseOutageStatus>> _fetchHousesInternal({
    required String city,
    required String street,
  }) async {
    if (_parser.isInteractiveChallengePaused(_now())) {
      throw const DtekVerificationRequiredException();
    }

    // 1. Fast path: direct HTTP POST /ua/ajax if we already have cookies & CSRF token.
    if (_parser.csrfToken != null &&
        _parser.cookieHeaderFor(targetAjaxUri).isNotEmpty) {
      try {
        final json = await _postGetHomeNumDirect(city: city, street: street);
        if (json != null) {
          return DtekHouseParser.parseGetHomeNumResponse(
            json,
            city: city,
            street: street,
            region: region,
            cekText: _cachedCekText,
            fetchedAt: _now().millisecondsSinceEpoch,
          );
        }
      } catch (error) {
        AppLogger.w(
            'Direct DTEK getHomeNum failed; switching to WebView session',
            tag: 'AddressService',
            error: error.runtimeType);
      }
    }

    // 2. Try bootstrapping session via direct HTTP GET /ua/shutdowns (works when WAF is quiet).
    try {
      final bootstrapped = await _tryDirectSessionBootstrap();
      if (bootstrapped) {
        final json = await _postGetHomeNumDirect(city: city, street: street);
        if (json != null) {
          return DtekHouseParser.parseGetHomeNumResponse(
            json,
            city: city,
            street: street,
            region: region,
            cekText: _cachedCekText,
            fetchedAt: _now().millisecondsSinceEpoch,
          );
        }
      }
    } on DtekVerificationRequiredException {
      rethrow;
    } catch (error) {
      AppLogger.d('Direct session bootstrap unavailable (${error.runtimeType})',
          tag: 'AddressService');
    }

    if (_parser.isInteractiveChallengePaused(_now())) {
      throw const DtekVerificationRequiredException();
    }

    // 3. Full HeadlessInAppWebView fallback: passes Incapsula and executes AJAX in-page.
    final needsCatalog = _memoryCatalog == null ||
        _memoryCatalog!.isEmpty ||
        _catalogUpdatedAt == null ||
        _now().difference(_catalogUpdatedAt!) >= catalogTtl;
    final webResult = await _executeWebView(
      city: city,
      street: street,
      includeStreets: needsCatalog,
    );
    if (webResult.streets != null && webResult.streets!.isNotEmpty) {
      unawaited(_persistCatalog(webResult.streets!));
    }
    if (webResult.cekText != null && webResult.cekText!.isNotEmpty) {
      _cachedCekText = webResult.cekText!;
    }
    final json = webResult.homeNumJson;
    if (json == null) {
      throw StateError('Не вдалося отримати дані про будинки від ДТЕК');
    }
    return DtekHouseParser.parseGetHomeNumResponse(
      json,
      city: city,
      street: street,
      region: region,
      cekText: _cachedCekText,
      fetchedAt: _now().millisecondsSinceEpoch,
    );
  }

  /// Builds `application/x-www-form-urlencoded` body matching jQuery `$.post` for `getHomeNum`.
  @visibleForTesting
  static String buildGetHomeNumFormBody({
    required String city,
    required String street,
    String houseNum = '',
    String updateFact = '',
  }) {
    final pairs = <(String, String)>[
      ('method', 'getHomeNum'),
      ('data[0][name]', 'city'),
      ('data[0][value]', city),
      ('data[1][name]', 'street'),
      ('data[1][value]', street),
      ('data[2][name]', 'house_num'),
      ('data[2][value]', houseNum),
      ('data[3][name]', 'updateFact'),
      ('data[3][value]', updateFact),
    ];
    return pairs
        .map((pair) =>
            '${Uri.encodeQueryComponent(pair.$1)}=${Uri.encodeQueryComponent(pair.$2)}')
        .join('&');
  }

  Future<Map<String, List<String>>?> _tryDirectFetchCatalog() async {
    // Try POST method=getStreets if session is already warm.
    if (_parser.csrfToken != null &&
        _parser.cookieHeaderFor(targetAjaxUri).isNotEmpty) {
      final json = await _postAjaxDirect('method=getStreets');
      if (json != null &&
          json['result'] == true &&
          (json['streets'] is Map || json['streets'] is List)) {
        final parsed = DtekHouseParser.parseStreetsMap(
          json,
          fixedCityName: regionConfig.fixedCityName,
        );
        if (parsed.isNotEmpty) return parsed;
      }
    }

    // Try direct GET of shutdowns HTML.
    final html = await _getShutdownsHtmlDirect();
    if (html == null) return null;
    final streets = DtekHouseParser.extractStreetsCatalogFromHtml(
      html,
      fixedCityName: regionConfig.fixedCityName,
    );
    return streets.isNotEmpty ? streets : null;
  }

  Future<bool> _tryDirectSessionBootstrap() async {
    final html = await _getShutdownsHtmlDirect();
    if (html == null) return false;
    final streets = DtekHouseParser.extractStreetsCatalogFromHtml(
      html,
      fixedCityName: regionConfig.fixedCityName,
    );
    if (streets.isNotEmpty &&
        (_memoryCatalog == null || _memoryCatalog!.isEmpty)) {
      unawaited(_persistCatalog(streets));
    }
    return _parser.csrfToken != null &&
        _parser.cookieHeaderFor(targetAjaxUri).isNotEmpty;
  }

  Future<String?> _getShutdownsHtmlDirect() async {
    final client = _httpClientFactory()
      ..userAgent = _parser.httpUserAgent ?? _parser.fallbackHttpUserAgent
      ..connectionTimeout = const Duration(seconds: 10);
    try {
      return await (() async {
        final request = await client.getUrl(targetShutdownsUri);
        request.headers
            .set('Accept', 'text/html,application/xhtml+xml,*/*;q=0.8');
        request.headers.set('Accept-Language', 'uk-UA,uk;q=0.9,en;q=0.7');
        request.headers.set('Cache-Control', 'no-cache, no-store');
        final cookies = _parser.cookieHeaderFor(targetShutdownsUri);
        if (cookies.isNotEmpty) request.headers.set('Cookie', cookies);
        final response = await request.close();
        if (response.statusCode != 200) return null;
        final bytes = <int>[];
        await for (final chunk in response) {
          if (bytes.length + chunk.length > 4 * 1024 * 1024) return null;
          bytes.addAll(chunk);
        }
        final html = utf8.decode(bytes, allowMalformed: true);
        final protection = ParserProtection.classify(html);
        if (protection == ParserPageProtection.interactiveChallenge) {
          _parser.markInteractiveChallengeRequired(
            reason: 'address_http_interactive_challenge',
            now: _now(),
          );
          throw const DtekVerificationRequiredException();
        }
        if (protection != ParserPageProtection.none) {
          return null;
        }
        _parser.updateCookiesFromHttp(response.cookies, targetShutdownsUri);
        _parser.capturePageMetadata(html);
        unawaited(_observeRegionalEmergency(html));
        return html;
      })()
          .timeout(httpTimeout);
    } finally {
      client.close(force: true);
    }
  }

  Future<Map<String, dynamic>?> _postGetHomeNumDirect({
    required String city,
    required String street,
  }) {
    final body = buildGetHomeNumFormBody(
      city: city.trim().isNotEmpty ? city : (regionConfig.fixedCityName ?? ''),
      street: street,
      updateFact: _parser.lastUpdateFact ?? '',
    );
    return _postAjaxDirect(body);
  }

  Future<Map<String, dynamic>?> _postAjaxDirect(String formBody) async {
    final csrf = _parser.csrfToken;
    final cookies = _parser.cookieHeaderFor(targetAjaxUri);
    if (csrf == null || csrf.isEmpty || cookies.isEmpty) return null;

    final client = _httpClientFactory()
      ..userAgent = _parser.httpUserAgent ?? _parser.fallbackHttpUserAgent
      ..connectionTimeout = const Duration(seconds: 10);
    try {
      return await (() async {
        final request = await client.postUrl(targetAjaxUri);
        request.headers
            .set('Accept', 'application/json, text/javascript, */*; q=0.01');
        request.headers.set('Accept-Language', 'uk-UA,uk;q=0.9,en;q=0.7');
        request.headers.set(
            'Content-Type', 'application/x-www-form-urlencoded; charset=UTF-8');
        request.headers.set('X-Requested-With', 'XMLHttpRequest');
        request.headers.set('X-CSRF-Token', csrf);
        request.headers.set('Origin', regionConfig.origin);
        request.headers.set('Referer', targetShutdownsUri.toString());
        request.headers.set('Cookie', cookies);

        final encoded = utf8.encode(formBody);
        request.contentLength = encoded.length;
        request.add(encoded);

        final response = await request.close();
        if (response.statusCode == 403 || response.statusCode == 400) {
          _parser.clearSessionCookies();
          return null;
        }
        if (response.statusCode != 200) return null;

        final bytes = <int>[];
        await for (final chunk in response) {
          if (bytes.length + chunk.length > 4 * 1024 * 1024) return null;
          bytes.addAll(chunk);
        }
        _parser.updateCookiesFromHttp(response.cookies, targetAjaxUri);
        final text = utf8.decode(bytes, allowMalformed: true).trim();
        if (!text.startsWith('{')) return null;
        final decoded = jsonDecode(text);
        if (decoded is! Map<String, dynamic> || decoded['result'] != true) {
          return null;
        }
        return decoded;
      })()
          .timeout(httpTimeout);
    } finally {
      client.close(force: true);
    }
  }

  Future<DtekWebViewAddressResponse> _executeWebView({
    String? city,
    String? street,
    bool includeStreets = false,
  }) async {
    if (_webViewExecutor != null) {
      return _webViewExecutor!(
        city: city,
        street: street,
        includeStreets: includeStreets,
      );
    }

    WebViewEnvironment? environment;
    try {
      environment = await _parser.getSharedWebViewEnvironment();
    } catch (error) {
      AppLogger.w('Cannot obtain shared WebViewEnvironment for address lookup',
          tag: 'AddressService', error: error);
    }

    final completer = Completer<DtekWebViewAddressResponse>();
    late final HeadlessInAppWebView webView;
    Timer? deadline;
    var closed = false;
    var running = false;
    var disposed = false;
    var generation = 0;

    Future<void> disposeWebView() async {
      if (!running || disposed) return;
      disposed = true;
      try {
        await webView.dispose().timeout(const Duration(seconds: 5));
      } catch (_) {}
    }

    void finish(DtekWebViewAddressResponse response) {
      if (closed) return;
      closed = true;
      generation++;
      deadline?.cancel();
      if (!completer.isCompleted) {
        completer.complete(response);
      }
    }

    void fail(Object error) {
      if (closed) return;
      closed = true;
      generation++;
      deadline?.cancel();
      if (!completer.isCompleted) {
        completer.completeError(error);
      }
    }

    Future<void> handlePageReady(
      InAppWebViewController controller,
      WebUri? url,
    ) async {
      if (closed ||
          url == null ||
          !ParserFetchPolicy.isScheduleUrl(
              Uri.parse(url.toString()), targetShutdownsUri)) {
        return;
      }
      final token = ++generation;
      for (var attempt = 0; attempt < 30 && !closed && token == generation; attempt++) {
        try {
          final probe = await controller.evaluateJavascript(source: '''
(() => {
  const csrf = document.querySelector('meta[name="csrf-token"]')?.getAttribute('content') || '';
  const hasSchedule = typeof DisconSchedule !== 'undefined' && DisconSchedule.streets && (
    Array.isArray(DisconSchedule.streets)
      ? DisconSchedule.streets.length > 0
      : Object.keys(DisconSchedule.streets).length > 0
  );
  const updateFact = (typeof DisconSchedule !== 'undefined' && DisconSchedule.fact && DisconSchedule.fact.update)
    ? String(DisconSchedule.fact.update)
    : (document.querySelector('input[name="updateFact"]')?.value || '');
  const cekText = (typeof DisconSchedule !== 'undefined' && typeof DisconSchedule.cekText === 'string')
    ? DisconSchedule.cekText : '';
  const isChallenge = !!document.querySelector('script[src*="_Incapsula_Resource"], iframe[src*="_Incapsula_Resource"]');
  const isInteractive = !!document.querySelector('.h-captcha, #h-captcha, [data-hcaptcha-widget-id], .g-recaptcha, .cf-turnstile, script[src*="hcaptcha.com"], iframe[src*="hcaptcha.com"], script[src*="recaptcha"], iframe[src*="recaptcha"], script[src*="turnstile"]')
    || /additional security check is required|verify that an actual human|just click the checkbox above/i.test(document.body?.innerText || '');
  return JSON.stringify({ ready: hasSchedule && csrf.length > 0, csrf, updateFact, cekText, isChallenge, isInteractive });
})()
''').timeout(const Duration(seconds: 5));
          if (closed || token != generation) return;
          final state = _decodeJsJson(probe);
          if (state != null && state['isInteractive'] == true) {
            _parser.markInteractiveChallengeRequired(
              reason: 'address_webview_interactive_challenge',
              now: _now(),
            );
            fail(const DtekVerificationRequiredException());
            return;
          }
          if (state == null || state['ready'] != true) {
            await Future<void>.delayed(const Duration(milliseconds: 500));
            continue;
          }

          final csrf = state['csrf'] as String? ?? '';
          final updateFact = state['updateFact'] as String? ?? '';
          final cekText = state['cekText'] as String? ?? '';

          // Opportunistically capture oblast-level emergency modal while the
          // live DTEK page is already loaded in WebView.
          String? pageHtml;
          try {
            final rawHtml = await controller
                .evaluateJavascript(source: 'document.documentElement.outerHTML')
                .timeout(const Duration(seconds: 3));
            if (rawHtml is String && rawHtml.isNotEmpty) {
              pageHtml = rawHtml;
              unawaited(_observeRegionalEmergency(rawHtml));
            }
          } catch (_) {}

          // Capture session cookies & UA for fast subsequent direct HTTP requests.
          try {
            final cookies =
                await CookieManager.instance(webViewEnvironment: environment)
                    .getCookies(url: WebUri(targetShutdownsUri.toString()))
                    .timeout(const Duration(seconds: 2));
            final ua = await controller
                .evaluateJavascript(source: 'navigator.userAgent')
                .timeout(const Duration(seconds: 2));
            _parser.replaceSessionFromWebView(
              cookies: cookies,
              origin: targetShutdownsUri,
              userAgent: ua is String ? ua : null,
              csrfToken: csrf,
              updateFact: updateFact,
            );
          } catch (_) {}

          Map<String, List<String>>? streets;
          if (includeStreets) {
            final rawStreets = await controller
                .evaluateJavascript(
                    source: 'JSON.stringify(DisconSchedule.streets)')
                .timeout(const Duration(seconds: 8));
            final decodedStreets = _decodeJsValue(rawStreets);
            if (decodedStreets != null) {
              streets = DtekHouseParser.parseStreetsMap(
                decodedStreets,
                fixedCityName: regionConfig.fixedCityName,
              );
            }
          }

          Map<String, dynamic>? homeNumJson;
          if (city != null) {
            final formBody = buildGetHomeNumFormBody(
              city: city,
              street: street ?? '',
              updateFact: updateFact,
            );
            final ajaxCall = await controller.callAsyncJavaScript(
              functionBody: '''
const resp = await fetch('/ua/ajax', {
  method: 'POST',
  credentials: 'same-origin',
  headers: {
    'Accept': 'application/json, text/javascript, */*; q=0.01',
    'Content-Type': 'application/x-www-form-urlencoded; charset=UTF-8',
    'X-Requested-With': 'XMLHttpRequest',
    'X-CSRF-Token': csrf
  },
  body: body
});
if (!resp.ok) {
  return JSON.stringify({ error: 'HTTP ' + resp.status });
}
return await resp.text();
''',
              arguments: {'csrf': csrf, 'body': formBody},
            ).timeout(const Duration(seconds: 15));

            if (closed || token != generation) return;
            final decodedAjax = _decodeJsJson(ajaxCall?.value);
            if (decodedAjax != null && decodedAjax['result'] == true) {
              homeNumJson = decodedAjax;
            }
          }

          finish(DtekWebViewAddressResponse(
            streets: streets,
            homeNumJson: homeNumJson,
            cekText: cekText,
            csrfToken: csrf,
            updateFact: updateFact,
            pageHtml: pageHtml,
          ));
          return;
        } catch (error) {
          AppLogger.d('Address WebView poll attempt failed: ${error.runtimeType}',
              tag: 'AddressService');
          await Future<void>.delayed(const Duration(milliseconds: 500));
        }
      }
      if (!closed && token == generation) {
        fail(TimeoutException('DTEK page did not initialize DisconSchedule'));
      }
    }

    webView = HeadlessInAppWebView(
      webViewEnvironment: environment,
      initialSettings: InAppWebViewSettings(
        javaScriptEnabled: true,
        isInspectable: kDebugMode,
        incognito: false,
        cacheEnabled: true,
        domStorageEnabled: true,
        databaseEnabled: true,
      ),
      onWebViewCreated: (controller) async {
        if (closed) return;
        try {
          await controller.loadUrl(
            urlRequest: URLRequest(url: WebUri(targetShutdownsUri.toString())),
          );
        } catch (error) {
          fail(error);
        }
      },
      onLoadStop: (controller, url) => unawaited(handlePageReady(controller, url)),
      onReceivedError: (_, request, error) {
        if (closed ||
            request.isForMainFrame != true ||
            error.type == WebResourceErrorType.CANCELLED) {
          return;
        }
        fail(HttpException('WebView network error: ${error.type}'));
      },
    );

    deadline = Timer(webViewTimeout, () {
      fail(TimeoutException('DTEK address WebView timed out', webViewTimeout));
    });

    try {
      unawaited(webView.run().then((_) async {
        running = true;
        if (closed) await disposeWebView();
      }, onError: (Object error) {
        fail(error);
      }));
      return await completer.future;
    } finally {
      closed = true;
      deadline.cancel();
      await disposeWebView();
    }
  }

  Future<void> _observeRegionalEmergency(String html) async {
    try {
      final nowMs = _now().millisecondsSinceEpoch;
      final observation = EmergencyStatusParser.parseObservation(
        html,
        nowMs,
        region: region,
      );
      if (observation != null && observation.isValidAt(nowMs)) {
        final service = EmergencyStatusService();
        if (!observation.active) {
          // Address lookups only fetch `/ua/shutdowns`, which may display a
          // maintenance modal while an active emergency notice lives on `/ua`.
          // Do not clear an already fresh active emergency from this partial check.
          final current = await service.read(region: region);
          if (current.active == true && current.isFreshAt(nowMs)) {
            return;
          }
        }
        await service.observe(observation, now: nowMs);
      }
    } catch (error) {
      AppLogger.d(
          'Cannot observe regional emergency from address page (${error.runtimeType})',
          tag: 'AddressService');
    }
  }

  static dynamic _decodeJsValue(dynamic raw) {
    dynamic current = raw;
    for (var i = 0; i < 2 && current is String; i++) {
      final trimmed = current.trim();
      if (trimmed.isEmpty) return null;
      try {
        current = jsonDecode(trimmed);
      } catch (_) {
        return null;
      }
    }
    return current;
  }

  static Map<String, dynamic>? _decodeJsJson(dynamic raw) {
    final decoded = _decodeJsValue(raw);
    return decoded is Map<String, dynamic> ? decoded : null;
  }

  Future<({Map<String, List<String>> streets, DateTime updatedAt})?>
      _readCatalogFromDisk() async {
    final factory = _cacheFileFactory;
    if (factory == null) return null;
    try {
      final file = await factory();
      if (!await file.exists()) return null;
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map<String, dynamic>) return null;
      final updatedAtMs = decoded['updatedAt'];
      if (updatedAtMs is! int || updatedAtMs <= 0) return null;
      final streets = DtekHouseParser.parseStreetsMap(
        decoded['streets'],
        fixedCityName: regionConfig.fixedCityName,
      );
      if (streets.isEmpty) return null;
      return (
        streets: streets,
        updatedAt: DateTime.fromMillisecondsSinceEpoch(updatedAtMs),
      );
    } catch (error) {
      AppLogger.w('Cannot read cached DTEK streets catalog',
          tag: 'AddressService', error: error.runtimeType);
      return null;
    }
  }

  Future<void> _persistCatalog(Map<String, List<String>> streets) async {
    final now = _now();
    _memoryCatalog = streets;
    _catalogUpdatedAt = now;
    final factory = _cacheFileFactory;
    if (factory == null) return;
    try {
      final file = await factory();
      final staging = File('${file.path}.$pid.tmp');
      final payload = jsonEncode({
        'v': 1,
        'updatedAt': now.millisecondsSinceEpoch,
        'streets': streets,
      });
      await staging.writeAsString(payload, flush: true);
      await staging.rename(file.path);
    } catch (error) {
      AppLogger.w('Cannot persist DTEK streets catalog',
          tag: 'AddressService', error: error.runtimeType);
    }
  }
}
