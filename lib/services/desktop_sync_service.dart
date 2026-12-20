import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';

import '../models/dtek_region.dart';
import 'address_outage_notification_service.dart';
import 'app_logger.dart';
import 'emergency_status_service.dart';
import 'parser_service.dart';
import 'preferences_helper.dart';
import 'schedule_sync_service.dart';
import 'emergency_notification_service.dart';

class DesktopAdminConfig {
  static const defaultWorkerUrl =
      'https://lumen-schedule-monitor.maksim0.workers.dev';
  final String adminKey;
  final String workerUrl;
  const DesktopAdminConfig(
      {required this.adminKey, this.workerUrl = defaultWorkerUrl});

  Uri get endpoint {
    final uri = Uri.parse(workerUrl);
    final local = const ['localhost', '127.0.0.1', '::1'].contains(uri.host);
    if (uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        (uri.scheme != 'https' && !(uri.scheme == 'http' && local))) {
      throw const FormatException(
          'Worker URL must use HTTPS without credentials, query or fragment');
    }
    return uri.replace(
        path: '${uri.path.replaceAll(RegExp(r'/+$'), '')}/check-html');
  }

  static Future<DesktopAdminConfig?> loadFromFile(
      {Iterable<File>? candidates}) async {
    final files = candidates ??
        [
          File(
              '${File(Platform.resolvedExecutable).parent.path}${Platform.pathSeparator}lumen_admin.json'),
          File('lumen_admin.json'),
        ];
    for (final file in files) {
      try {
        if (!await file.exists()) continue;
        final text = (await file.readAsString())
            .replaceFirst(RegExp(r'^\uFEFF'), '')
            .trim();
        final parsed = jsonDecode(text);
        if (parsed is! Map<String, dynamic>) {
          throw const FormatException('Expected a configuration object');
        }
        final key = parsed['admin_key'];
        final url = parsed['worker_url'] ?? defaultWorkerUrl;
        if (key is! String || key.trim().isEmpty || url is! String) {
          throw const FormatException('Invalid admin_key or worker_url');
        }
        final config =
            DesktopAdminConfig(adminKey: key.trim(), workerUrl: url.trim());
        config.endpoint; // Validate before enabling the bridge.
        return config;
      } catch (error) {
        // FormatException can include the raw JSON and therefore the admin key.
        AppLogger.w(
            'Cannot load admin configuration ${file.path} (${error.runtimeType})',
            tag: 'DesktopSync');
      }
    }
    return null;
  }
}

/// Publishes desktop fetches through the same stream used by UI and SSE.
class DesktopSyncService {
  static const int maxResponseBytes = 256 * 1024; // 256 KiB response cap for KEM.

  static final DesktopSyncService _instance = DesktopSyncService._internal();
  factory DesktopSyncService() => _instance;
  DesktopSyncService._internal()
      : startDelay = const Duration(seconds: 20),
        interval = const Duration(minutes: 8),
        maxJitter = const Duration(seconds: 90),
        requestTimeout = const Duration(seconds: 75),
        _fetchRegion = ((region) =>
            ScheduleSyncService().fetchSnapshotAndPublish(region: region)),
        _notifyEmergencyForRegion = _defaultNotifyEmergencyForRegion,
        _checkMonitoredAddresses =
            AddressOutageNotificationService().checkAllMonitoredAddresses,
        _loadConfig = DesktopAdminConfig.loadFromFile,
        _isRegionVerificationPaused = ((region) =>
            ParserService.forRegion(region).isInteractiveChallengePaused()),
        _getActiveRegions = _defaultActiveRegions,
        _random = Random();

  @visibleForTesting
  DesktopSyncService.forTesting({
    Future<ParserFetchResult> Function()? fetch,
    Future<ParserFetchResult> Function(DtekRegion region)? fetchRegion,
    required Future<DesktopAdminConfig?> Function() loadConfig,
    Future<void> Function()? notifyEmergency,
    Future<void> Function(DtekRegion region)? notifyEmergencyForRegion,
    Future<void> Function()? checkMonitoredAddresses,
    bool Function()? isVerificationPaused,
    bool Function(DtekRegion region)? isRegionVerificationPaused,
    Future<Set<DtekRegion>> Function()? getActiveRegions,
    this.startDelay = const Duration(seconds: 20),
    this.interval = const Duration(minutes: 8),
    this.maxJitter = Duration.zero,
    this.requestTimeout = const Duration(seconds: 75),
  })  : assert(fetch != null || fetchRegion != null,
            'Provide either fetch or fetchRegion'),
        _fetchRegion = fetchRegion ?? ((_) => fetch!()),
        _notifyEmergencyForRegion = notifyEmergencyForRegion ??
            (notifyEmergency != null
                ? ((_) => notifyEmergency())
                : ((_) async {})),
        _checkMonitoredAddresses = checkMonitoredAddresses ?? (() async {}),
        _loadConfig = loadConfig,
        _isRegionVerificationPaused = isRegionVerificationPaused ??
            (isVerificationPaused != null
                ? ((_) => isVerificationPaused())
                : ((_) => false)),
        _getActiveRegions =
            getActiveRegions ?? (() async => const {DtekRegion.krem}),
        _random = Random(0);

  static Future<Set<DtekRegion>> _defaultActiveRegions() async {
    final active = await PreferencesHelper.resolveActiveRegions();
    return {DtekRegion.krem, ...active};
  }

  static Future<void> _defaultNotifyEmergencyForRegion(DtekRegion region) async {
    if (region == DtekRegion.krem) {
      await EmergencyNotificationService().notifyLatest();
      return;
    }
    final status = await EmergencyStatusService().read(region: region);
    if (status.active != null &&
        status.isFreshAt(DateTime.now().millisecondsSinceEpoch)) {
      await EmergencyNotificationService().notifyStatus(status);
    }
  }

  final Future<ParserFetchResult> Function(DtekRegion region) _fetchRegion;
  final Future<void> Function(DtekRegion region) _notifyEmergencyForRegion;
  final Future<void> Function() _checkMonitoredAddresses;
  final Future<DesktopAdminConfig?> Function() _loadConfig;
  final bool Function(DtekRegion region) _isRegionVerificationPaused;
  final Future<Set<DtekRegion>> Function() _getActiveRegions;
  final Random _random;
  final Duration startDelay;
  final Duration interval;
  final Duration maxJitter;
  final Duration requestTimeout;
  Timer? _startTimer;
  Timer? _periodicTimer;
  final Set<HttpClient> _activeClients = {};
  bool _isSyncing = false;
  bool _initialized = false;
  int _generation = 0;
  bool get isSyncing => _isSyncing;
  bool get isInitialized => _initialized;
  bool get isSupported =>
      !kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS);

  Future<void> init() async {
    if (!isSupported || _initialized) return;
    _initialized = true;
    _startTimer = Timer(startDelay, () => unawaited(syncNow()));
    _scheduleNextSync();
  }

  void _scheduleNextSync() {
    _periodicTimer?.cancel();
    if (!_initialized) return;
    final jitterMs =
        maxJitter > Duration.zero ? _random.nextInt(maxJitter.inMilliseconds + 1) : 0;
    final delay = interval + Duration(milliseconds: jitterMs);
    _periodicTimer = Timer(delay, () {
      if (!_initialized) return;
      unawaited(syncNow());
      _scheduleNextSync();
    });
  }

  Future<void> syncNow() async {
    if (!isSupported || _isSyncing) return;
    _isSyncing = true;
    final generation = _generation;
    try {
      final activeRegions = await _getActiveRegions();
      final regions = (activeRegions.isEmpty
              ? const [DtekRegion.krem]
              : activeRegions.toList())
        ..sort((a, b) => a.index.compareTo(b.index));

      var checkedAddresses = false;
      for (final region in regions) {
        if (generation != _generation) return;
        if (_isRegionVerificationPaused(region)) {
          AppLogger.w(
            'Desktop synchronization (${region.id}) paused pending manual DTEK security verification',
            tag: 'DesktopSync',
          );
          continue;
        }
        Future<void>? emergencyDelivery;
        try {
          final result = await _fetchRegion(region)
              .timeout(const Duration(seconds: 90));
          if (generation != _generation ||
              (result.schedules.isEmpty && result.emergency == null)) {
            continue;
          }
          // Both effects consume an already accepted fetch. A slow Worker must
          // not delay the local alert, nor may an OS display delay publication.
          final publication =
              _publishFetchedResult(result, generation, region: region);
          emergencyDelivery = _deliverEmergency(generation, region: region);
          final addressCheck = !checkedAddresses
              ? (() {
                  checkedAddresses = true;
                  return _checkAddresses(generation);
                })()
              : null;
          await publication;
          if (addressCheck != null) await addressCheck;
        } on DtekVerificationRequiredException {
          AppLogger.w(
            'Desktop synchronization (${region.id}) paused: DTEK requires manual security verification',
            tag: 'DesktopSync',
          );
        } catch (error) {
          AppLogger.w('Desktop synchronization (${region.id}) failed: $error',
              tag: 'DesktopSync');
        } finally {
          // Source failure must not strand a previously stored delivery failure.
          // notifyLatest independently rejects expired/already acknowledged data;
          // this retry does not treat the failed fetch as a new observation.
          await (emergencyDelivery ??
              _deliverEmergency(generation, region: region));
        }
      }
    } finally {
      _isSyncing = false;
    }
  }

  /// Publishes a schedule snapshot captured after the user manually completed
  /// DTEK's visible security verification screen.
  Future<bool> publishVerifiedResult(
    ParserFetchResult result, {
    DtekRegion region = DtekRegion.krem,
  }) async {
    if (!isSupported ||
        (result.schedules.isEmpty && result.emergency == null)) {
      return false;
    }
    final generation = _generation;
    var publishedToWorker = false;
    try {
      publishedToWorker =
          await _publishFetchedResult(result, generation, region: region);
    } catch (error) {
      AppLogger.w('Desktop verified snapshot publication failed: $error',
          tag: 'DesktopSync');
    }
    unawaited(_deliverEmergency(generation, region: region));
    unawaited(_checkAddresses(generation));
    return publishedToWorker;
  }

  Future<bool> _publishFetchedResult(
    ParserFetchResult result,
    int generation, {
    DtekRegion region = DtekRegion.krem,
  }) async {
    final config = await _loadConfig().timeout(const Duration(seconds: 10));
    if (generation != _generation || config == null || result.html == null) {
      return false;
    }
    await pushToWorker(config, result.html!, region: region);
    return true;
  }

  Future<void> _deliverEmergency(
    int generation, {
    DtekRegion region = DtekRegion.krem,
  }) async {
    if (generation != _generation) return;
    try {
      await _notifyEmergencyForRegion(region);
    } catch (error, stack) {
      AppLogger.e('Desktop emergency notification failed (${region.id})',
          tag: 'DesktopSync', error: error, stackTrace: stack);
    }
  }

  Future<void> _checkAddresses(int generation) async {
    if (generation != _generation) return;
    try {
      await _checkMonitoredAddresses().timeout(const Duration(seconds: 30));
    } catch (error) {
      AppLogger.w('Desktop address outage check failed: ${error.runtimeType}',
          tag: 'DesktopSync');
    }
  }

  @visibleForTesting
  Future<void> pushToWorker(
    DesktopAdminConfig config,
    String html, {
    DtekRegion region = DtekRegion.krem,
  }) async {
    final maxBytes = DtekRegionConfig.forRegion(region).maxHtmlBytes;
    final bytes = utf8.encode(html);
    if (bytes.isEmpty || bytes.length > maxBytes) {
      throw FormatException(
        'HTML body must be between 1 byte and ${maxBytes ~/ (1024 * 1024)} MiB',
      );
    }
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 15);
    _activeClients.add(client);
    try {
      await (() async {
        final query = {
          if (region != DtekRegion.krem) 'region': region.id,
          'source': 'desktop_bridge',
        };
        final request =
            await client.postUrl(config.endpoint.replace(queryParameters: query));
        request.followRedirects = false;
        request.headers.contentType =
            ContentType('text', 'html', charset: 'utf-8');
        request.headers.set('X-Admin-Key', config.adminKey);
        request.contentLength = bytes.length;
        request.add(bytes);
        final response = await request.close();
        final chunks = <int>[];
        await for (final chunk in response) {
          if (chunks.length + chunk.length > maxResponseBytes) {
            throw const FormatException('Worker response exceeds 256 KiB');
          }
          chunks.addAll(chunk);
        }
        final dynamic report = jsonDecode(utf8.decode(chunks));
        if (report is! Map<String, dynamic> ||
            report['errors'] is! List ||
            report['checkedGroups'] is! int ||
            ((report['checkedGroups'] as int) <= 0 &&
                report['emergencyProcessed'] != true) ||
            !['success', 'emergency_only'].contains(report['status']) ||
            (report['errors'] as List).isNotEmpty ||
            response.statusCode != 200) {
          throw HttpException(
              'Worker did not complete synchronization (HTTP ${response.statusCode})');
        }
        AppLogger.i(
            'Desktop schedule (${region.id}) synchronized with Worker',
            tag: 'DesktopSync');
      })()
          .timeout(requestTimeout);
    } finally {
      client.close(force: true);
      _activeClients.remove(client);
    }
  }

  void dispose() {
    _generation++;
    _initialized = false;
    _startTimer?.cancel();
    _periodicTimer?.cancel();
    _startTimer = null;
    _periodicTimer = null;
    for (final client in List.of(_activeClients)) {
      client.close(force: true);
    }
    _activeClients.clear();
  }
}
