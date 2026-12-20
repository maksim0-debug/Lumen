import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../models/dtek_region.dart';
import '../services/app_logger.dart';
import '../services/emergency_status_parser.dart';
import '../services/parser_service.dart';
import '../services/parser_transport_policy.dart';

/// Shared strictly read-only inspection of a loaded DTEK page inside a visible
/// user-controlled WebView/InAppBrowser.
///
/// Never clicks, injects, or interacts with CAPTCHA elements.
@visibleForTesting
Future<ParserFetchResult?> inspectVerifiedSchedulePage({
  required InAppWebViewController controller,
  required ParserService parser,
  required WebViewEnvironment? environment,
}) async {
  final raw = await controller.evaluateJavascript(source: '''
(() => {
  const html = document.documentElement ? document.documentElement.outerHTML : '';
  const fact = (typeof DisconSchedule !== 'undefined' && DisconSchedule.fact)
    ? DisconSchedule.fact
    : null;
  return JSON.stringify({
    url: location.href,
    fact,
    html
  });
})()
''').timeout(const Duration(seconds: 4));

  if (raw == null) return null;
  dynamic decoded = raw;
  for (var i = 0; i < 2 && decoded is String; i++) {
    decoded = jsonDecode(decoded);
  }
  if (decoded is! Map) return null;

  final urlText = decoded['url'] as String?;
  final html = decoded['html'] as String?;
  if (urlText == null || html == null || html.isEmpty) return null;

  final currentUri = Uri.tryParse(urlText);
  if (currentUri == null ||
      !ParserFetchPolicy.isScheduleUrl(currentUri, parser.targetUri)) {
    return null;
  }

  if (ParserProtection.classify(html) != ParserPageProtection.none) {
    return null;
  }

  final fact = decoded['fact'];
  var rawJson = fact != null ? jsonEncode(fact) : '';
  if (rawJson.isEmpty) {
    rawJson = parser.extractJsonFromHtml(html);
  }
  final hasEmergency = EmergencyStatusParser.parse(html) != null;
  if (rawJson.isEmpty && !hasEmergency) return null;

  var cookies = <Cookie>[];
  try {
    cookies = await CookieManager.instance(webViewEnvironment: environment)
        .getCookies(url: WebUri(parser.targetUri.toString()))
        .timeout(const Duration(seconds: 2));
  } catch (error) {
    AppLogger.w(
      'Verification completed but cookies could not be read (${error.runtimeType})',
      tag: 'VerificationUI',
    );
  }

  String? userAgent;
  try {
    final ua = await controller
        .evaluateJavascript(source: 'navigator.userAgent')
        .timeout(const Duration(seconds: 2));
    if (ua is String && ua.isNotEmpty) {
      userAgent = ua;
    }
  } catch (_) {}

  final result = await parser.completeInteractiveVerification(
    rawJson: rawJson,
    html: html,
    cookies: cookies,
    userAgent: userAgent,
  );
  if (result.schedules.isNotEmpty || result.emergency != null) {
    return result;
  }
  return null;
}

/// Errors emitted during normal Imperva/CAPTCHA redirect transitions rather
/// than an actual network failure.
@visibleForTesting
bool isBenignVerificationNavigationError(WebResourceErrorType type) =>
    type == WebResourceErrorType.CANCELLED ||
    type == WebResourceErrorType.CONNECTION_ABORTED ||
    type == WebResourceErrorType.UNKNOWN;

/// Native Win32 InAppBrowser host for Windows.
///
/// Using [InAppBrowser] instead of an embedded [InAppWebView] widget on Windows
/// renders WebView2 directly inside a native HWND without Flutter's
/// CustomPlatformView/TextureBridgeGpu, avoiding a native texture
/// use-after-free crash in flutter_inappwebview_windows 0.6.0 on resize/dispose.
class _DtekWindowsVerificationBrowser extends InAppBrowser {
  final VoidCallback onReady;
  final VoidCallback onPageLoaded;
  final VoidCallback onClosed;

  _DtekWindowsVerificationBrowser({
    super.webViewEnvironment,
    required this.onReady,
    required this.onPageLoaded,
    required this.onClosed,
  });

  @override
  void onBrowserCreated() {
    onReady();
  }

  @override
  void onLoadStop(WebUri? url) {
    onPageLoaded();
  }

  @override
  void onExit() {
    onClosed();
  }
}

/// Visible browser flow allowing the user to manually complete DTEK's
/// interactive WAF/hCaptcha security check.
///
/// On Windows, opens a native Win32 [InAppBrowser] window sharing Lumen's
/// persistent [WebViewEnvironment]. On Android, renders an embedded full-screen
/// [InAppWebView]. Once the user completes verification and the schedule page
/// loads naturally, Lumen reads the rendered schedule data, captures session
/// cookies, and returns the resulting [ParserFetchResult].
class DtekVerificationScreen extends StatefulWidget {
  final ParserService? parser;
  final DtekRegion? region;

  const DtekVerificationScreen({super.key, this.parser, this.region});

  static Future<ParserFetchResult?> open(
    BuildContext context, {
    ParserService? parser,
    DtekRegion? region,
  }) =>
      Navigator.of(context).push<ParserFetchResult?>(
        MaterialPageRoute(
          fullscreenDialog: true,
          builder: (_) => DtekVerificationScreen(
            parser: parser,
            region: region,
          ),
        ),
      );

  @override
  State<DtekVerificationScreen> createState() => _DtekVerificationScreenState();
}

class _DtekVerificationScreenState extends State<DtekVerificationScreen> {
  late final DtekRegion _region;
  late final ParserService _parser;
  final bool _useNativeWindow = !kIsWeb && Platform.isWindows;

  String get _regionShortLabel =>
      _region == DtekRegion.kem ? 'Київ' : 'Київська обл.';

  String get _screenTitle => 'Перевірка безпеки ДТЕК ($_regionShortLabel)';

  WebViewEnvironment? _environment;
  InAppWebViewController? _embeddedController;
  _DtekWindowsVerificationBrowser? _windowsBrowser;
  Timer? _observerTimer;

  bool _environmentReady = false;
  bool _windowsBrowserReady = false;
  bool _isInspecting = false;
  bool _completed = false;
  bool _closing = false;
  double _progress = 0;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _region = widget.region ?? widget.parser?.region ?? DtekRegion.krem;
    _parser = widget.parser ?? ParserService.forRegion(_region);
    unawaited(_initEnvironment());
  }

  Future<void> _initEnvironment() async {
    try {
      final env = await _parser.getSharedWebViewEnvironment();
      if (!mounted) return;
      _environment = env;
    } catch (error) {
      AppLogger.w(
        'Cannot initialize shared WebViewEnvironment for verification (${error.runtimeType})',
        tag: 'VerificationUI',
      );
      if (!mounted) return;
      _environment = null;
    }

    if (!mounted) return;
    setState(() => _environmentReady = true);

    if (_useNativeWindow) {
      await _openWindowsBrowser();
    }
  }

  URLRequest _freshRequest() => URLRequest(
        url: WebUri(_parser.targetUri.toString()),
        headers: const {
          'Cache-Control': 'no-cache, no-store',
          'Pragma': 'no-cache',
        },
      );

  Future<void> _openWindowsBrowser() async {
    if (_completed || _closing) return;
    final browser = _DtekWindowsVerificationBrowser(
      webViewEnvironment: _environment,
      onReady: () {
        if (!mounted || _completed || _closing) return;
        setState(() {
          _windowsBrowserReady = true;
          _errorMessage = null;
        });
        _ensureObserverRunning();
      },
      onPageLoaded: () {
        if (!mounted || _completed || _closing) return;
        _ensureObserverRunning();
        unawaited(_inspectCurrentPage());
      },
      onClosed: () {
        _observerTimer?.cancel();
        _observerTimer = null;
        if (!mounted || _completed || _closing) return;
        _closing = true;
        Navigator.of(context).pop(null);
      },
    );
    _windowsBrowser = browser;
    try {
      await browser.openUrlRequest(
        urlRequest: _freshRequest(),
        settings: InAppBrowserClassSettings(
          browserSettings: InAppBrowserSettings(
            windowType: WindowType.WINDOW,
            toolbarTopFixedTitle: 'Lumen — $_screenTitle',
            windowAlphaValue: 1.0,
          ),
          webViewSettings: InAppWebViewSettings(
            javaScriptEnabled: true,
            isInspectable: kDebugMode,
            incognito: false,
            domStorageEnabled: true,
            databaseEnabled: true,
            thirdPartyCookiesEnabled: true,
          ),
        ),
      );
    } catch (error) {
      AppLogger.w(
        'Cannot open Windows verification browser (${error.runtimeType})',
        tag: 'VerificationUI',
      );
      if (!mounted || _completed) return;
      setState(() {
        _errorMessage = 'Не вдалося відкрити вікно перевірки ДТЕК';
      });
    }
  }

  InAppWebViewController? get _activeController => _useNativeWindow
      ? (_windowsBrowserReady ? _windowsBrowser?.webViewController : null)
      : _embeddedController;

  void _ensureObserverRunning() {
    if (_completed || _closing || _observerTimer != null) return;
    _observerTimer = Timer.periodic(
      const Duration(milliseconds: 1200),
      (_) => unawaited(_inspectCurrentPage()),
    );
  }

  Future<void> _inspectCurrentPage() async {
    final controller = _activeController;
    if (!mounted || _completed || _closing || _isInspecting || controller == null) {
      return;
    }
    _isInspecting = true;
    try {
      final result = await inspectVerifiedSchedulePage(
        controller: controller,
        parser: _parser,
        environment: _environment,
      );
      if (!mounted || _completed || _closing || result == null) return;
      _completed = true;
      _closing = true;
      _observerTimer?.cancel();
      _observerTimer = null;
      await _closeWindowsBrowserSafely();
      if (!mounted) return;
      Navigator.of(context).pop(result);
    } catch (error) {
      AppLogger.d(
        'Passive verification page inspection skipped (${error.runtimeType})',
        tag: 'VerificationUI',
      );
    } finally {
      _isInspecting = false;
    }
  }

  Future<void> _closeWindowsBrowserSafely() async {
    final browser = _windowsBrowser;
    _windowsBrowser = null;
    if (browser == null) return;
    try {
      if (browser.isOpened()) {
        await browser.close();
      }
    } catch (error) {
      AppLogger.d(
        'Closing Windows verification browser ignored (${error.runtimeType})',
        tag: 'VerificationUI',
      );
    }
  }

  Future<void> _reload() async {
    if (_completed || _closing) return;
    setState(() => _errorMessage = null);
    if (_useNativeWindow) {
      final browser = _windowsBrowser;
      if (browser == null || !browser.isOpened()) {
        await _openWindowsBrowser();
        return;
      }
      try {
        await browser.webViewController?.loadUrl(urlRequest: _freshRequest());
      } catch (error) {
        if (!mounted) return;
        setState(() {
          _errorMessage = 'Не вдалося перезавантажити сторінку ДТЕК';
        });
      }
      return;
    }
    try {
      await _embeddedController?.loadUrl(urlRequest: _freshRequest());
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _errorMessage = 'Не вдалося перезавантажити сторінку ДТЕК';
      });
    }
  }

  Future<void> _cancel() async {
    if (_closing) return;
    _closing = true;
    _observerTimer?.cancel();
    _observerTimer = null;
    await _closeWindowsBrowserSafely();
    if (!mounted) return;
    Navigator.of(context).pop(null);
  }

  @override
  void dispose() {
    _closing = true;
    _observerTimer?.cancel();
    _observerTimer = null;
    unawaited(_closeWindowsBrowserSafely());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return PopScope(
      canPop: !_useNativeWindow,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          unawaited(_cancel());
        }
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(_screenTitle),
          leading: IconButton(
            icon: const Icon(Icons.close_rounded),
            tooltip: 'Закрити',
            onPressed: _cancel,
          ),
          actions: [
            IconButton(
              icon: const Icon(Icons.refresh_rounded),
              tooltip: 'Оновити сторінку',
              onPressed: _activeController == null && !_useNativeWindow
                  ? null
                  : _reload,
            ),
          ],
        ),
        body: _useNativeWindow
            ? _buildWindowsHostBody(colorScheme, isDark)
            : _buildEmbeddedBody(colorScheme, isDark),
      ),
    );
  }

  Widget _buildWindowsHostBody(ColorScheme colorScheme, bool isDark) {
    final accent = isDark ? Colors.amber.shade300 : Colors.amber.shade800;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 480),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.verified_user_outlined, size: 52, color: accent),
              const SizedBox(height: 16),
              Text(
                _windowsBrowserReady
                    ? 'Вікно перевірки ДТЕК ($_regionShortLabel) відкрито'
                    : 'Відкриваємо вікно перевірки ДТЕК ($_regionShortLabel)...',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.bold,
                    ),
              ),
              const SizedBox(height: 10),
              Text(
                'Пройдіть перевірку «Я людина» у відкритому вікні браузера. '
                'Щойно сторінка графіків завантажиться, Lumen автоматично '
                'збереже дані, оновить графік і закриє вікно.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13.5,
                  height: 1.45,
                  color: colorScheme.onSurface.withValues(alpha: 0.82),
                ),
              ),
              if (!_windowsBrowserReady && _errorMessage == null) ...[
                const SizedBox(height: 20),
                const CircularProgressIndicator(color: Colors.orange),
              ],
              if (_errorMessage != null) ...[
                const SizedBox(height: 16),
                Text(
                  _errorMessage!,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: colorScheme.error,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
              const SizedBox(height: 24),
              Wrap(
                spacing: 12,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  OutlinedButton.icon(
                    onPressed: _reload,
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text('Перезавантажити сторінку'),
                  ),
                  TextButton(
                    onPressed: _cancel,
                    child: const Text('Скасувати'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildEmbeddedBody(ColorScheme colorScheme, bool isDark) {
    return Column(
      children: [
        Container(
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: isDark
                ? Colors.amber.withValues(alpha: 0.14)
                : Colors.amber.withValues(alpha: 0.16),
            border: Border(
              bottom: BorderSide(
                color: Colors.amber.withValues(alpha: 0.4),
              ),
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                Icons.verified_user_outlined,
                size: 18,
                color: isDark ? Colors.amber.shade300 : Colors.amber.shade900,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Пройдіть перевірку «Я людина» на сторінці ${DtekRegionConfig.forRegion(_region).operatorName}. '
                  'Щойно графік завантажиться, Lumen автоматично збереже дані й закриє це вікно.',
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.35,
                    color: colorScheme.onSurface,
                  ),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: Stack(
            children: [
              Positioned.fill(
                child: !_environmentReady
                    ? const Center(
                        child: CircularProgressIndicator(color: Colors.orange),
                      )
                    : InAppWebView(
                        webViewEnvironment: _environment,
                        initialUrlRequest: _freshRequest(),
                        initialSettings: InAppWebViewSettings(
                          javaScriptEnabled: true,
                          isInspectable: kDebugMode,
                          incognito: false,
                          domStorageEnabled: true,
                          databaseEnabled: true,
                          thirdPartyCookiesEnabled: true,
                        ),
                        onWebViewCreated: (controller) {
                          _embeddedController = controller;
                          if (mounted) setState(() {});
                        },
                        onLoadStart: (_, __) {
                          if (!mounted || _errorMessage == null) return;
                          setState(() => _errorMessage = null);
                        },
                        onProgressChanged: (_, progress) {
                          if (!mounted) return;
                          setState(() => _progress = progress / 100.0);
                        },
                        onLoadStop: (_, __) {
                          _ensureObserverRunning();
                          unawaited(_inspectCurrentPage());
                        },
                        onReceivedError: (_, request, error) {
                          if (!mounted || request.isForMainFrame != true) return;
                          if (isBenignVerificationNavigationError(error.type)) {
                            return;
                          }
                          setState(() {
                            _errorMessage =
                                'Не вдалося завантажити сторінку ДТЕК (${error.type})';
                          });
                        },
                      ),
              ),
              if (_progress > 0 && _progress < 1)
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: LinearProgressIndicator(
                    value: _progress,
                    minHeight: 2.5,
                  ),
                ),
              if (_errorMessage != null)
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  child: MaterialBanner(
                    content: Text(_errorMessage!),
                    actions: [
                      TextButton(
                        onPressed: _reload,
                        child: const Text('Спробувати знову'),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
