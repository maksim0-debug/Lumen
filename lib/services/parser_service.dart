import 'dart:async';
import 'dart:convert';
import 'dart:io' hide Cookie;
import 'dart:io' as io show Cookie;
import 'package:flutter/foundation.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'parser_transport_policy.dart';
import '../models/dtek_region.dart';
import '../models/emergency_status.dart';
import 'emergency_status_parser.dart';
import 'emergency_status_service.dart';
import 'dtek_house_parser.dart';
import 'dtek_snapshot.dart';
import '../models/schedule_status.dart';
import 'app_logger.dart';
import 'history_service.dart';
import 'android_fetch_diagnostics.dart';
import 'android_fetch_coordinator.dart';
import 'package:lumen_android_diagnostics/lumen_android_diagnostics.dart';

part 'parser_transport.dart';

/// Raised when DTEK requires a human to complete an interactive WAF/CAPTCHA check.
class DtekVerificationRequiredException implements Exception {
  final String message;
  const DtekVerificationRequiredException([
    this.message = 'Сайт ДТЕК вимагає ручної перевірки безпеки (CAPTCHA)',
  ]);

  @override
  String toString() => 'DtekVerificationRequiredException: $message';
}

/// Tracks whether automated DTEK fetches are paused pending manual user verification.
@immutable
class DtekVerificationState {
  final bool required;
  final DateTime? detectedAt;
  final DateTime? resumeAfter;
  final String? reason;

  const DtekVerificationState({
    this.required = false,
    this.detectedAt,
    this.resumeAfter,
    this.reason,
  });

  bool isPausedAt(DateTime now) =>
      required && resumeAfter != null && now.isBefore(resumeAfter!);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DtekVerificationState &&
          required == other.required &&
          detectedAt == other.detectedAt &&
          resumeAfter == other.resumeAfter &&
          reason == other.reason;

  @override
  int get hashCode => Object.hash(required, detectedAt, resumeAfter, reason);
}

class ParserFetchResult {
  final Map<String, FullSchedule> schedules;
  final String? html;
  final EmergencyObservation? emergency;
  final bool interactiveChallengeRequired;
  bool? get isEmergency => emergency?.active;
  const ParserFetchResult(
    this.schedules,
    this.html, {
    this.emergency,
    this.interactiveChallengeRequired = false,
  });

  /// Preserve a status-only response when a schedule fallback succeeds.
  ParserFetchResult retainEmergencyFrom(ParserFetchResult? earlier) {
    final observation = earlier?.emergency;
    if (observation == null ||
        (emergency != null &&
            emergency!.observedAt >= observation.observedAt)) {
      return this;
    }
    // Both payloads are canonical exports. Replace their metadata rather than
    // attaching two contradictory observations after a cached HTTP retry.
    final payload = (html ?? '').replaceAll(
        RegExp(
            r'<script id="lumen-emergency" type="application/json">.*?</script>',
            dotAll: true),
        '');
    return ParserFetchResult(
        schedules,
        '$payload<script id="lumen-emergency" type="application/json">'
        '${jsonEncode(observation.toTransport()).replaceAll('<', r'\u003c')}</script>',
        emergency: observation,
        interactiveChallengeRequired: interactiveChallengeRequired);
  }
}

class ParserSession {
  final ParserCookieJar cookies = ParserCookieJar();
  String? httpUserAgent;
  String? csrfToken;
  String? lastUpdateFact;
  DtekVerificationState verification = const DtekVerificationState();
  final StreamController<DtekVerificationState> verificationController =
      StreamController<DtekVerificationState>.broadcast();

  void setVerification(DtekVerificationState next) {
    if (verification == next) return;
    verification = next;
    if (!verificationController.isClosed) {
      verificationController.add(next);
    }
  }
}

class ParserService {
  static final Map<DtekRegion, ParserSession> _sessions = {};
  static ParserSession _sessionFor(DtekRegion region) =>
      _sessions.putIfAbsent(region, ParserSession.new);

  static final Map<DtekRegion, ParserService> _instances = {};
  static final Map<DtekRegion, ParserService> _backgroundInstances = {};

  factory ParserService() => ParserService.forRegion(DtekRegion.krem);

  factory ParserService.background() =>
      ParserService.backgroundForRegion(DtekRegion.krem);

  factory ParserService.forRegion(DtekRegion region) =>
      _instances.putIfAbsent(
        region,
        () => ParserService._internal(region: region),
      );

  factory ParserService.backgroundForRegion(DtekRegion region) =>
      _backgroundInstances.putIfAbsent(
        region,
        () => ParserService._internal(
          region: region,
          policy: ParserFetchPolicy.background,
        ),
      );

  ParserService._internal({
    this.region = DtekRegion.krem,
    ParserFetchPolicy policy = const ParserFetchPolicy(),
  })  : _policy = policy,
        _target = DtekRegionConfig.forRegion(region).shutdownsUri,
        _homeTarget = DtekRegionConfig.forRegion(region).homeUri,
        _windows = Platform.isWindows,
        _httpClientFactory = HttpClient.new,
        _environmentFactory = null,
        _session = _sessionFor(region),
        _coordinator = Platform.isAndroid
            ? AndroidFetchCoordinator(() => HistoryService().database)
            : null,
        _networkAvailable =
            Platform.isAndroid ? _androidNetworkAvailable : null;

  @visibleForTesting
  ParserService.forTesting({
    this.region = DtekRegion.krem,
    Uri? target,
    Uri? homeTarget,
    ParserFetchPolicy policy = const ParserFetchPolicy(),
    bool windows = false,
    HttpClient Function()? httpClientFactory,
    Future<WebViewEnvironment?> Function()? environmentFactory,
    AndroidFetchCoordinator? coordinator,
    Future<bool?> Function()? networkAvailable,
    ParserSession? session,
  })  : _policy = policy,
        _target = target ?? DtekRegionConfig.forRegion(region).shutdownsUri,
        _homeTarget = homeTarget,
        _windows = windows,
        _httpClientFactory = httpClientFactory ?? HttpClient.new,
        _environmentFactory = environmentFactory,
        _session = session ?? ParserSession(),
        _coordinator = coordinator,
        _networkAvailable = networkAvailable;

  final DtekRegion region;
  final AndroidFetchCoordinator? _coordinator;
  final Future<bool?> Function()? _networkAvailable;
  final ParserFetchPolicy _policy;
  final Uri _target;
  final Uri? _homeTarget;
  final bool _windows;
  final HttpClient Function() _httpClientFactory;
  final Future<WebViewEnvironment?> Function()? _environmentFactory;
  final ParserSession _session;
  Future<WebViewEnvironment?>? _environment;
  DateTime? _retryNotBefore;

  DtekRegionConfig get regionConfig => DtekRegionConfig.forRegion(region);

  ParserCookieJar get _cookies => _session.cookies;
  String? get _httpUserAgent => _session.httpUserAgent;
  set _httpUserAgent(String? value) => _session.httpUserAgent = value;

  static const Duration defaultInteractiveChallengeCooldown =
      Duration(minutes: 30);

  Uri get targetUri => _target;
  Uri? get homeTargetUri => _homeTarget;
  String? get httpUserAgent => _session.httpUserAgent;
  String? get csrfToken => _session.csrfToken;
  String? get lastUpdateFact => _session.lastUpdateFact;
  String get fallbackHttpUserAgent => _fallbackHttpUserAgent;
  DtekVerificationState get verificationState => _session.verification;
  bool get isVerificationRequired => _session.verification.required;
  Stream<DtekVerificationState> get verificationChanges =>
      _session.verificationController.stream;

  bool isInteractiveChallengePaused([DateTime? now]) =>
      _session.verification.isPausedAt(now ?? DateTime.now());

  void markInteractiveChallengeRequired({
    String? reason,
    Duration cooldown = defaultInteractiveChallengeCooldown,
    DateTime? now,
  }) {
    final timestamp = now ?? DateTime.now();
    _session.setVerification(DtekVerificationState(
      required: true,
      detectedAt: timestamp,
      resumeAfter: timestamp.add(cooldown),
      reason: reason,
    ));
  }

  void clearInteractiveChallenge() {
    _session.setVerification(const DtekVerificationState());
  }

  /// Accepts a schedule page that a human manually verified in a visible WebView.
  Future<ParserFetchResult> completeInteractiveVerification({
    required String rawJson,
    required String html,
    required List<Cookie> cookies,
    String? userAgent,
    int? observedAt,
    EmergencyStatusService? emergencyService,
    Future<void> Function(DtekSnapshot)? persistSchedules,
  }) async {
    replaceSessionFromWebView(
      cookies: cookies,
      origin: _target,
      userAgent: userAgent,
    );
    final effectiveObservedAt =
        observedAt ?? DateTime.now().millisecondsSinceEpoch;
    final primaryEmergency = EmergencyStatusParser.parseObservation(
      html,
      effectiveObservedAt,
      region: region,
    );
    EmergencyObservation? resolvedEmergency = primaryEmergency;
    if (_homeTarget != null &&
        (primaryEmergency == null ||
            !primaryEmergency.active ||
            primaryEmergency.isPossible)) {
      final homeEmergency =
          await _fetchHomeEmergencyViaHttp(null, const Duration(seconds: 6));
      resolvedEmergency = EmergencyStatusParser.mergeObservations(
        primaryEmergency,
        homeEmergency,
      );
    }
    final result = await parseFetchedPage(
      rawJson,
      originalHtml: html,
      observedAt: effectiveObservedAt,
      emergencyOverride: resolvedEmergency,
      emergencyService: emergencyService,
      persistSchedules: persistSchedules,
    );
    if (result.schedules.isNotEmpty || result.emergency != null) {
      clearInteractiveChallenge();
    }
    return result;
  }

  String cookieHeaderFor(Uri uri) => _cookies.header(uri, DateTime.now());

  void updateCookiesFromHttp(List<io.Cookie> cookies, Uri origin) =>
      _cookies.updateFromHttp(cookies, origin, DateTime.now());

  void replaceSessionFromWebView({
    required List<Cookie> cookies,
    required Uri origin,
    String? userAgent,
    String? csrfToken,
    String? updateFact,
  }) {
    _cookies.replaceFromWebView(cookies, origin, DateTime.now());
    if (userAgent != null && userAgent.isNotEmpty) {
      _session.httpUserAgent = userAgent;
    }
    if (csrfToken != null && csrfToken.isNotEmpty) {
      _session.csrfToken = csrfToken;
    }
    if (updateFact != null && updateFact.isNotEmpty) {
      _session.lastUpdateFact = updateFact;
    }
  }

  void clearSessionCookies() {
    _cookies.clearForOrigin(_target);
    _session.csrfToken = null;
  }

  void capturePageMetadata(String? html) {
    if (html == null || html.isEmpty) return;
    final token = DtekHouseParser.extractCsrfToken(html);
    if (token != null) _session.csrfToken = token;
    final updateFact = DtekHouseParser.extractUpdateFact(html);
    if (updateFact != null) _session.lastUpdateFact = updateFact;
  }

  Future<WebViewEnvironment?> getSharedWebViewEnvironment() =>
      _getWebViewEnvironment();

  // Preserve the pre-refactor HTTP identity before a native browser session is
  // available. A captured navigator.userAgent takes precedence for that session.
  static const String _fallbackHttpUserAgent =
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36';

  static const List<String> allGroups = DtekRegionConfig.kremStaticGroups;

  /// Returns a numerically sorted copy of [groups] (`GPV2.1 < GPV10.1 < GPV60.1`).
  static List<String> sortGroupIds(Iterable<String> groups) {
    final sorted = groups.toList()..sort(compareGroupIds);
    return sorted;
  }

  /// Returns the next or previous group in the cycle based on [direction] (+1 next, -1 previous).
  static String cycleGroup(String currentGroup, int direction) =>
      cycleGroupFor(allGroups, currentGroup, direction);

  /// Region-safe cyclic group switcher operating on any ordered [groups] list.
  static String cycleGroupFor(
    List<String> groups,
    String currentGroup,
    int direction,
  ) {
    if (direction == 0 || groups.isEmpty) return currentGroup;
    final currentIndex = groups.indexOf(currentGroup);
    final validIndex = currentIndex == -1 ? 0 : currentIndex;
    final newIndex = (validIndex + direction) % groups.length;
    final targetIndex = newIndex < 0 ? newIndex + groups.length : newIndex;
    return groups[targetIndex];
  }

  Future<ParserFetchResult>? _ongoingFetch;
  String? _ongoingDiagnosticId;
  bool _ignoreNextVerificationHold = false;

  Future<void> init() async {}

  /// Allows the next single fetch attempt to proceed even while the automatic
  /// interactive-CAPTCHA backoff hold is active (for explicit manual refresh).
  void allowNextFetchDuringVerificationHold() {
    _ignoreNextVerificationHold = true;
  }

  Future<Map<String, FullSchedule>> fetchAllSchedules() async {
    return (await fetchSnapshot()).schedules;
  }

  /// HTML and schedules belong to the same completed fetch, including coalesced callers.
  Future<ParserFetchResult> fetchSnapshot() =>
      AndroidFetchDiagnostics.instance.run(
        source: 'parser_direct',
        execution: _policy.isBackground ? 'background_parser' : 'main_parser',
        action: () {
          final ignoreHold = _ignoreNextVerificationHold;
          _ignoreNextVerificationHold = false;
          return _fetchSnapshot(ignoreVerificationHold: ignoreHold);
        },
      );

  Future<ParserFetchResult> fetchSnapshotIgnoringVerificationHold() {
    allowNextFetchDuringVerificationHold();
    return fetchSnapshot();
  }

  Future<ParserFetchResult> _fetchSnapshot({
    required bool ignoreVerificationHold,
  }) async {
    if (!ignoreVerificationHold && isInteractiveChallengePaused()) {
      AndroidFetchDiagnostics.current?.event(
        'fetch_skipped_verification_hold',
        {
          'reason': _session.verification.reason,
          'resumeAfter':
              _session.verification.resumeAfter?.toUtc().toIso8601String(),
        },
        level: AppLogLevel.warning,
      );
      AppLogger.w(
        'Парсер: Автоматичний запит пропущено — очікується ручна перевірка ДТЕК',
        tag: 'Parser',
      );
      return const ParserFetchResult(
        {},
        null,
        interactiveChallengeRequired: true,
      );
    }

    if (_ongoingFetch != null) {
      AndroidFetchDiagnostics.current?.event('fetch_join', {
        'sharedOperationId': _ongoingDiagnosticId,
      });
      AppLogger.d("⏳ Парсинг вже виконується, очікуємо спільний результат...",
          tag: 'Parser');
      return _ongoingFetch!;
    }

    _ongoingDiagnosticId = AndroidFetchDiagnostics.current?.id;
    final coordinator = _coordinator;
    _ongoingFetch = coordinator == null
        ? _executeFetchAllSchedules()
        : coordinator.run<ParserFetchResult>(
            target: _target.toString(),
            waitTimeout: _policy.totalTimeout,
            leaseDuration: _policy.totalTimeout +
                _policy.controllerTimeout +
                const Duration(seconds: 10),
            fetch: _executeFetchAllSchedules,
            encode: (result) => jsonEncode({
              'html': result.html,
              'emergency': result.emergency?.toTransport(),
              'interactiveChallengeRequired':
                  result.interactiveChallengeRequired,
            }),
            decode: (payload) => decodeSharedSnapshot(payload, region: region),
            observe: (stage, fields) =>
                AndroidFetchDiagnostics.current?.event(stage, fields),
          );
    try {
      return await _ongoingFetch!;
    } finally {
      _ongoingFetch = null;
      _ongoingDiagnosticId = null;
    }
  }

  Future<({ParserFetchResult value, int completedAt})?>
      recentAndroidSnapshot() async => _coordinator?.recent<ParserFetchResult>(
          target: _target.toString(),
          maxAge: const Duration(seconds: 30),
          decode: (payload) => decodeSharedSnapshot(payload, region: region));

  static Future<bool?> _androidNetworkAvailable() async {
    try {
      final state = await AndroidSystemDiagnostics.networkState()
          .timeout(const Duration(milliseconds: 300));
      AndroidFetchDiagnostics.current?.event('network_state', state);
      if (state['networkBlocked'] == true || state['networkPresent'] == false) {
        return false;
      }
      return state['networkPresent'] == true ? true : null;
    } catch (error) {
      AndroidFetchDiagnostics.current?.event('network_state_unavailable',
          AndroidFetchDiagnostics.errorFields(error),
          level: AppLogLevel.warning);
      return null; // Unavailable diagnostics must never block a real request.
    }
  }

  @visibleForTesting
  static ParserFetchResult? decodeSharedSnapshot(
    String payload, {
    DtekRegion region = DtekRegion.krem,
  }) {
    try {
      final data = jsonDecode(payload) as Map;
      final html = data['html'] as String?;
      final interactive = data['interactiveChallengeRequired'] == true;
      if (html == null) {
        return ParserFetchResult(
          const {},
          null,
          interactiveChallengeRequired: interactive,
        );
      }
      final config = DtekRegionConfig.forRegion(region);
      final json = DtekSnapshot.extractJson(html);
      final schedules = json.isEmpty
          ? <String, FullSchedule>{}
          : DtekSnapshot.parse(json, config.staticGroups, region: region)
              .schedules;
      final transported = data['emergency'];
      EmergencyObservation? emergency;
      if (transported is Map &&
          transported['schemaVersion'] == 1 &&
          transported['active'] is bool &&
          transported['observedAt'] is int &&
          transported['confirmed'] is bool &&
          transported['isPossible'] is bool &&
          transported['noticeText'] is String) {
        final rawRegion = transported['region'];
        emergency = EmergencyObservation(
            transported['active'], transported['observedAt'],
            region: rawRegion is String ? DtekRegion.fromId(rawRegion) : region,
            confirmed: transported['confirmed'],
            isPossible: transported['isPossible'],
            noticeText: transported['noticeText']);
      }
      return ParserFetchResult(schedules, html,
          emergency:
              emergency?.isValidAt(DateTime.now().millisecondsSinceEpoch) ==
                      true
                  ? emergency
                  : null,
          interactiveChallengeRequired: interactive);
    } catch (error) {
      AppLogger.w('Cannot reuse overlapping snapshot (${error.runtimeType})',
          tag: 'Parser', persistToHistory: false);
      return null;
    }
  }

  static bool isBotChallengeHtml(String html) =>
      ParserProtection.classify(html) != ParserPageProtection.none;

  int _responseObservationTime(HttpClientResponse response, int startedAt) {
    final parsedAge = int.tryParse(response.headers.value('age') ?? '0') ?? 0;
    final age = parsedAge.clamp(0, 3153600000);
    final date = response.headers.date?.millisecondsSinceEpoch;
    return [startedAt - age * 1000, if (date != null) date]
        .reduce((a, b) => a < b ? a : b);
  }

  /// Публічний екстрактор для тестування та внутрішнього використання
  String extractJsonFromHtml(String html) => DtekSnapshot.extractJson(html);

  @visibleForTesting
  static ({
    String json,
    String? html,
    List<String> iframeHtmls,
    String? url,
    bool fromCache,
    bool htmlUnchanged
  }) decodeRuntimeCapture(dynamic value) {
    dynamic decoded = value;
    for (var i = 0; i < 2 && decoded is String; i++) {
      decoded = jsonDecode(decoded);
    }
    if (decoded is! Map ||
        (decoded['html'] != null && decoded['html'] is! String) ||
        (decoded['iframeHtmls'] != null && decoded['iframeHtmls'] is! List) ||
        (decoded['url'] != null && decoded['url'] is! String) ||
        (decoded['fromCache'] != null && decoded['fromCache'] is! bool) ||
        (decoded['htmlUnchanged'] != null &&
            decoded['htmlUnchanged'] is! bool)) {
      throw const FormatException('Invalid runtime page capture');
    }
    final rawFrames = decoded['iframeHtmls'] as List?;
    final iframeHtmls = rawFrames == null
        ? const <String>[]
        : rawFrames.whereType<String>().where((s) => s.isNotEmpty).toList();
    return (
      json: jsonEncode(decoded['fact']),
      html: decoded['html'] as String?,
      iframeHtmls: iframeHtmls,
      url: decoded['url'] as String?,
      htmlUnchanged: decoded['htmlUnchanged'] == true,
      fromCache: decoded['fromCache'] == true
    );
  }

  static ({bool? isEmergency, String details}) analyzeEmergencyStatus(
      String html) {
    final active = EmergencyStatusParser.parse(html);
    return (
      isEmergency: active,
      details: active == null
          ? 'Operational status could not be verified'
          : active
              ? 'Active emergency notice'
              : 'Emergency notice absent or cancelled'
    );
  }

  static bool extractEmergencyStatus(String html) =>
      EmergencyStatusParser.parse(html) == true;

  @visibleForTesting
  Future<ParserFetchResult> parseFetchedPage(String rawJson,
      {String? originalHtml,
      int? observedAt,
      EmergencyObservation? emergencyOverride,
      EmergencyStatusService? emergencyService,
      bool Function()? isCurrent,
      Future<void> Function(DtekSnapshot)? persistSchedules}) async {
    if (isCurrent != null && !isCurrent()) {
      return const ParserFetchResult({}, null);
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    capturePageMetadata(originalHtml);
    final observation = emergencyOverride ??
        (originalHtml == null
            ? null
            : EmergencyStatusParser.parseObservation(
                originalHtml,
                observedAt ?? now,
                region: region,
              ));
    final emergency =
        observation != null && observation.isValidAt(now) ? observation : null;
    if (emergency != null) {
      try {
        final statusService = emergencyService ?? EmergencyStatusService();
        await statusService.observe(emergency);
      } catch (error) {
        AppLogger.w('Cannot persist emergency observation',
            tag: 'Parser', error: error);
      }
    }
    if (isCurrent != null && !isCurrent()) {
      return const ParserFetchResult({}, null);
    }
    DtekSnapshot? snapshot;
    try {
      snapshot = DtekSnapshot.parse(
        rawJson,
        regionConfig.staticGroups,
        region: region,
      );
    } catch (error) {
      AndroidFetchDiagnostics.current?.event(
          'snapshot_invalid', AndroidFetchDiagnostics.errorFields(error),
          level: AppLogLevel.warning);
      AppLogger.w('No valid schedule in fetched page',
          tag: 'Parser', error: error);
    }
    if (snapshot != null) {
      AndroidFetchDiagnostics.current?.event('snapshot_valid', {
        'groups': snapshot.schedules.length,
        'sourceVersion': snapshot.update,
        'todayDate': snapshot.todayDate,
        'tomorrowDate': snapshot.tomorrowDate,
        'emergencyObserved': emergency != null,
      });
      try {
        if (persistSchedules != null) {
          await persistSchedules(snapshot);
        } else {
          await HistoryService().persistSnapshot(
              schedules: snapshot.schedules,
              todayDate: snapshot.todayDate,
              tomorrowDate: snapshot.tomorrowDate,
              dtekUpdatedAt: snapshot.update,
              region: region);
        }
        AndroidFetchDiagnostics.current?.event('snapshot_persisted', {});
      } on FormatException catch (error) {
        AndroidFetchDiagnostics.current?.event(
            'snapshot_rejected', AndroidFetchDiagnostics.errorFields(error),
            level: AppLogLevel.warning);
        // A source watermark rejection is a data-integrity decision, not a
        // storage outage. Do not publish an older/conflicting graph to the UI.
        snapshot = null;
        AppLogger.w(
            'Rejected schedule snapshot; retaining emergency observation',
            tag: 'Parser',
            error: error);
      } catch (error) {
        AndroidFetchDiagnostics.current?.event('snapshot_storage_error',
            AndroidFetchDiagnostics.errorFields(error),
            level: AppLogLevel.error);
        AppLogger.w('Cannot persist schedule history',
            tag: 'Parser', error: error);
      }
    }
    // Export the validated runtime object, never stale inline script text.
    // Emergency metadata is independent of schedule validity and version.
    final canonical = StringBuffer();
    if (snapshot != null) {
      final fact = jsonEncode(snapshot.fact).replaceAll('<', r'\u003c');
      canonical.write('<script>DisconSchedule.fact = $fact;</script>');
    }
    if (emergency != null) {
      canonical.write('<script id="lumen-emergency" type="application/json">'
          '${jsonEncode(emergency.toTransport()).replaceAll('<', r'\u003c')}</script>');
    }
    if (snapshot != null && snapshot.schedules.isNotEmpty) {
      clearInteractiveChallenge();
    }
    return ParserFetchResult(snapshot?.schedules ?? {},
        canonical.isEmpty ? null : canonical.toString(),
        emergency: emergency);
  }
}
