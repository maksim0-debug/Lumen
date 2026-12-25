import 'dart:async';
import 'dart:io';

import '../models/dtek_region.dart';
import '../models/schedule_status.dart';
import 'app_logger.dart';
import 'android_fetch_diagnostics.dart';
import 'emergency_status_service.dart';
import 'history_service.dart';
import 'outage_data_ua_service.dart';
import 'parser_service.dart';
import 'preferences_helper.dart';
import 'schedule_calculation_service.dart';
import 'worker_schedule_service.dart';

enum ScheduleSyncStatus {
  success,
  cooldownActive,
  alreadyFetching,
  error,
}

class ScheduleSyncResult {
  final ScheduleSyncStatus status;
  final Map<String, FullSchedule>? schedules;
  final Object? error;

  const ScheduleSyncResult.success(this.schedules)
      : status = ScheduleSyncStatus.success,
        error = null;

  const ScheduleSyncResult.cooldownActive()
      : status = ScheduleSyncStatus.cooldownActive,
        schedules = null,
        error = null;

  const ScheduleSyncResult.alreadyFetching()
      : status = ScheduleSyncStatus.alreadyFetching,
        schedules = null,
        error = null;

  const ScheduleSyncResult.failure(this.error)
      : status = ScheduleSyncStatus.error,
        schedules = null;

  bool get isSuccess => status == ScheduleSyncStatus.success;
  bool get isCooldownActive => status == ScheduleSyncStatus.cooldownActive;
  bool get isAlreadyFetching => status == ScheduleSyncStatus.alreadyFetching;
  bool get isError => status == ScheduleSyncStatus.error;
}

/// Сервіс синхронізації розкладів, керування мережевими викликами та кулдаунами.
class ScheduleSyncService {
  final ParserService _parser;
  final HistoryService _historyService;
  final Duration cooldown;
  final Future<Map<String, FullSchedule>> Function(DtekRegion region)?
      _workerFetch;
  final Future<Map<String, FullSchedule>> Function(DtekRegion region)?
      _outageDataUaFetch;
  final bool _enableDesktopFallback;

  static final StreamController<Map<String, FullSchedule>> _syncBroadcast =
      StreamController<Map<String, FullSchedule>>.broadcast();

  /// Stream of all newly synced schedules for real-time subscribers (SSE, background workers, UI).
  static Stream<Map<String, FullSchedule>> get onSyncCompleted =>
      _syncBroadcast.stream;

  static Map<String, FullSchedule>? _lastPublished;

  static void _publish(Map<String, FullSchedule> schedules) {
    // Coalesced parser callers receive the same map. Publish that fetch exactly once.
    if (identical(_lastPublished, schedules)) return;
    _lastPublished = schedules;
    _syncBroadcast.add(schedules);
  }

  bool _isFetching = false;
  Completer<void>? _fetchCompleted;

  Future<void> waitForIdle() async {
    while (_isFetching) {
      await _fetchCompleted!.future;
    }
  }

  DateTime? lastFetchTime;

  static const Duration defaultCooldown = Duration(seconds: 30);

  /// Creates a [ScheduleSyncService].
  ///
  /// On desktop platforms, lightweight fallback (`Worker -> outage-data-ua`) is
  /// enabled automatically for default production instances (`parser == null`)
  /// or when fallback fetchers are explicitly injected. Passing a custom
  /// [parser] alone (e.g. in isolated unit tests) keeps direct-only behavior
  /// unless [enableDesktopFallback] is set to `true`.
  ScheduleSyncService({
    ParserService? parser,
    HistoryService? historyService,
    this.cooldown = defaultCooldown,
    Future<Map<String, FullSchedule>> Function(DtekRegion region)? workerFetch,
    Future<Map<String, FullSchedule>> Function(DtekRegion region)?
        outageDataUaFetch,
    bool? enableDesktopFallback,
  })  : _parser = parser ?? ParserService(),
        _historyService = historyService ?? HistoryService(),
        _workerFetch = workerFetch,
        _outageDataUaFetch = outageDataUaFetch,
        _enableDesktopFallback = enableDesktopFallback ??
            (parser == null ||
                workerFetch != null ||
                outageDataUaFetch != null);

  bool get isFetching => _isFetching;
  Duration get fetchCooldown => cooldown;
  ParserService get parser => _parser;
  HistoryService get historyService => _historyService;

  /// Перевірка чи активний кулдаун (30 сек) і чи потрібно пропустити оновлення.
  bool isCooldownActive({bool force = false, bool hasExistingData = true}) {
    if (force || !hasExistingData || lastFetchTime == null) {
      return false;
    }
    return DateTime.now().difference(lastFetchTime!) < cooldown;
  }

  /// Завантаження останніх відомих даних із локальної бази даних (кешу).
  Future<Map<String, FullSchedule>> loadCachedData() async {
    try {
      final cached = await _historyService.getLastKnownSchedules();
      AndroidFetchDiagnostics.current
          ?.event('cache_loaded', {'groups': cached.length});
      return cached;
    } catch (e) {
      AndroidFetchDiagnostics.current?.event(
          'cache_load_error', AndroidFetchDiagnostics.errorFields(e),
          level: AppLogLevel.warning);
      AppLogger.e("Error loading cached data", tag: 'Main', error: e);
      return {};
    }
  }

  /// Завантаження свіжих даних з мережі через ParserService.
  Future<Map<String, FullSchedule>> fetchAllSchedules({
    bool ignoreVerificationHold = false,
  }) async {
    final allData = await _fetchSchedules(
      ignoreVerificationHold: ignoreVerificationHold,
    );
    if (allData.isEmpty) throw Exception("Пустий список");
    lastFetchTime = DateTime.now();
    return allData;
  }

  /// Publishes schedules captured from a user-completed visible verification flow.
  void applyVerifiedSchedules(Map<String, FullSchedule> schedules) {
    if (schedules.isEmpty) return;
    lastFetchTime = DateTime.now();
    _publish(schedules);
  }

  Future<Map<String, FullSchedule>> _fetchFromWorker(DtekRegion region) {
    final fetch = _workerFetch;
    return fetch != null
        ? fetch(region)
        : WorkerScheduleService(region: region).fetch();
  }

  Future<Map<String, FullSchedule>> _fetchFromOutageDataUa(DtekRegion region) {
    final fetch = _outageDataUaFetch;
    return fetch != null
        ? fetch(region)
        : OutageDataUaService(region: region).fetch();
  }

  Future<Map<String, FullSchedule>?> _tryLightweightDesktopFallback(
      DtekRegion region) async {
    if (!_enableDesktopFallback) return null;
    try {
      final fromWorker = await _fetchFromWorker(region);
      if (fromWorker.isNotEmpty) {
        AppLogger.i(
          'Desktop fallback succeeded via Worker API for ${region.id}',
          tag: 'ScheduleSync',
        );
        return fromWorker;
      }
    } catch (workerError) {
      AppLogger.w(
        'Desktop Worker fallback unavailable for ${region.id}; trying outage-data-ua JSON',
        tag: 'ScheduleSync',
        error: workerError.runtimeType,
      );
    }
    try {
      final fromMirror = await _fetchFromOutageDataUa(region);
      if (fromMirror.isNotEmpty) {
        AppLogger.i(
          'Desktop fallback succeeded via outage-data-ua JSON for ${region.id}',
          tag: 'ScheduleSync',
        );
        return fromMirror;
      }
    } catch (mirrorError) {
      AppLogger.w(
        'Desktop outage-data-ua fallback unavailable for ${region.id}',
        tag: 'ScheduleSync',
        error: mirrorError.runtimeType,
      );
    }
    return null;
  }

  Future<Map<String, FullSchedule>> _fetchSchedules({
    bool ignoreVerificationHold = false,
  }) async {
    Set<DtekRegion> activeRegions = const {DtekRegion.krem};
    try {
      activeRegions = await PreferencesHelper.resolveActiveRegions();
    } catch (e) {
      AppLogger.w(
        'Could not resolve active regions; defaulting to KREM',
        tag: 'ScheduleSync',
        error: e.runtimeType,
      );
    }
    final regionsToPoll = activeRegions.isEmpty
        ? const [DtekRegion.krem]
        : (activeRegions.toList()..sort((a, b) => a.index.compareTo(b.index)));

    if (Platform.isAndroid) {
      final merged = <String, FullSchedule>{};
      Object? lastError;
      DtekVerificationRequiredException? verificationError;
      for (final region in regionsToPoll) {
        try {
          final regional = await _fetchFromWorker(region);
          for (final entry in regional.entries) {
            merged[qualifyGroup(region, entry.key)] = entry.value;
          }
          unawaited(_refreshStaleEmergencyDirectly(region: region));
          continue;
        } catch (error) {
          lastError = error;
          AppLogger.w(
              'Worker schedules unavailable for ${region.id}; trying lightweight outage-data-ua JSON',
              tag: 'ScheduleSync',
              error: error.runtimeType);
        }

        try {
          final regional = await _fetchFromOutageDataUa(region);
          for (final entry in regional.entries) {
            merged[qualifyGroup(region, entry.key)] = entry.value;
          }
          unawaited(_refreshStaleEmergencyDirectly(region: region));
          continue;
        } catch (mirrorError) {
          lastError = mirrorError;
          AppLogger.w(
              'outage-data-ua unavailable for ${region.id}; trying direct parser',
              tag: 'ScheduleSync',
              error: mirrorError.runtimeType);
        }

        final parser = region == DtekRegion.krem
            ? _parser
            : ParserService.forRegion(region);
        try {
          if (ignoreVerificationHold && parser.isInteractiveChallengePaused()) {
            parser.allowNextFetchDuringVerificationHold();
          }
          final regional = await parser.fetchAllSchedules();
          for (final entry in regional.entries) {
            merged[qualifyGroup(region, entry.key)] = entry.value;
          }
          if (regional.isEmpty &&
              parser.isVerificationRequired &&
              verificationError == null) {
            verificationError = const DtekVerificationRequiredException();
          }
        } catch (parserError) {
          lastError = parserError;
          if ((parserError is DtekVerificationRequiredException ||
                  parser.isVerificationRequired) &&
              verificationError == null) {
            verificationError = const DtekVerificationRequiredException();
          }
        }
      }
      if (merged.isNotEmpty) return merged;
      if (verificationError != null || _parser.isVerificationRequired) {
        throw verificationError ?? const DtekVerificationRequiredException();
      }
      if (lastError != null) throw lastError;
    }

    if (regionsToPoll.length == 1 && regionsToPoll.single == DtekRegion.krem) {
      if (ignoreVerificationHold && _parser.isInteractiveChallengePaused()) {
        _parser.allowNextFetchDuringVerificationHold();
      }
      Object? directError;
      try {
        final schedules = await _parser.fetchAllSchedules();
        if (schedules.isNotEmpty) return schedules;
      } catch (error) {
        directError = error;
      }
      final fallback = await _tryLightweightDesktopFallback(DtekRegion.krem);
      if (fallback != null && fallback.isNotEmpty) return fallback;
      if (_parser.isVerificationRequired) {
        throw const DtekVerificationRequiredException();
      }
      if (directError != null) throw directError;
      return const {};
    }

    final merged = <String, FullSchedule>{};
    Object? lastError;
    DtekVerificationRequiredException? verificationError;
    for (final region in regionsToPoll) {
      final parser =
          region == DtekRegion.krem ? _parser : ParserService.forRegion(region);
      var fetchedDirect = false;
      try {
        if (ignoreVerificationHold && parser.isInteractiveChallengePaused()) {
          parser.allowNextFetchDuringVerificationHold();
        }
        final regional = await parser.fetchAllSchedules();
        if (regional.isNotEmpty) {
          for (final entry in regional.entries) {
            merged[qualifyGroup(region, entry.key)] = entry.value;
          }
          fetchedDirect = true;
        }
      } catch (error) {
        lastError = error;
        AppLogger.w(
          'Direct schedule fetch failed for ${region.id}',
          tag: 'ScheduleSync',
          error: error.runtimeType,
        );
        if (parser.isVerificationRequired && verificationError == null) {
          verificationError = const DtekVerificationRequiredException();
        }
      }
      if (!fetchedDirect) {
        final fallback = await _tryLightweightDesktopFallback(region);
        if (fallback != null && fallback.isNotEmpty) {
          for (final entry in fallback.entries) {
            merged[qualifyGroup(region, entry.key)] = entry.value;
          }
        } else if (parser.isVerificationRequired && verificationError == null) {
          verificationError = const DtekVerificationRequiredException();
        }
      }
    }
    if (merged.isNotEmpty) return merged;
    if (verificationError != null || _parser.isVerificationRequired) {
      throw verificationError ?? const DtekVerificationRequiredException();
    }
    if (lastError != null) throw lastError;
    return merged;
  }

  Future<void> _refreshStaleEmergencyDirectly(
      {DtekRegion region = DtekRegion.krem}) async {
    try {
      final status = await EmergencyStatusService().read(region: region);
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      if (status.active == true && !status.isFreshAt(nowMs)) {
        AppLogger.i(
          'Emergency status (${region.id}) still stale after Worker sync; refreshing directly from DTEK',
          tag: 'ScheduleSync',
        );
        final parser = region == DtekRegion.krem
            ? _parser
            : ParserService.forRegion(region);
        await parser.fetchSnapshot();
      }
    } catch (error) {
      AppLogger.d(
          'Direct stale-emergency fallback skipped for ${region.id} (${error.runtimeType})',
          tag: 'ScheduleSync');
    }
  }

  Future<ParserFetchResult> fetchSnapshotAndPublish({
    DtekRegion region = DtekRegion.krem,
  }) async {
    final parser =
        region == DtekRegion.krem ? _parser : ParserService.forRegion(region);
    final result = await parser.fetchSnapshot();
    if (result.schedules.isEmpty) {
      if (result.emergency != null) return result;
      if (result.interactiveChallengeRequired) {
        throw const DtekVerificationRequiredException();
      }
      throw StateError('No schedules received');
    }
    lastFetchTime = DateTime.now();
    final qualified = region == DtekRegion.krem
        ? result.schedules
        : {
            for (final entry in result.schedules.entries)
              qualifyGroup(region, entry.key): entry.value,
          };
    _publish(qualified);
    return result;
  }

  /// Розрахунок статистики відключень для кожної групи перед оновленням.
  Map<String, int> computeOldStats(Map<String, FullSchedule> schedules) {
    final Map<String, int> stats = {};
    if (schedules.isNotEmpty) {
      for (var entry in schedules.entries) {
        final group = entry.key;
        final schedule = entry.value;
        stats["${group}_today"] =
            ScheduleCalculationService.calculateOutageMinutes(schedule.today);
        stats["${group}_tomorrow"] =
            ScheduleCalculationService.calculateOutageMinutes(
                schedule.tomorrow);
      }
    }
    return stats;
  }

  /// Виконання виклику синхронізації з перевіркою кулдаунів та блокуванням паралельних запитів.
  Future<ScheduleSyncResult> syncSchedules({
    bool force = false,
    bool hasExistingData = false,
  }) async {
    if (_isFetching) {
      AppLogger.d("⏳ Fetch already in progress, skipping duplicate request",
          tag: 'Main');
      return const ScheduleSyncResult.alreadyFetching();
    }

    if (!force &&
        hasExistingData &&
        lastFetchTime != null &&
        DateTime.now().difference(lastFetchTime!) < cooldown) {
      AppLogger.d("⏳ Data is fresh (cooldown active), skipping fetch",
          tag: 'Main');
      return const ScheduleSyncResult.cooldownActive();
    }

    _isFetching = true;
    _fetchCompleted = Completer<void>();

    try {
      final allData = await _fetchSchedules(ignoreVerificationHold: force);
      if (allData.isEmpty) throw Exception("Пустий список");

      lastFetchTime = DateTime.now();
      _publish(allData);
      return ScheduleSyncResult.success(allData);
    } catch (e) {
      AppLogger.e("Error loading data", tag: 'Main', error: e);
      return ScheduleSyncResult.failure(e);
    } finally {
      _isFetching = false;
      _fetchCompleted!.complete();
    }
  }

  /// Повний оркестратор процесу завантаження, синхронізації та делегування життєвого циклу.
  Future<void> sync({
    bool silent = false,
    bool force = false,
    required bool hasExistingData,
    required bool isHistoryMode,
    required Future<void> Function() onCooldownSkipped,
    required Future<bool> Function() onEnsureCache,
    required void Function() onFetchStart,
    required void Function() onBeforeFetch,
    required Future<void> Function(Map<String, FullSchedule> allData)
        onFetchSuccess,
    required void Function(Object error) onFetchError,
  }) async {
    if (_isFetching) {
      AndroidFetchDiagnostics.current
          ?.event('sync_skipped', {'reason': 'already_fetching'});
      AppLogger.d("⏳ Fetch already in progress, skipping duplicate request",
          tag: 'Main');
      return;
    }

    if (!force &&
        hasExistingData &&
        lastFetchTime != null &&
        DateTime.now().difference(lastFetchTime!) < cooldown) {
      AppLogger.d("⏳ Data is fresh (cooldown active), skipping fetch",
          tag: 'Main');
      AndroidFetchDiagnostics.current?.event('sync_skipped', {
        'reason': 'cooldown',
        'lastFetchAt': lastFetchTime?.toUtc().toIso8601String(),
      });
      if (!silent && !isHistoryMode) {
        await onCooldownSkipped();
      }
      return;
    }

    _isFetching = true;
    _fetchCompleted = Completer<void>();

    try {
      if (!silent) {
        final proceed = await onEnsureCache();
        if (!proceed) return;

        if (!isHistoryMode) {
          onFetchStart();
        }
      }

      onBeforeFetch();

      final allData = await _fetchSchedules(ignoreVerificationHold: force);
      if (allData.isEmpty) {
        AndroidFetchDiagnostics.current
            ?.event('sync_empty_schedule', {}, level: AppLogLevel.warning);
        await _historyService.logAction(
            "Парсер: Помилка — список графіків порожній (не вдалося завантажити)",
            level: "ERROR");
        throw Exception("Пустий список");
      }

      lastFetchTime = DateTime.now();
      _publish(allData);

      await onFetchSuccess(allData);
      AndroidFetchDiagnostics.current
          ?.event('sync_applied', {'groups': allData.length});
      await _historyService.logAction(
          "Парсер: Синхронізація успішна — застосовано графіки для ${allData.length} груп");
    } catch (e) {
      AndroidFetchDiagnostics.current?.event(
          'sync_error',
          {
            'isHistoryMode': isHistoryMode,
            ...AndroidFetchDiagnostics.errorFields(e),
          },
          level: AppLogLevel.error);
      if (!isHistoryMode) {
        onFetchError(e);
      }
      AppLogger.e("Error loading data", tag: 'Main', error: e);
    } finally {
      _isFetching = false;
      _fetchCompleted!.complete();
    }
  }
}
