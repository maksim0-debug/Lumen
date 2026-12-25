import 'dart:async';
import '../../services/android_outage_notifications.dart';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../models/address_models.dart';
import '../../models/data_source_mode.dart';
import '../../models/dtek_region.dart';
import '../../models/emergency_status.dart';
import '../../models/kyiv_oblast_raion.dart';
import '../../services/address_outage_notification_service.dart';
import '../../services/address_storage_service.dart';
import '../../services/dtek_address_service.dart';
import '../../services/emergency_status_service.dart';
import '../../models/hour_segment.dart';
import '../../models/power_event.dart';
import '../../models/schedule_status.dart';
import '../../models/schedule_view_mode.dart';
import '../../services/achievement_service.dart';
import '../../services/app_logger.dart';
import '../../services/android_fetch_diagnostics.dart';
import '../../services/darkness_theme_service.dart';
import '../../services/desktop_sync_service.dart';
import '../../services/fcm_service.dart';
import '../../services/fcm_test_notification_service.dart';
import '../../services/history_service.dart';
import '../../services/hour_segment_service.dart';
import '../../services/notification_service.dart';
import '../../services/parser_service.dart';
import '../../services/power_monitor_service.dart';
import '../../services/preferences_helper.dart';
import '../../services/schedule_calculation_service.dart';
import '../../services/schedule_notification_coordinator.dart';
import '../../services/schedule_sync_service.dart';
import '../../services/schedule_clock.dart';
import '../../services/schedule_version_filter.dart';
import '../../services/schedule_change_notification_service.dart';
import '../../models/schedule_change_event.dart';
import '../../utils/app_formatters.dart';
import 'home_state.dart';
import 'schedule_version_preferences.dart';

export 'home_state.dart';

class HomeNotifier extends Notifier<HomeState> {
  final NotificationService? _customNotifier;
  final ScheduleNotificationCoordinator? _customScheduleNotificationCoordinator;
  final ScheduleSyncService? _customScheduleSyncService;
  final PowerMonitorService? _customPowerMonitor;
  final AchievementService? _customAchievementService;
  final HistoryService? _customHistoryService;
  final EmergencyStatusService? _customEmergencyStatusService;
  final AddressStorageService? _customAddressStorageService;
  final DtekAddressService? _customDtekAddressService;
  final AddressOutageNotificationService? _customAddressNotificationService;
  final Future<bool> Function(ParserFetchResult)?
      _customPublishVerifiedDesktopResult;

  final DateTime Function() _now;

  HomeNotifier({
    DateTime Function()? now,
    NotificationService? notifier,
    ScheduleNotificationCoordinator? scheduleNotificationCoordinator,
    ScheduleSyncService? scheduleSyncService,
    PowerMonitorService? powerMonitor,
    AchievementService? achievementService,
    HistoryService? historyService,
    EmergencyStatusService? emergencyStatusService,
    AddressStorageService? addressStorageService,
    DtekAddressService? dtekAddressService,
    AddressOutageNotificationService? addressNotificationService,
    Future<bool> Function(ParserFetchResult)? publishVerifiedDesktopResult,
  })  : _now = now ?? ScheduleClock.now,
        _customNotifier = notifier,
        _customScheduleNotificationCoordinator =
            scheduleNotificationCoordinator,
        _customScheduleSyncService = scheduleSyncService,
        _customPowerMonitor = powerMonitor,
        _customAchievementService = achievementService,
        _customHistoryService = historyService,
        _customEmergencyStatusService = emergencyStatusService,
        _customAddressStorageService = addressStorageService,
        _customDtekAddressService = dtekAddressService,
        _customAddressNotificationService = addressNotificationService,
        _customPublishVerifiedDesktopResult = publishVerifiedDesktopResult;

  late final NotificationService _notifier;
  late final ScheduleNotificationCoordinator _scheduleNotificationCoordinator;
  late final ScheduleSyncService _scheduleSyncService;
  late final PowerMonitorService _powerMonitor;
  late final AchievementService _achievementService;
  late final HistoryService _historyService;
  late final EmergencyStatusService _emergencyService;
  late final AddressStorageService _addressStorage;
  late final DtekAddressService _addressService;
  late final AddressOutageNotificationService _addressNotificationService;
  String? _versionsGroup;
  DateTime? _versionsDate;

  int _realOutageLoadRequestId = 0;
  int _historyLoadRequestId = 0;
  int _houseStatusRequestId = 0;
  bool _pendingRegionReload = false;

  void _ensureScheduleLoadedForActiveRegion({required String source}) {
    if (!ref.mounted ||
        state.isHistoryMode ||
        state.currentGroup.isEmpty ||
        state.currentFullSchedule != null) {
      return;
    }
    if (state.isRefreshing || _scheduleSyncService.isFetching) {
      if (!state.isLoading) {
        state = state.copyWith(
          isLoading: true,
          statusMessage: 'Завантаження графіка...',
          statusColor: Colors.orange,
        );
      }
      if (_pendingRegionReload) return;
      _pendingRegionReload = true;
      unawaited(() async {
        try {
          await _scheduleSyncService.waitForIdle();
        } finally {
          _pendingRegionReload = false;
        }
        if (!ref.mounted ||
            state.isHistoryMode ||
            state.currentGroup.isEmpty ||
            state.currentFullSchedule != null) {
          return;
        }
        await loadData(
          silent: false,
          force: true,
          diagnosticSource: source,
        );
      }());
      return;
    }
    state = state.copyWith(
      isLoading: true,
      statusMessage: 'Завантаження графіка...',
      statusColor: Colors.orange,
    );
    unawaited(loadData(
      silent: false,
      force: true,
      diagnosticSource: source,
    ));
  }

  StreamSubscription? _fcmSubscription;
  StreamSubscription<Map<String, FullSchedule>>? _scheduleSubscription;
  StreamSubscription<EmergencyStatus>? _emergencySubscription;
  StreamSubscription<List<SavedAddress>>? _addressesSubscription;
  StreamSubscription<Map<String, HouseOutageStatus>>? _addressStatusesSubscription;
  StreamSubscription<DtekVerificationState>? _verificationSubscription;
  StreamSubscription<DtekVerificationState>? _kemVerificationSubscription;
  EmergencyStatus _emergencyStatus = const EmergencyStatus();
  final Map<DtekRegion, EmergencyStatus> _emergencyStatusByRegion = {};
  final Map<DtekRegion, bool> _verificationByRegion = {};

  @override
  HomeState build() {
    final initialDay = ScheduleClock.day(_now());
    _displayedScheduleDay = initialDay;
    _lastRolloverCheckDay = initialDay;
    _tomorrowSelectedOnDay = null;
    _notifier = _customNotifier ?? NotificationService();
    _scheduleNotificationCoordinator = _customScheduleNotificationCoordinator ??
        ScheduleNotificationCoordinator(notifier: _notifier);
    _scheduleSyncService = _customScheduleSyncService ?? ScheduleSyncService();
    _powerMonitor = _customPowerMonitor ?? PowerMonitorService();
    _achievementService = _customAchievementService ?? AchievementService();
    _historyService = _customHistoryService ?? HistoryService();
    _emergencyService =
        _customEmergencyStatusService ?? EmergencyStatusService();
    _addressStorage = _customAddressStorageService ?? AddressStorageService();
    _addressService = _customDtekAddressService ?? DtekAddressService();
    _addressNotificationService = _customAddressNotificationService ??
        AddressOutageNotificationService();

    ref.listen(scheduleVersionPreferencesProvider, (previous, next) {
      if (state.hideUnchangedScheduleVersions == next.hideUnchanged) return;
      state = state.copyWith(hideUnchangedScheduleVersions: next.hideUnchanged);
      final index =
          state.versionProjection.representativeFor(state.selectedVersionIndex);
      if (index >= 0 && index != state.selectedVersionIndex) {
        selectVersion(index);
      }
    });

    _fcmSubscription = FcmService.onMessageStream.listen((message) async {
      if (!ref.mounted) return;
      if (FcmTestNotificationService.isTest(message.data)) return;
      if (message.data['snapshot'] != null ||
          message.data['type'] == 'schedule_snapshot') {
        final schedules = await _scheduleSyncService.loadCachedData();
        if (ref.mounted && schedules.isNotEmpty) {
          await _applySyncedSchedules(schedules);
        }
        return;
      }
      if (EmergencyPush.isEmergency(message.data)) {
        await refreshEmergencyStatus();
        if (ref.mounted &&
            EmergencyPush.parse(
                    message.data, DateTime.now().millisecondsSinceEpoch) ==
                null) {
          // Older workers did not attach a timestamp. Refresh rather than
          // treating a missing boolean as a cancellation.
          unawaited(loadData(
              silent: true,
              force: true,
              diagnosticSource: 'foreground_emergency_push'));
        }
        return;
      }
      AppLogger.i(
          "🔄 FCM оновлення отримано у foreground. Оновлюємо розклад...",
          tag: 'HomeNotifier');
      if (!state.isHistoryMode) {
        loadData(force: true, diagnosticSource: 'foreground_schedule_push');
      }
    });

    _emergencySubscription =
        _emergencyService.changes.listen(_applyEmergencyStatus);

    _addressesSubscription = _addressStorage.addressesStream.listen((list) {
      if (!ref.mounted) return;
      final currentActiveId = state.activeAddress?.id;
      SavedAddress? updatedActive;
      if (currentActiveId != null) {
        for (final item in list) {
          if (item.id == currentActiveId) {
            updatedActive = item;
            break;
          }
        }
      }
      state = state.copyWith(
        savedAddresses: list,
        activeAddress: updatedActive,
        clearActiveAddress: currentActiveId != null && updatedActive == null,
      );
    });

    _addressStatusesSubscription =
        _addressStorage.statusesStream.listen((statuses) {
      if (!ref.mounted) return;
      state = state.copyWith(addressStatuses: statuses);
    });

    _scheduleSubscription =
        ScheduleSyncService.onSyncCompleted.listen((schedules) {
      if (!ref.mounted || _scheduleSyncService.isFetching) return;
      unawaited(_applySyncedSchedules(schedules).catchError((Object error) {
        AppLogger.e('Cannot apply synchronized schedule',
            tag: 'HomeNotifier', error: error);
      }));
    });

    _verificationSubscription =
        _scheduleSyncService.parser.verificationChanges.listen((verification) {
      if (!ref.mounted) return;
      _updateVerificationForRegion(DtekRegion.krem, verification.required);
    });

    final kemParser = _customDtekAddressService == null
        ? ParserService.forRegion(DtekRegion.kem)
        : null;
    if (kemParser != null) {
      _verificationByRegion[DtekRegion.kem] = kemParser.isVerificationRequired;
      _kemVerificationSubscription =
          kemParser.verificationChanges.listen((verification) {
        if (!ref.mounted) return;
        _updateVerificationForRegion(DtekRegion.kem, verification.required);
      });
    }

    ref.onDispose(() {
      _powerMonitor.onStatusChanged = null;
      _powerMonitor.removeEventsSyncedListener(_onPowerEventsSynced);
      _fcmSubscription?.cancel();
      _scheduleSubscription?.cancel();
      _emergencySubscription?.cancel();
      _addressesSubscription?.cancel();
      _addressStatusesSubscription?.cancel();
      _verificationSubscription?.cancel();
      _kemVerificationSubscription?.cancel();
    });

    _verificationByRegion[DtekRegion.krem] =
        _scheduleSyncService.parser.isVerificationRequired;

    return HomeState(
      hideUnchangedScheduleVersions:
          ref.read(scheduleVersionPreferencesProvider).hideUnchanged,
      isDtekVerificationRequired:
          _scheduleSyncService.parser.isVerificationRequired,
      verificationRequiredByRegion:
          Map<DtekRegion, bool>.unmodifiable(_verificationByRegion),
    );
  }

  void _updateVerificationForRegion(DtekRegion region, bool required) {
    if (_verificationByRegion[region] == required &&
        (region != state.currentRegion ||
            state.isDtekVerificationRequired == required)) {
      return;
    }
    _verificationByRegion[region] = required;
    state = state.copyWith(
      isDtekVerificationRequired:
          _verificationByRegion[state.currentRegion] ?? false,
      verificationRequiredByRegion:
          Map<DtekRegion, bool>.unmodifiable(_verificationByRegion),
    );
  }

  DtekAddressService _addressServiceFor(DtekRegion region) {
    if (_customDtekAddressService != null) return _customDtekAddressService!;
    if (region == DtekRegion.kem) {
      return DtekAddressService.forRegion(DtekRegion.kem);
    }
    return _addressService;
  }

  PowerMonitorService get powerMonitor => _powerMonitor;
  NotificationService get notifier => _notifier;
  AchievementService get achievementService => _achievementService;
  EmergencyStatus get emergencyStatus => _emergencyStatus;
  ParserService get parserService => _scheduleSyncService.parser;

  ParserService parserServiceFor(DtekRegion region) {
    if (region == DtekRegion.kem) {
      return ParserService.forRegion(DtekRegion.kem);
    }
    return _scheduleSyncService.parser;
  }

  /// Applies schedules captured from the user-completed visible verification
  /// screen and forwards the verified HTML to the Cloudflare Worker on desktop.
  Future<bool> applyInteractiveVerificationResult(
    ParserFetchResult result, {
    DtekRegion? region,
  }) async {
    if (!ref.mounted) return false;
    final targetRegion = region ?? state.currentRegion;
    _updateVerificationForRegion(targetRegion, false);
    if (result.schedules.isNotEmpty) {
      final qualifiedIncoming = <String, FullSchedule>{};
      for (final entry in result.schedules.entries) {
        final key = targetRegion == DtekRegion.krem
            ? entry.key
            : qualifyGroup(targetRegion, entry.key);
        qualifiedIncoming[key] = entry.value;
      }
      if (targetRegion == DtekRegion.krem) {
        _scheduleSyncService.applyVerifiedSchedules(qualifiedIncoming);
      }
      final merged = Map<String, FullSchedule>.from(state.allSchedules)
        ..addAll(qualifiedIncoming);
      await _applySyncedSchedules(merged);
      if (!ref.mounted) return false;
    }
    await refreshEmergencyStatus();
    if (!ref.mounted) return false;
    if (state.activeAddress != null) {
      unawaited(refreshActiveHouseStatus(forceRefresh: true));
    }
    final publishDesktop = _customPublishVerifiedDesktopResult ??
        DesktopSyncService().publishVerifiedResult;
    try {
      return await publishDesktop(result);
    } catch (error) {
      AppLogger.w('Cannot publish verified schedule to Worker: $error',
          tag: 'HomeNotifier');
      return false;
    }
  }

  Future<bool> acknowledgeDisplayedEmergency(EmergencyStatus status) async {
    final accepted = await _emergencyService.acknowledge(status);
    if (Platform.isAndroid && accepted) {
      await AndroidOutageNotifications.dismiss(
          NotificationService.emergencyNotificationIdFor(status.region),
          AndroidOutageNotifications.emergencyTagFor(status.region),
          version: status.changedAt);
    }
    return accepted;
  }

  Future<void> refreshEmergencyStatus({DtekRegion? region}) async {
    final status =
        await _emergencyService.read(region: region ?? state.currentRegion);
    if (ref.mounted) {
      _applyEmergencyStatus(status);
    }
  }

  void _applyEmergencyStatus(EmergencyStatus status) {
    if (!ref.mounted) return;
    final region = status.region;
    final previous = _emergencyStatusByRegion[region];
    if (previous != null && status.seenAt < previous.seenAt) return;
    _emergencyStatusByRegion[region] = status;
    if (region != state.currentRegion) return;
    _emergencyStatus = status;
    state = state.copyWith(
      isEmergencyActive: status.active == true,
      isEmergencyPossible: status.isPossible,
      emergencyNoticeText: status.noticeText,
      emergencyScope: status.scope,
      clearEmergencyScope: status.scope == null,
      emergencyAffectedRaions: status.affectedRaions,
      isEmergencyStatusStale:
          !status.isFreshAt(DateTime.now().millisecondsSinceEpoch),
    );
  }

  void _syncEmergencyStateForActiveRegion() {
    final status =
        _emergencyStatusByRegion[state.currentRegion] ??
        EmergencyStatus(region: state.currentRegion);
    _emergencyStatus = status;
    state = state.copyWith(
      isEmergencyActive: status.active == true,
      isEmergencyPossible: status.isPossible,
      emergencyNoticeText: status.noticeText,
      emergencyScope: status.scope,
      clearEmergencyScope: status.scope == null,
      emergencyAffectedRaions: status.affectedRaions,
      isEmergencyStatusStale:
          !status.isFreshAt(DateTime.now().millisecondsSinceEpoch),
    );
  }

  DateTime get _currentDisplayDate => state.displayDateAt(_now());

  static int _calendarDayDelta(DateTime from, DateTime to) {
    final start = DateTime.utc(from.year, from.month, from.day);
    final end = DateTime.utc(to.year, to.month, to.day);
    return end.difference(start).inDays;
  }

  static Map<String, FullSchedule> _rotateSchedulesForDayDelta(
    Map<String, FullSchedule> schedules,
    int dayDelta,
  ) {
    if (schedules.isEmpty || dayDelta <= 0) return schedules;
    return {
      for (final entry in schedules.entries)
        entry.key: FullSchedule(
          today: dayDelta == 1 ? entry.value.tomorrow : DailySchedule.empty(),
          tomorrow: DailySchedule.empty(),
          lastUpdatedSource: entry.value.lastUpdatedSource,
        ),
    };
  }

  // --- RECALCULATE DISPLAY DATA ---
  void recalculateDisplayData() {
    final displayDate = _currentDisplayDate;
    DailySchedule? currentDisplay;
    final activeSchedule = state.currentFullSchedule;

    if (state.viewMode == ScheduleViewMode.today) {
      if (state.historyVersions.isNotEmpty &&
          state.selectedVersionIndex >= 0 &&
          state.historySchedule != null) {
        currentDisplay = state.historySchedule;
      } else {
        currentDisplay = activeSchedule?.today;
      }
    } else if (state.viewMode == ScheduleViewMode.tomorrow) {
      if (state.historyVersions.isNotEmpty &&
          state.selectedVersionIndex >= 0 &&
          state.historySchedule != null) {
        currentDisplay = state.historySchedule;
      } else {
        currentDisplay = activeSchedule?.tomorrow;
      }
    } else if (state.viewMode == ScheduleViewMode.yesterday ||
        state.viewMode == ScheduleViewMode.history) {
      currentDisplay = state.historySchedule;
    }

    if (state.powerMonitorEnabled &&
        state.dataSourceMode == DataSourceMode.real) {
      final realSchedule =
          ScheduleCalculationService.buildRealScheduleFromIntervals(
        state.realOutageIntervals,
        displayDate,
        baseSchedule: currentDisplay,
      );
      final now = ScheduleClock.from(_now());
      final isFuture = !DateUtils.isSameDay(displayDate, now) &&
          DateTime(displayDate.year, displayDate.month, displayDate.day)
              .isAfter(DateTime(now.year, now.month, now.day));
      final cachedIntervals = isFuture
          ? ScheduleCalculationService.generateIntervals(currentDisplay)
          : ScheduleCalculationService.generateRealIntervals(
              state.realOutageIntervals,
              displayDate,
              isOffline: _powerMonitor.isOffline,
              baseSchedule: currentDisplay,
            );
      final realHourSegments = _computeAllHourSegments(
        state.realOutageIntervals,
        displayDate,
        baseSchedule: currentDisplay,
      );
      state = state.copyWith(
        currentDisplaySchedule: realSchedule,
        cachedIntervals: cachedIntervals,
        realHourSegments: realHourSegments,
        isRealSourceConfigured: _powerMonitor.isSourceConfigured,
      );
    } else {
      final cachedIntervals =
          ScheduleCalculationService.generateIntervals(currentDisplay);
      state = state.copyWith(
        currentDisplaySchedule: currentDisplay,
        clearCurrentDisplaySchedule: currentDisplay == null,
        cachedIntervals: cachedIntervals,
        clearRealHourSegments: true,
        isRealSourceConfigured: _powerMonitor.isSourceConfigured,
      );
    }
  }

  List<List<HourSegment>> _computeAllHourSegments(
    List<PowerOutageInterval> intervals,
    DateTime date, {
    DailySchedule? baseSchedule,
  }) {
    DailySchedule? forecast = baseSchedule;
    if (forecast == null || forecast.isEmpty) {
      final now = ScheduleClock.from(_now());
      final isToday = date.year == now.year &&
          date.month == now.month &&
          date.day == now.day;
      final activeSchedule = state.currentFullSchedule;
      if (activeSchedule != null) {
        if (isToday) {
          forecast = activeSchedule.today;
        } else {
          final tomorrow = ScheduleClock.day(now, 1);
          if (date.year == tomorrow.year &&
              date.month == tomorrow.month &&
              date.day == tomorrow.day) {
            forecast = activeSchedule.tomorrow;
          }
        }
      }
    }
    return HourSegmentService.computeAllHourSegments(intervals, date,
        forecast: forecast);
  }

  // --- 1. CHANGE GROUP ---
  Future<void> changeGroup(String? newGroup, {DtekRegion? region}) async {
    if (newGroup == null) return;
    final parsed = parseQualifiedGroup(newGroup);
    final targetRegion = region ??
        (newGroup.contains(':') ? parsed.region : state.currentRegion);
    final bareGroup = parsed.group.trim();
    final previousRegion = state.currentRegion;
    if (targetRegion == state.currentRegion &&
        bareGroup == state.currentGroup) {
      return;
    }
    final qualified = bareGroup.isEmpty
        ? ''
        : qualifyGroup(targetRegion, bareGroup);

    try {
      final prefs = await PreferencesHelper.getSafeInstance();
      if (qualified.isNotEmpty) {
        if (Platform.isAndroid && targetRegion == DtekRegion.krem) {
          await ScheduleChangeNotificationService()
              .updatePreferences(selectedGroup: bareGroup);
          await prefs.reload();
        } else {
          if ((prefs.getStringList('notification_groups') ?? []).isEmpty) {
            // Preserve the effective notification choice for legacy preferences.
            if (!await prefs.setStringList('notification_groups',
                PreferencesHelper.getActiveNotificationGroups(prefs))) {
              throw StateError('Cannot persist schedule notification groups');
            }
          }
          if (!await prefs.setString('selected_group', qualified)) {
            throw StateError('Cannot persist viewed schedule group');
          }
        }
      }
      state = state.copyWith(
          notificationGroups:
              PreferencesHelper.getActiveNotificationGroups(prefs));
    } catch (e) {
      AppLogger.e("Error saving group preference", tag: 'Main', error: e);
    }
    if (!ref.mounted) return;

    state = state.copyWith(
      currentRegion: targetRegion,
      currentGroup: bareGroup,
      isDtekVerificationRequired:
          _verificationByRegion[targetRegion] ?? false,
      historyVersions: const [],
      selectedVersionIndex: -1,
      clearHistorySchedule: true,
      wasUpdated: false,
    );
    _syncEmergencyStateForActiveRegion();
    recalculateDisplayData();

    // Трекер для ачівки "Громадянин"
    _achievementService.trackGroupChange();

    if (bareGroup.isNotEmpty) {
      if (state.viewMode == ScheduleViewMode.today ||
          state.viewMode == ScheduleViewMode.tomorrow) {
        await refreshVersionsForCurrentMode();
        if (!ref.mounted) return;
      } else if (state.isHistoryMode) {
        final targetDate = state.displayDate;
        await loadHistoryData(targetDate);
        if (!ref.mounted) return;
      }
    }

    await updateNotificationsOnly();
    if (!ref.mounted) return;
    await updateStatusDate();
    if (!ref.mounted) return;
    recalculateDisplayData();

    if (bareGroup.isNotEmpty &&
        state.currentFullSchedule == null &&
        (previousRegion != targetRegion || targetRegion == DtekRegion.kem)) {
      _ensureScheduleLoadedForActiveRegion(source: 'group_selected');
    }
  }

  // --- 2. SWITCH MODE ---
  Future<void> switchMode(DataSourceMode mode) async {
    if (!state.powerMonitorEnabled) return;
    if (state.dataSourceMode == mode) return;

    state = state.copyWith(dataSourceMode: mode);
    recalculateDisplayData();

    if (mode == DataSourceMode.real) {
      await loadRealOutageData(state.displayDate);
      if (!ref.mounted) return;
      recalculateDisplayData();
    }
  }

  Future<void> setDataSourceMode(DataSourceMode mode) => switchMode(mode);

  Future<void> toggleDataSourceMode() async {
    if (!state.powerMonitorEnabled) return;
    final next = state.dataSourceMode == DataSourceMode.real
        ? DataSourceMode.predicted
        : DataSourceMode.real;
    await switchMode(next);
  }

  Future<void> cycleGroup(int direction) async {
    if (direction == 0) return;
    final regionGroups = state.availableGroupsForRegion(state.currentRegion);
    if (regionGroups.isEmpty) return;
    final nextGroup =
        ParserService.cycleGroupFor(regionGroups, state.currentGroup, direction);
    await changeGroup(nextGroup, region: state.currentRegion);
  }

  Future<void> selectGroupByIndex(int groupNumber) async {
    // Digit shortcuts 1..6 map strictly to Oblast's GPV1..GPV6 pairs.
    if (state.currentRegion != DtekRegion.krem) return;
    if (groupNumber < 1 || groupNumber > 6) return;
    final matching = ParserService.allGroups
        .where(
            (g) => g.startsWith("GPV$groupNumber.") || g == "GPV$groupNumber")
        .toList();
    if (matching.isEmpty) return;
    if (matching.length == 1) {
      await changeGroup(matching.first, region: DtekRegion.krem);
      return;
    }
    final currentSubIdx = matching.indexOf(state.currentGroup);
    if (currentSubIdx != -1) {
      final nextSubIdx = (currentSubIdx + 1) % matching.length;
      await changeGroup(matching[nextSubIdx], region: DtekRegion.krem);
    } else {
      await changeGroup(matching.first, region: DtekRegion.krem);
    }
  }

  // --- 3. NAVIGATE DATE ---
  Future<void> navigateDate(int offset) async {
    if (offset == 0) return;

    final now = ScheduleClock.from(_now());
    final firstAllowed = DateTime(2024);
    DateTime current;
    switch (state.viewMode) {
      case ScheduleViewMode.today:
        current = DateTime(now.year, now.month, now.day);
        break;
      case ScheduleViewMode.yesterday:
        current = DateTime(now.year, now.month, now.day - 1);
        break;
      case ScheduleViewMode.tomorrow:
        current = DateTime(now.year, now.month, now.day + 1);
        break;
      case ScheduleViewMode.history:
        current =
            state.historyDate ?? DateTime(now.year, now.month, now.day - 1);
        break;
    }

    final newDate = DateTime(current.year, current.month, current.day + offset);
    final today = DateTime(now.year, now.month, now.day);
    final yesterday = DateTime(now.year, now.month, now.day - 1);
    final tomorrow = DateTime(now.year, now.month, now.day + 1);

    if (offset > 0 &&
        (state.viewMode == ScheduleViewMode.tomorrow ||
            newDate.isAfter(tomorrow))) {
      return;
    }
    if (offset < 0 &&
        (newDate.isBefore(firstAllowed) || state.isAtEarliestDate)) {
      return;
    }

    state = state.copyWith(wasUpdated: false);

    if (DateUtils.isSameDay(newDate, today)) {
      _tomorrowSelectedOnDay = null;
      state = state.copyWith(
        viewMode: ScheduleViewMode.today,
        historyVersions: const [],
        selectedVersionIndex: -1,
        clearHistorySchedule: true,
      );
      recalculateDisplayData();
      await refreshVersionsForCurrentMode();
      if (!ref.mounted) return;
      await updateStatusDate();
      if (!ref.mounted) return;

      if (state.dataSourceMode == DataSourceMode.real) {
        await loadRealOutageData(newDate);
        if (!ref.mounted) return;
        recalculateDisplayData();
      }
    } else if (DateUtils.isSameDay(newDate, yesterday)) {
      _tomorrowSelectedOnDay = null;
      state = state.copyWith(
        viewMode: ScheduleViewMode.yesterday,
        historyDate: newDate,
        historyVersions: const [],
        selectedVersionIndex: -1,
        clearHistorySchedule: true,
      );
      recalculateDisplayData();
      await loadHistoryData(newDate);
      if (!ref.mounted) return;
      if (state.dataSourceMode == DataSourceMode.real) {
        await loadRealOutageData(newDate);
        if (!ref.mounted) return;
        recalculateDisplayData();
      }
    } else if (DateUtils.isSameDay(newDate, tomorrow)) {
      _tomorrowSelectedOnDay = ScheduleClock.day(now);
      state = state.copyWith(
        viewMode: ScheduleViewMode.tomorrow,
        historyVersions: const [],
        selectedVersionIndex: -1,
        clearHistorySchedule: true,
      );
      recalculateDisplayData();
      await refreshVersionsForCurrentMode();
      if (!ref.mounted) return;
      await updateStatusDate();
      if (!ref.mounted) return;

      if (state.dataSourceMode == DataSourceMode.real) {
        await loadRealOutageData(tomorrow);
        if (!ref.mounted) return;
        recalculateDisplayData();
      }
    } else {
      _tomorrowSelectedOnDay = null;
      state = state.copyWith(
        viewMode: ScheduleViewMode.history,
        historyDate: newDate,
        historyVersions: const [],
        selectedVersionIndex: -1,
        clearHistorySchedule: true,
      );
      recalculateDisplayData();
      await loadHistoryData(newDate);
      if (!ref.mounted) return;
      if (state.dataSourceMode == DataSourceMode.real) {
        await loadRealOutageData(newDate);
        if (!ref.mounted) return;
        recalculateDisplayData();
      }
    }
  }

  // --- 4. SELECT VERSION ---
  ({String message, Color color}) _versionStatus(ScheduleVersion version) {
    final message = version.isCorrupt
        ? "Пошкоджені дані графіка: ${version.timeString}${state.isCachedData ? " (З пам'яті)" : ""}"
        : version.isUnavailable
            ? "Графік відсутній: ${version.timeString}${state.isCachedData ? " (З пам'яті)" : ""}"
            : "${state.isCachedData ? "З пам'яті" : "Оновлено ДТЕК"}: ${version.timeString}";
    return (
      message: message,
      color: state.isCachedData
          ? Colors.orange
          : version.isUnavailable || version.isCorrupt
              ? Colors.grey
              : Colors.green,
    );
  }

  void selectVersion(int index) {
    if (index < 0 || index >= state.historyVersions.length) return;
    index = state.versionProjection.representativeFor(index);
    final selectedVer = state.historyVersions[index];
    final status = _versionStatus(selectedVer);
    state = state.copyWith(
      selectedVersionIndex: index,
      historySchedule: selectedVer.toSchedule(),
      statusMessage: state.isHistoryMode ? state.statusMessage : status.message,
      statusColor: state.isHistoryMode ? state.statusColor : status.color,
    );
    recalculateDisplayData();
  }

  /// A modal callback must never resolve an old index against a newer list.
  void selectPublication(ScheduleVersion version,
      {required String group, required DateTime date}) {
    final activeKey = state.qualifiedCurrentGroup;
    if ((state.currentGroup != group && activeKey != group) ||
        !DateUtils.isSameDay(state.displayDate, date)) {
      return;
    }
    final index = state.historyVersions.indexWhere(version.isSamePublication);
    if (index >= 0) selectVersion(index);
  }

  /// Cycle through available schedule versions (+1 newer/next, -1 older/previous).
  void cycleVersion(int direction) {
    final projection = state.versionProjection;
    final visible = projection.visibleIndices;
    if (visible.length <= 1 || direction == 0) return;
    final currentIndex = state.selectedVersionIndex >= 0
        ? state.selectedVersionIndex
        : state.historyVersions.length - 1;
    final position =
        visible.indexOf(projection.representativeFor(currentIndex));
    final target =
        ((position < 0 ? visible.length - 1 : position) + direction) %
            visible.length;
    selectVersion(visible[target]);
  }

  // --- SELECT DATE ---
  Future<void> selectDate(DateTime picked) async {
    final now = ScheduleClock.from(_now());
    final today = DateTime(now.year, now.month, now.day);
    if (DateUtils.isSameDay(picked, today)) {
      await setViewMode(ScheduleViewMode.today);
      return;
    }
    final yesterday = DateTime(now.year, now.month, now.day - 1);
    if (DateUtils.isSameDay(picked, yesterday)) {
      await setViewMode(ScheduleViewMode.yesterday);
      _achievementService.trackHistoryView(picked);
      return;
    }

    _tomorrowSelectedOnDay = null;
    state = state.copyWith(
      wasUpdated: false,
      viewMode: ScheduleViewMode.history,
      historyDate: picked,
      historyVersions: const [],
      selectedVersionIndex: -1,
      clearHistorySchedule: true,
    );
    recalculateDisplayData();
    await loadHistoryData(picked);
    if (!ref.mounted) return;
    _achievementService.trackHistoryView(picked);
    if (state.dataSourceMode == DataSourceMode.real) {
      await loadRealOutageData(picked);
      if (!ref.mounted) return;
      recalculateDisplayData();
    }
  }

  void cancelDateSelection() {
    if (state.viewMode == ScheduleViewMode.history &&
        state.historyDate == null) {
      _tomorrowSelectedOnDay = null;
      state = state.copyWith(
        viewMode: ScheduleViewMode.today,
        historyVersions: const [],
        selectedVersionIndex: -1,
        clearHistorySchedule: true,
      );
      recalculateDisplayData();
    }
  }

  // --- SET VIEW MODE ---
  Future<void> setViewMode(ScheduleViewMode mode) async {
    final now = ScheduleClock.from(_now());
    if (state.viewMode == mode && mode != ScheduleViewMode.history) {
      if (mode == ScheduleViewMode.tomorrow) {
        _tomorrowSelectedOnDay = ScheduleClock.day(now);
      }
      return;
    }

    DateTime targetDate;
    if (mode == ScheduleViewMode.today) {
      targetDate = DateTime(now.year, now.month, now.day);
    } else if (mode == ScheduleViewMode.tomorrow) {
      targetDate = DateTime(now.year, now.month, now.day + 1);
    } else if (mode == ScheduleViewMode.yesterday) {
      targetDate = DateTime(now.year, now.month, now.day - 1);
    } else {
      targetDate =
          state.historyDate ?? DateTime(now.year, now.month, now.day - 1);
    }

    _tomorrowSelectedOnDay =
        mode == ScheduleViewMode.tomorrow ? ScheduleClock.day(now) : null;
    state = state.copyWith(
      wasUpdated: false,
      viewMode: mode,
      historyDate: (mode == ScheduleViewMode.history ||
              mode == ScheduleViewMode.yesterday)
          ? targetDate
          : null,
      clearHistoryDate:
          (mode == ScheduleViewMode.today || mode == ScheduleViewMode.tomorrow),
      historyVersions: const [],
      selectedVersionIndex: -1,
      clearHistorySchedule: true,
    );
    recalculateDisplayData();

    if (mode == ScheduleViewMode.today || mode == ScheduleViewMode.tomorrow) {
      await refreshVersionsForCurrentMode();
      if (!ref.mounted) return;
      await updateStatusDate();
      if (!ref.mounted) return;
    } else {
      await loadHistoryData(targetDate);
      if (!ref.mounted) return;
    }

    if (state.dataSourceMode == DataSourceMode.real) {
      await loadRealOutageData(targetDate);
      if (!ref.mounted) return;
      recalculateDisplayData();
    }
  }

  // --- LOAD PREFERENCES & DATA ---
  Future<void> loadSavedAddresses() async {
    try {
      final addresses = await _addressStorage.getAllAddresses();
      final statuses = await _addressStorage.readAllOutageStatuses();
      final activeId = await _addressStorage.getActiveAddressId();
      if (!ref.mounted) return;
      SavedAddress? active;
      if (activeId != null) {
        for (final item in addresses) {
          if (item.id == activeId) {
            active = item;
            break;
          }
        }
      }
      state = state.copyWith(
        savedAddresses: addresses,
        activeAddress: active,
        clearActiveAddress: active == null,
        addressStatuses: statuses,
      );
    } catch (error) {
      AppLogger.w('Cannot load saved addresses: ${error.runtimeType}',
          tag: 'Main');
    }
  }

  Future<void> selectAddress(SavedAddress address) async {
    await _addressStorage.setActiveAddressId(address.id);
    if (!ref.mounted) return;
    state = state.copyWith(
      activeAddress: address,
      clearHouseStatusError: true,
    );
    final nextGroup = address.primaryGroup;
    if (address.region != state.currentRegion ||
        nextGroup != state.currentGroup) {
      await changeGroup(nextGroup, region: address.region);
    }
    if (!ref.mounted) return;
    unawaited(refreshActiveHouseStatus());
  }

  Future<void> clearActiveAddress() async {
    await _addressStorage.setActiveAddressId(null);
    if (!ref.mounted) return;
    state = state.copyWith(
      clearActiveAddress: true,
      clearHouseStatusError: true,
      isHouseStatusLoading: false,
    );
  }

  Future<void> selectAddressGroup(String group) async {
    final active = state.activeAddress;
    final bare = parseQualifiedGroup(group).group;
    if (active != null && active.groups.contains(bare)) {
      await _addressStorage.updatePreferredGroup(active.id, bare);
      if (!ref.mounted) return;
      state = state.copyWith(
        activeAddress: active.copyWith(preferredGroup: bare),
      );
    }
    await changeGroup(bare, region: active?.region ?? state.currentRegion);
  }

  Future<SavedAddress> addAndSelectAddress({
    required SavedAddress address,
    HouseOutageStatus? initialStatus,
  }) async {
    final saved = await _addressStorage.saveAddress(address);
    if (initialStatus != null) {
      await _addressStorage.saveOutageStatus(saved.id, initialStatus);
      await _addressStorage.recordNotificationBaseline(saved.id, initialStatus);
    }
    await _addressStorage.setActiveAddressId(saved.id);
    final all = await _addressStorage.getAllAddresses();
    final statuses = await _addressStorage.readAllOutageStatuses();
    if (!ref.mounted) return saved;
    state = state.copyWith(
      savedAddresses: all,
      activeAddress: saved,
      addressStatuses: statuses,
      clearHouseStatusError: true,
    );
    final nextGroup = saved.primaryGroup;
    if (saved.region != state.currentRegion ||
        nextGroup != state.currentGroup) {
      await changeGroup(nextGroup, region: saved.region);
    }
    if (ref.mounted &&
        nextGroup.isNotEmpty &&
        state.currentFullSchedule == null) {
      _ensureScheduleLoadedForActiveRegion(source: 'address_added');
    }
    if (initialStatus == null && ref.mounted) {
      unawaited(refreshActiveHouseStatus(forceRefresh: true));
    }
    return saved;
  }

  /// Resolves the pre-selected city and quick-access chips for [AddAddressDialog].
  Future<AddressCityDefaults> resolveAddAddressCityDefaults() async {
    final lastSelectedCity = await _addressStorage.getLastSelectedCity();
    return AddressStorageService.resolveCityDefaults(
      savedAddresses: state.savedAddresses,
      activeAddress: state.activeAddress,
      lastSelectedCity: lastSelectedCity,
    );
  }

  Future<void> deleteSavedAddress(String id) async {
    final wasActive = state.activeAddress?.id == id;
    await _addressStorage.deleteAddress(id);
    if (Platform.isAndroid) {
      await AndroidOutageNotifications.addressScope(id);
      await AndroidOutageNotifications.dismiss(
          AddressOutageNotificationService.notificationIdForAddress(id),
          AndroidOutageNotifications.houseTag(id));
    }
    final all = await _addressStorage.getAllAddresses();
    final statuses = await _addressStorage.readAllOutageStatuses();
    final nextActiveId = await _addressStorage.getActiveAddressId();
    if (!ref.mounted) return;
    SavedAddress? nextActive;
    if (nextActiveId != null) {
      for (final item in all) {
        if (item.id == nextActiveId) {
          nextActive = item;
          break;
        }
      }
    }
    state = state.copyWith(
      savedAddresses: all,
      activeAddress: nextActive,
      clearActiveAddress: nextActive == null,
      addressStatuses: statuses,
      clearHouseStatusError: true,
    );
    if (wasActive) {
      if (nextActive != null &&
          (nextActive.region != state.currentRegion ||
              nextActive.primaryGroup != state.currentGroup)) {
        await changeGroup(nextActive.primaryGroup, region: nextActive.region);
      } else if (nextActive == null && state.currentRegion == DtekRegion.kem) {
        final hasAnyKem = all.any((a) => a.region == DtekRegion.kem);
        if (!hasAnyKem) {
          await changeGroup('GPV2.1', region: DtekRegion.krem);
        }
      }
    }
  }

  Future<void> toggleFavoriteAddress(String id) async {
    await _addressStorage.setFavorite(id);
  }

  Future<void> toggleAddressNotifications(String id, bool enabled) async {
    await _addressStorage.setNotifyOutages(id, enabled);
    if (Platform.isAndroid && !enabled) {
      await AndroidOutageNotifications.addressScope(id);
      await AndroidOutageNotifications.dismiss(
          AddressOutageNotificationService.notificationIdForAddress(id),
          AndroidOutageNotifications.houseTag(id));
    }
  }

  Future<void> renameSavedAddress(String id, String label) async {
    await _addressStorage.updateLabel(id, label);
  }

  Future<void> updateSavedAddressRaion(
    String id,
    KyivOblastRaion? raion,
  ) async {
    await _addressStorage.updateRaionOverride(id, raion);
  }

  Future<void> setHideHouseStatusCard(bool hide) async {
    state = state.copyWith(hideHouseStatusCard: hide);
    try {
      final prefs = await PreferencesHelper.getSafeInstance();
      await prefs.setBool(PreferencesHelper.hideHouseStatusCardKey, hide);
    } catch (e) {
      AppLogger.e('Error saving hideHouseStatusCard preference',
          tag: 'Main', error: e);
    }
  }

  Future<void> setAlwaysShowHouseStatusCard(bool alwaysShow) async {
    state = state.copyWith(alwaysShowHouseStatusCard: alwaysShow);
    try {
      final prefs = await PreferencesHelper.getSafeInstance();
      await prefs.setBool(
          PreferencesHelper.alwaysShowHouseStatusCardKey, alwaysShow);
    } catch (e) {
      AppLogger.e('Error saving alwaysShowHouseStatusCard preference',
          tag: 'Main', error: e);
    }
  }

  Future<void> setHideEmergencyAlertBanner(bool hide) async {
    state = state.copyWith(hideEmergencyAlertBanner: hide);
    try {
      final prefs = await PreferencesHelper.getSafeInstance();
      await prefs.setBool(PreferencesHelper.hideEmergencyAlertBannerKey, hide);
    } catch (e) {
      AppLogger.e('Error saving hideEmergencyAlertBanner preference',
          tag: 'Main', error: e);
    }
  }

  Future<void> refreshActiveHouseStatus({bool forceRefresh = false}) async {
    final active = state.activeAddress;
    if (active == null) return;
    final requestId = ++_houseStatusRequestId;
    state = state.copyWith(
      isHouseStatusLoading: true,
      clearHouseStatusError: true,
    );
    try {
      final status = await _addressServiceFor(active.region).fetchStatusForAddress(
        active,
        forceRefresh: forceRefresh,
      );
      if (!ref.mounted || requestId != _houseStatusRequestId) return;
      if (status == null) {
        state = state.copyWith(
          isHouseStatusLoading: false,
          houseStatusError: 'Будинок не знайдено у відповіді ДТЕК',
        );
        return;
      }
      await _addressNotificationService.observeAndNotify(active, status);
      final updatedAddress = await _addressStorage.getAddressById(active.id);
      final statuses = await _addressStorage.readAllOutageStatuses();
      if (!ref.mounted || requestId != _houseStatusRequestId) return;
      state = state.copyWith(
        activeAddress: updatedAddress ?? active,
        addressStatuses: statuses,
        isHouseStatusLoading: false,
        clearHouseStatusError: true,
      );
      if (updatedAddress != null &&
          updatedAddress.primaryGroup.isNotEmpty &&
          (updatedAddress.region != state.currentRegion ||
              (updatedAddress.primaryGroup != state.currentGroup &&
                  !updatedAddress.groups.contains(state.currentGroup)))) {
        await changeGroup(updatedAddress.primaryGroup,
            region: updatedAddress.region);
      }
    } catch (error) {
      AppLogger.w('Cannot refresh active house status: ${error.runtimeType}',
          tag: 'Main');
      if (!ref.mounted || requestId != _houseStatusRequestId) return;
      state = state.copyWith(
        isHouseStatusLoading: false,
        houseStatusError: 'Не вдалося оновити статус будинку',
      );
    }
  }

  Future<void> refreshAllSavedAddresses() async {
    final addresses = state.savedAddresses;
    if (addresses.isEmpty) return;
    state = state.copyWith(isHouseStatusLoading: true, clearHouseStatusError: true);
    try {
      await _addressNotificationService.refreshAddresses(
        addresses,
        forceRefresh: true,
      );
      final all = await _addressStorage.getAllAddresses();
      final statuses = await _addressStorage.readAllOutageStatuses();
      if (!ref.mounted) return;
      final activeId = state.activeAddress?.id;
      SavedAddress? refreshedActive;
      if (activeId != null) {
        for (final item in all) {
          if (item.id == activeId) {
            refreshedActive = item;
            break;
          }
        }
      }
      state = state.copyWith(
        savedAddresses: all,
        activeAddress: refreshedActive,
        clearActiveAddress: activeId != null && refreshedActive == null,
        addressStatuses: statuses,
        isHouseStatusLoading: false,
      );
    } catch (error) {
      AppLogger.w('Cannot refresh all saved addresses: ${error.runtimeType}',
          tag: 'Main');
      if (!ref.mounted) return;
      state = state.copyWith(isHouseStatusLoading: false);
    }
  }

  Future<void> loadPreferencesAndData({bool refreshSchedules = true}) async {
    await refreshEmergencyStatus();
    if (!ref.mounted) return;
    await loadSavedAddresses();
    if (!ref.mounted) return;
    SharedPreferences? prefs;
    try {
      prefs = await PreferencesHelper.getSafeInstance();
    } catch (e) {
      AppLogger.e("Error loading SharedPreferences", tag: 'Main', error: e);
    }

    final previousRegion = state.currentRegion;
    final previousGroup = state.currentGroup;
    bool groupChanged = false;

    if (prefs != null) {
      final activeAddr = state.activeAddress;
      final savedPref = prefs.getString('selected_group');
      final DtekRegion savedRegion;
      final String savedGroup;
      if (activeAddr != null) {
        savedRegion = activeAddr.region;
        savedGroup = activeAddr.primaryGroup;
      } else if (savedPref != null && savedPref.isNotEmpty) {
        final parsed = parseQualifiedGroup(savedPref);
        savedRegion = parsed.region;
        savedGroup = parsed.group;
      } else {
        savedRegion = DtekRegion.krem;
        savedGroup = 'GPV2.1';
      }
      final savedNotifGroups =
          PreferencesHelper.getActiveNotificationGroups(prefs);
      final hideHouseCard =
          prefs.getBool(PreferencesHelper.hideHouseStatusCardKey) ?? false;
      final alwaysShowHouseCard =
          prefs.getBool(PreferencesHelper.alwaysShowHouseStatusCardKey) ??
              false;
      final hideEmergencyBanner =
          prefs.getBool(PreferencesHelper.hideEmergencyAlertBannerKey) ?? false;
      groupChanged =
          savedRegion != previousRegion || savedGroup != previousGroup;

      state = state.copyWith(
        currentRegion: savedRegion,
        currentGroup: savedGroup,
        isDtekVerificationRequired:
            _verificationByRegion[savedRegion] ?? false,
        notificationGroups: savedNotifGroups,
        hideHouseStatusCard: hideHouseCard,
        alwaysShowHouseStatusCard: alwaysShowHouseCard,
        hideEmergencyAlertBanner: hideEmergencyBanner,
      );
      if (savedRegion != previousRegion) {
        _syncEmergencyStateForActiveRegion();
        unawaited(refreshEmergencyStatus(region: savedRegion));
      }
    }

    if (state.activeAddress != null) {
      unawaited(refreshActiveHouseStatus());
    }

    await updateNotificationsOnly();
    if (!ref.mounted) return;
    if (!refreshSchedules) return;

    if (state.isHistoryMode) {
      if (groupChanged) {
        final targetDate = state.displayDate;
        await loadHistoryData(targetDate);
        if (!ref.mounted) return;
      }
      await loadData(silent: true);
      if (!ref.mounted) return;
    } else {
      if (groupChanged) {
        await refreshVersionsForCurrentMode();
        if (!ref.mounted) return;
        await updateStatusDate();
        if (!ref.mounted) return;
      }
      await loadData(silent: false, force: groupChanged);
      if (!ref.mounted) return;
    }
  }

  // --- LOAD DATA (SYNC) ---
  static ScheduleChangeEvent? scheduleEventForDisplayedState(
      HomeState displayed, DateTime viewedAt) {
    if (displayed.isCachedData ||
        displayed.isLoading ||
        displayed.isHistoryMode ||
        displayed.dataSourceMode != DataSourceMode.predicted) {
      return null;
    }
    final value = displayed.currentFullSchedule;
    if (value == null) return null;
    final dayType =
        displayed.viewMode == ScheduleViewMode.tomorrow ? 'tomorrow' : 'today';
    final actual = dayType == 'tomorrow' ? value.tomorrow : value.today;
    if (actual.isEmpty ||
        actual.scheduleHash != displayed.currentDisplaySchedule?.scheduleHash) {
      return null;
    }
    try {
      return ScheduleChangeEvent.fromSchedule(
          displayed.qualifiedCurrentGroup, value, dayType, viewedAt);
    } on FormatException {
      // Manual schedules have no verifiable DTEK publication to acknowledge.
      return null;
    }
  }

  Future<void> acknowledgeDisplayedSchedule(ScheduleChangeEvent event) async {
    if (!Platform.isAndroid) return;
    await ScheduleChangeNotificationService().acknowledge(event);
  }

  Future<void> _scheduleApplyTail = Future.value();
  late DateTime _displayedScheduleDay;
  late DateTime _lastRolloverCheckDay;
  DateTime? _tomorrowSelectedOnDay;

  /// Automatically switches a previous-day "tomorrow" selection to "today"
  /// once midnight passes in Kyiv time and rotates stale in-memory schedules.
  ///
  /// Returns `true` when a day rollover transition was performed.
  Future<bool> handleDayRolloverIfNeeded({bool reloadCache = true}) async {
    if (!ref.mounted) return false;
    final currentDay = ScheduleClock.day(_now());
    final tomorrowReferenceDay = _tomorrowSelectedOnDay ?? _displayedScheduleDay;
    final shouldResetTomorrowToToday =
        state.viewMode == ScheduleViewMode.tomorrow &&
            _calendarDayDelta(tomorrowReferenceDay, currentDay) > 0;
    final scheduleDayDelta = _calendarDayDelta(_displayedScheduleDay, currentDay);
    final dayAdvancedSinceLastCheck =
        _calendarDayDelta(_lastRolloverCheckDay, currentDay) > 0;

    if (!shouldResetTomorrowToToday && !dayAdvancedSinceLastCheck) {
      return false;
    }

    _lastRolloverCheckDay = currentDay;
    if (shouldResetTomorrowToToday) {
      _tomorrowSelectedOnDay = null;
    }

    final shouldRotateInMemory =
        scheduleDayDelta > 0 && state.allSchedules.isNotEmpty;
    final rotatedSchedules = shouldRotateInMemory
        ? _rotateSchedulesForDayDelta(state.allSchedules, scheduleDayDelta)
        : null;

    if (shouldResetTomorrowToToday) {
      state = state.copyWith(
        viewMode: ScheduleViewMode.today,
        clearHistoryDate: true,
        clearHistorySchedule: true,
        historyVersions: const [],
        selectedVersionIndex: -1,
        wasUpdated: false,
        allSchedules: rotatedSchedules,
        isCachedData: shouldRotateInMemory ? true : state.isCachedData,
      );
      recalculateDisplayData();
    } else if (shouldRotateInMemory) {
      state = state.copyWith(
        allSchedules: rotatedSchedules,
        isCachedData: true,
        wasUpdated: false,
        clearHistorySchedule: !state.isHistoryMode,
        historyVersions: state.isHistoryMode ? state.historyVersions : const [],
        selectedVersionIndex:
            state.isHistoryMode ? state.selectedVersionIndex : -1,
      );
      recalculateDisplayData();
    }

    if (!reloadCache) {
      return true;
    }

    await refreshReceivedSchedules();
    if (!ref.mounted) return true;

    if (!state.isHistoryMode) {
      final snapshotAppliedForCurrentDay =
          DateUtils.isSameDay(_displayedScheduleDay, currentDay);
      if (!snapshotAppliedForCurrentDay) {
        await refreshVersionsForCurrentMode();
        if (!ref.mounted) return true;
        await updateStatusDate();
        if (!ref.mounted) return true;
      }
      if (state.dataSourceMode == DataSourceMode.real) {
        await loadRealOutageData(
            DateTime(currentDay.year, currentDay.month, currentDay.day));
        if (!ref.mounted) return true;
        recalculateDisplayData();
      }
    }

    return true;
  }

  Future<void> _applySyncedSchedules(Map<String, FullSchedule> allData,
      {bool fromCache = false}) {
    final result = _scheduleApplyTail.then((_) async {
      if (!ref.mounted) return;
      await _applySnapshot(allData, fromCache: fromCache);
    });
    _scheduleApplyTail =
        result.then<void>((_) {}, onError: (Object error, StackTrace stack) {});
    return result;
  }

  bool _matchesDisplayedSchedules(Map<String, FullSchedule> schedules) {
    if (schedules.length != state.allSchedules.length) return false;
    for (final entry in schedules.entries) {
      final displayed = state.allSchedules[entry.key];
      if (displayed == null ||
          displayed.lastUpdatedSource != entry.value.lastUpdatedSource ||
          displayed.today.scheduleHash != entry.value.today.scheduleHash ||
          displayed.tomorrow.scheduleHash !=
              entry.value.tomorrow.scheduleHash) {
        return false;
      }
    }
    return true;
  }

  bool _hasNewerPublication(Map<String, FullSchedule> schedules) {
    int? newest(Map<String, FullSchedule> data) {
      int? version;
      for (final schedule in data.values) {
        try {
          final candidate =
              ScheduleClock.parseVersion(schedule.lastUpdatedSource);
          if (version == null || candidate > version) version = candidate;
        } on FormatException {
          // An unknown source time cannot prove that a publication is newer.
        }
      }
      return version;
    }

    final previous = newest(state.allSchedules);
    final received = newest(schedules);
    return previous != null && received != null && received > previous;
  }

  Future<void> _applySnapshot(Map<String, FullSchedule> allData,
      {bool fromCache = false}) async {
    if (!ref.mounted) return;
    if (Platform.isAndroid) {
      final current = await _scheduleSyncService.loadCachedData();
      if (!ref.mounted) return;
      if (current.isNotEmpty) allData = current;
    }
    final day = ScheduleClock.day(_now());
    final sameDay = DateUtils.isSameDay(_displayedScheduleDay, day);
    final tomorrowReferenceDay =
        _tomorrowSelectedOnDay ?? _displayedScheduleDay;
    final shouldResetTomorrowToToday =
        state.viewMode == ScheduleViewMode.tomorrow &&
            _calendarDayDelta(tomorrowReferenceDay, day) > 0;
    // SQLite reloads may only rotate today/tomorrow after midnight. They do
    // not establish a new source publication or a successful network check.
    if (fromCache &&
        sameDay &&
        !shouldResetTomorrowToToday &&
        _matchesDisplayedSchedules(allData)) {
      return;
    }
    if (!fromCache &&
        sameDay &&
        !shouldResetTomorrowToToday &&
        identical(state.allSchedules, allData) &&
        !state.isCachedData &&
        state.statusColor == Colors.green) {
      return;
    }
    final isCachedData =
        fromCache && (!sameDay || !_hasNewerPublication(allData));
    _displayedScheduleDay = day;
    _lastRolloverCheckDay = day;
    if (shouldResetTomorrowToToday) {
      _tomorrowSelectedOnDay = null;
    }
    final currentIsHistory = state.isHistoryMode;
    final incomingRegions =
        allData.keys.map((k) => parseQualifiedGroup(k).region).toSet();
    final mergedSchedules = (!fromCache &&
            incomingRegions.length == 1 &&
            state.allSchedules.keys.any(
                (k) => parseQualifiedGroup(k).region != incomingRegions.single))
        ? <String, FullSchedule>{
            for (final entry in state.allSchedules.entries)
              if (parseQualifiedGroup(entry.key).region !=
                  incomingRegions.single)
                entry.key: entry.value,
            ...allData,
          }
        : allData;
    state = state.copyWith(
      viewMode: shouldResetTomorrowToToday
          ? ScheduleViewMode.today
          : state.viewMode,
      clearHistoryDate: shouldResetTomorrowToToday,
      clearHistorySchedule: shouldResetTomorrowToToday,
      historyVersions:
          shouldResetTomorrowToToday ? const [] : state.historyVersions,
      selectedVersionIndex:
          shouldResetTomorrowToToday ? -1 : state.selectedVersionIndex,
      allSchedules: mergedSchedules,
      isCachedData: isCachedData,
      wasUpdated: !isCachedData,
      isLoading: currentIsHistory ? state.isLoading : false,
      statusColor: currentIsHistory
          ? state.statusColor
          : isCachedData
              ? Colors.orange
              : Colors.green,
    );
    recalculateDisplayData();

    if (!currentIsHistory) {
      await refreshVersionsForCurrentMode();
      if (!ref.mounted) return;
      await updateStatusDate();
      if (!ref.mounted) return;
      if ((!sameDay || shouldResetTomorrowToToday) &&
          state.dataSourceMode == DataSourceMode.real) {
        await loadRealOutageData(DateTime(day.year, day.month, day.day));
        if (!ref.mounted) return;
        recalculateDisplayData();
      }
    }

    unawaited(refreshEmergencyStatus());

    if (isCachedData) return;
    await _scheduleNotificationCoordinator.handleScheduleUpdate(
      allSchedules: allData,
      currentGroup: state.qualifiedCurrentGroup,
    );
    if (!ref.mounted) return;
    _achievementService.checkAll(
      schedules: state.allSchedules,
      currentGroup: state.qualifiedCurrentGroup,
    );
  }

  Future<void> refreshAfterResume() async {
    final rolledOver = await handleDayRolloverIfNeeded(reloadCache: false);
    if (!ref.mounted) return;
    await refreshReceivedSchedules();
    if (!ref.mounted) return;
    try {
      final recent = await _scheduleSyncService.parser.recentAndroidSnapshot();
      if (!ref.mounted) return;
      if (recent != null && recent.value.schedules.isNotEmpty) {
        _scheduleSyncService.lastFetchTime =
            DateTime.fromMillisecondsSinceEpoch(recent.completedAt);
        await _applySyncedSchedules(recent.value.schedules);
        await refreshEmergencyStatus();
      } else {
        await loadData(silent: true, diagnosticSource: 'home_resume');
      }
    } catch (error, stack) {
      AppLogger.e('Cannot refresh Android UI after resume',
          tag: 'Main', error: error, stackTrace: stack);
      if (ref.mounted) {
        await loadData(silent: true, diagnosticSource: 'home_resume');
      }
    }
    if (rolledOver && ref.mounted && !state.isHistoryMode) {
      final today = ScheduleClock.day(_now());
      if (!DateUtils.isSameDay(_displayedScheduleDay, today)) {
        await refreshVersionsForCurrentMode();
        if (!ref.mounted) return;
        await updateStatusDate();
        if (!ref.mounted) return;
      }
      if (state.dataSourceMode == DataSourceMode.real) {
        await loadRealOutageData(DateTime(today.year, today.month, today.day));
        if (ref.mounted) recalculateDisplayData();
      }
    }
  }

  Future<void> loadData(
          {bool silent = false,
          bool force = false,
          String diagnosticSource = 'home_load'}) =>
      AndroidFetchDiagnostics.instance.run(
          source: diagnosticSource,
          execution: 'main_engine',
          fields: {
            'silent': silent,
            'force': force,
            'cachedGroups': state.allSchedules.length,
            'isHistoryMode': state.isHistoryMode
          },
          action: () => _loadData(silent: silent, force: force));

  Future<void> _loadData({required bool silent, required bool force}) async {
    await _scheduleSyncService.sync(
      silent: silent,
      force: force,
      hasExistingData: state.allSchedules.isNotEmpty,
      isHistoryMode: state.isHistoryMode,
      onCooldownSkipped: () async {
        await updateStatusDate();
        if (!ref.mounted) return;
        if (state.isLoading) {
          state = state.copyWith(isLoading: false);
        }
      },
      onEnsureCache: () async {
        if (state.allSchedules.isEmpty) {
          await loadCachedData();
        }
        return ref.mounted;
      },
      onFetchStart: () {
        if (!ref.mounted) return;
        if (!state.isHistoryMode) {
          state = state.copyWith(
            isLoading: (state.allSchedules.isEmpty ||
                    state.currentFullSchedule == null)
                ? true
                : state.isLoading,
            statusMessage: state.isCachedData
                ? "Оновлення... (показано архів)"
                : "Оновлення...",
            statusColor: Colors.orange,
          );
        }
      },
      onBeforeFetch: () {
        if (!ref.mounted) return;
        if (state.allSchedules.isNotEmpty) {
          final oldStats = Map<String, int>.from(state.lastUpdateOldStats)
            ..addAll(_scheduleSyncService.computeOldStats(state.allSchedules));
          state = state.copyWith(lastUpdateOldStats: oldStats);
        }
      },
      onFetchSuccess: _applySyncedSchedules,
      onFetchError: (e) {
        if (!ref.mounted) return;
        if (!state.isHistoryMode) {
          if (e is DtekVerificationRequiredException) {
            state = state.copyWith(
              isLoading: false,
              isDtekVerificationRequired: true,
              statusMessage: state.isCachedData
                  ? "Потрібна перевірка ДТЕК (Архів)"
                  : "Потрібна перевірка безпеки ДТЕК",
              statusColor: Colors.orange,
            );
          } else {
            state = state.copyWith(
              isLoading: false,
              statusMessage: state.isCachedData
                  ? "Немає зв'язку (Архів)"
                  : "Помилка оновлення",
              statusColor: Colors.red,
            );
          }
        }
      },
    );
  }

  // --- LOAD CACHED DATA ---
  Future<void> refreshReceivedSchedules() async {
    try {
      final schedules = await _scheduleSyncService.loadCachedData();
      if (ref.mounted && schedules.isNotEmpty) {
        await _applySyncedSchedules(schedules, fromCache: true);
      }
    } catch (error) {
      AppLogger.e('Cannot reload received schedules on resume',
          tag: 'HomeNotifier', error: error);
    }
  }

  Future<void> loadCachedData() async {
    await refreshEmergencyStatus();
    if (!ref.mounted) return;
    final cached = await _scheduleSyncService.loadCachedData();
    if (!ref.mounted) return;
    if (cached.isNotEmpty) {
      final current = cached[state.qualifiedCurrentGroup];
      final msg = current != null
          ? "З пам'яті: ${current.lastUpdatedSource}"
          : "З пам'яті (дані завантажено)";

      _displayedScheduleDay = ScheduleClock.day(_now());
      state = state.copyWith(
        allSchedules: cached,
        isLoading: false,
        isCachedData: true,
        statusColor: Colors.orange,
        statusMessage: msg,
        wasUpdated: false,
      );
      recalculateDisplayData();
      await refreshVersionsForCurrentMode();
    }
  }

  // --- REFRESH VERSIONS ---
  Future<void> refreshVersionsForCurrentMode() async {
    final requestId = ++_historyLoadRequestId;
    final targetDate = _currentDisplayDate;
    final groupAtCall = state.qualifiedCurrentGroup;
    final modeAtCall = state.viewMode;
    if (groupAtCall.isEmpty) {
      state = state.copyWith(
        historyVersions: const [],
        selectedVersionIndex: -1,
        clearHistorySchedule: true,
      );
      recalculateDisplayData();
      return;
    }
    final versions =
        await _historyService.getVersionsForDate(targetDate, groupAtCall);
    if (!ref.mounted) return;
    if (requestId != _historyLoadRequestId || state.viewMode != modeAtCall) {
      return;
    }
    if (state.qualifiedCurrentGroup != groupAtCall) return;
    if (!DateUtils.isSameDay(targetDate, _currentDisplayDate)) return;

    if (versions.isNotEmpty) {
      final selected = _selectionForVersions(versions, groupAtCall, targetDate);
      state = state.copyWith(
        historyVersions: versions,
        selectedVersionIndex: selected,
        historySchedule: versions[selected].toSchedule(),
      );
    } else {
      state = state.copyWith(
        historyVersions: const [],
        selectedVersionIndex: -1,
        clearHistorySchedule: true,
      );
    }
    _versionsGroup = groupAtCall;
    _versionsDate = targetDate;
    recalculateDisplayData();
  }

  int _selectionForVersions(
      List<ScheduleVersion> versions, String group, DateTime date) {
    var index = versions.length - 1;
    final previousIndex = state.selectedVersionIndex;
    // Following the latest publication stays live. An older selection stays put.
    if (_versionsGroup == group &&
        DateUtils.isSameDay(_versionsDate, date) &&
        previousIndex >= 0 &&
        previousIndex < state.historyVersions.length - 1) {
      final previous = state.historyVersions[previousIndex];
      final found = versions.indexWhere(previous.isSamePublication);
      if (found >= 0) index = found;
    }
    return ScheduleVersionFilter.project(versions,
            hideUnchanged: state.hideUnchangedScheduleVersions)
        .representativeFor(index);
  }

  // --- UPDATE STATUS DATE ---
  Future<void> updateStatusDate() async {
    final now = ScheduleClock.from(_now());
    DateTime targetDate;
    if (state.viewMode == ScheduleViewMode.today) {
      targetDate = DateTime(now.year, now.month, now.day);
    } else if (state.viewMode == ScheduleViewMode.tomorrow) {
      targetDate = DateTime(now.year, now.month, now.day + 1);
    } else {
      return;
    }

    final dateStr = AppFormatters.formatDateKey(targetDate);
    final groupAtCall = state.qualifiedCurrentGroup;
    final modeAtCall = state.viewMode;
    if (groupAtCall.isEmpty) {
      state = state.copyWith(
        statusMessage: 'Чергу для цієї адреси не вказано',
        statusColor: Colors.grey,
      );
      return;
    }
    final updateTime = await _historyService.getLatestUpdatedAt(
      groupKey: groupAtCall,
      targetDate: dateStr,
    );
    if (!ref.mounted) return;

    if (state.qualifiedCurrentGroup != groupAtCall ||
        state.viewMode != modeAtCall ||
        !DateUtils.isSameDay(targetDate, _currentDisplayDate)) {
      return;
    }

    String msg = "Оновлено ДТЕК: Невідомо";
    Color color = Colors.grey;

    final version = (state.selectedVersionIndex >= 0 &&
            state.selectedVersionIndex < state.historyVersions.length)
        ? state.historyVersions[state.selectedVersionIndex]
        : state.historyVersions.lastOrNull;
    if (version != null &&
        (version.isUnavailable ||
            version.isCorrupt ||
            (state.currentDisplaySchedule != null &&
                !state.currentDisplaySchedule!.isEmpty))) {
      final status = _versionStatus(version);
      state = state.copyWith(
          statusMessage: status.message, statusColor: status.color);
      return;
    }

    if (state.currentDisplaySchedule == null ||
        state.currentDisplaySchedule!.isEmpty) {
      msg = state.viewMode == ScheduleViewMode.tomorrow
          ? 'Графік на завтра відсутній'
          : 'Графік відсутній';
    } else if (updateTime != null) {
      msg = "Оновлено ДТЕК: $updateTime";
      color = Colors.green;
    } else if (state.currentFullSchedule != null) {
      msg = "Оновлено ДТЕК: ${state.currentFullSchedule!.lastUpdatedSource}";
      color = state.isCachedData ? Colors.orange : Colors.green;
    }

    if (state.isCachedData) {
      if (msg.contains("Оновлено ДТЕК")) {
        msg = msg.replaceAll("Оновлено ДТЕК", "З пам'яті");
      } else {
        msg = "$msg (З пам'яті)";
      }
      color = Colors.orange;
    }

    state = state.copyWith(
      statusMessage: msg,
      statusColor: color,
    );
  }

  // --- LOAD HISTORY DATA ---
  Future<void> loadHistoryData(DateTime date) async {
    final requestId = ++_historyLoadRequestId;
    final groupAtCall = state.qualifiedCurrentGroup;
    final dateAtCall = date;
    if (groupAtCall.isEmpty) {
      state = state.copyWith(
        isLoading: false,
        clearHistorySchedule: true,
        historyVersions: const [],
        selectedVersionIndex: -1,
        statusMessage: 'Чергу для цієї адреси не вказано',
      );
      recalculateDisplayData();
      return;
    }

    final sameContext = _versionsGroup == groupAtCall &&
        DateUtils.isSameDay(_versionsDate, date);

    state = state.copyWith(
      isLoading: true,
      statusMessage: "Завантаження архіву...",
      historyVersions: sameContext ? state.historyVersions : const [],
      selectedVersionIndex: sameContext ? state.selectedVersionIndex : -1,
      clearHistorySchedule: !sameContext,
    );

    try {
      final versions =
          await _historyService.getVersionsForDate(date, groupAtCall);
      if (!ref.mounted) return;
      if (requestId != _historyLoadRequestId) return;
      if (state.qualifiedCurrentGroup != groupAtCall) return;
      if (!DateUtils.isSameDay(dateAtCall, state.displayDate)) return;

      final dateStr = "${date.day}.${date.month}.${date.year}";
      if (versions.isEmpty) {
        state = state.copyWith(
          historyVersions: const [],
          isLoading: false,
          clearHistorySchedule: true,
          selectedVersionIndex: -1,
          statusMessage: "Немає даних за $dateStr",
        );
      } else {
        final versionCount = versions.length;
        final selected = _selectionForVersions(versions, groupAtCall, date);
        state = state.copyWith(
          historyVersions: versions,
          isLoading: false,
          selectedVersionIndex: selected,
          historySchedule: versions[selected].toSchedule(),
          statusMessage:
              "Архів за $dateStr ($versionCount ${AppFormatters.pluralVersions(versionCount)})",
        );
      }
      _versionsGroup = groupAtCall;
      _versionsDate = date;
      recalculateDisplayData();
    } catch (e) {
      if (!ref.mounted) return;
      if (requestId == _historyLoadRequestId &&
          state.qualifiedCurrentGroup == groupAtCall &&
          DateUtils.isSameDay(dateAtCall, state.displayDate)) {
        state = state.copyWith(
          isLoading: false,
          clearHistorySchedule: true,
          historyVersions: const [],
          selectedVersionIndex: -1,
          statusMessage: "Помилка завантаження архіву",
        );
        recalculateDisplayData();
      }
    }
  }

  // --- LOAD REAL OUTAGE DATA ---
  Future<void> loadRealOutageData(DateTime date) async {
    if (!state.powerMonitorEnabled) return;
    final requestId = ++_realOutageLoadRequestId;
    final dateAtCall = date;
    try {
      final allEvents = await _powerMonitor.getLocalEvents();
      if (!ref.mounted) return;
      if (requestId != _realOutageLoadRequestId) return;
      if (!DateUtils.isSameDay(dateAtCall, _currentDisplayDate)) return;

      final intervals = await _powerMonitor.getOutageIntervalsForDate(
        date,
        preloadedEvents: allEvents,
      );
      final hasCoverage = await _powerMonitor.hasCoverageForDate(
        date,
        preloadedEvents: allEvents,
      );
      if (!ref.mounted) return;
      if (requestId != _realOutageLoadRequestId) return;
      if (!DateUtils.isSameDay(dateAtCall, _currentDisplayDate)) return;
      state = state.copyWith(
        realOutageIntervals: intervals,
        hasRealCoverage: hasCoverage,
      );
    } catch (e) {
      AppLogger.e('Error loading real outage data', tag: 'Main', error: e);
      if (!ref.mounted) return;
      if (requestId == _realOutageLoadRequestId &&
          DateUtils.isSameDay(dateAtCall, _currentDisplayDate)) {
        state = state.copyWith(
          realOutageIntervals: const [],
          hasRealCoverage: false,
        );
      }
    }
  }

  void _onPowerEventsSynced() {
    if (!ref.mounted || !state.powerMonitorEnabled) return;
    loadRealOutageData(state.displayDate).then((_) {
      if (!ref.mounted) return;
      state = state.copyWith(powerStatus: _powerMonitor.currentStatus);
      recalculateDisplayData();
      DarknessThemeService().refresh();
    });
  }

  // --- INIT POWER MONITOR ---
  Future<void> initPowerMonitor() async {
    SharedPreferences? prefs;
    try {
      prefs = await PreferencesHelper.getSafeInstance();
    } catch (e) {
      AppLogger.w("Error loading SharedPreferences in initPowerMonitor: $e",
          tag: 'Main');
    }

    final enabled = prefs?.getBool('power_monitor_enabled') ?? false;

    _powerMonitor.onStatusChanged = (status) {
      if (!ref.mounted) return;
      loadRealOutageData(state.displayDate).then((_) {
        if (!ref.mounted) return;
        state = state.copyWith(powerStatus: status);
        recalculateDisplayData();
        DarknessThemeService().refresh();
      });
    };

    _powerMonitor.removeEventsSyncedListener(_onPowerEventsSynced);
    _powerMonitor.addEventsSyncedListener(_onPowerEventsSynced);

    if (enabled) {
      await _powerMonitor.init();
      if (!ref.mounted) return;
      state = state.copyWith(
        powerMonitorEnabled: true,
        powerStatus: _powerMonitor.currentStatus,
      );
      await loadRealOutageData(state.displayDate);
      if (!ref.mounted) return;
      recalculateDisplayData();
    } else {
      state = state.copyWith(
        powerMonitorEnabled: false,
        dataSourceMode: DataSourceMode.predicted,
        powerStatus: 'unknown',
      );
      recalculateDisplayData();
    }
  }

  // --- REFRESH ---
  Future<void>? _widgetRefreshFuture;
  Future<void>? _manualRefreshFuture;
  int _activeManualRefreshes = 0;

  Future<void>? get refreshOperation =>
      _widgetRefreshFuture ?? _manualRefreshFuture;

  Future<void> _trackManualRefresh(Future<void> Function() action) async {
    ++_activeManualRefreshes;
    state = state.copyWith(isRefreshing: true);
    try {
      await action();
    } finally {
      --_activeManualRefreshes;
      if (ref.mounted) {
        state = state.copyWith(isRefreshing: _activeManualRefreshes > 0);
      }
    }
  }

  Future<void> refreshFromWidget() =>
      _widgetRefreshFuture ??= _trackManualRefresh(_refreshFromWidget)
          .whenComplete(() => _widgetRefreshFuture = null);

  Future<void> _refreshFromWidget() async {
    // Invalidate archive reads before any await so they cannot restore history.
    ++_historyLoadRequestId;
    ++_realOutageLoadRequestId;
    _tomorrowSelectedOnDay = null;
    state = state.copyWith(
      viewMode: ScheduleViewMode.today,
      clearHistoryDate: true,
      clearHistorySchedule: true,
      historyVersions: const [],
      selectedVersionIndex: -1,
      isLoading: false,
      statusMessage: 'Оновлення...',
      statusColor: Colors.orange,
    );
    recalculateDisplayData();
    try {
      await _achievementService.trackWidgetOpen();
    } catch (error, stack) {
      AppLogger.w('Cannot record widget achievement; continuing refresh',
          tag: 'Home',
          error: error,
          stackTrace: stack,
          persistToHistory: false);
    }
    if (!ref.mounted) return;
    // Wait for ownership to end; failure of an earlier request must not cancel
    // this independent user request.
    try {
      await _manualRefreshFuture;
    } catch (error, stack) {
      AppLogger.w('Previous manual refresh failed; continuing widget refresh',
          tag: 'Home',
          error: error,
          stackTrace: stack,
          persistToHistory: false);
    }
    if (!ref.mounted) return;
    await _scheduleSyncService.waitForIdle();
    if (!ref.mounted) return;
    await refresh();
  }

  Future<void> refresh({bool silent = false}) => _manualRefreshFuture ??=
      _trackManualRefresh(() => _refresh(silent: silent))
          .whenComplete(() => _manualRefreshFuture = null);

  Future<void> _refresh({required bool silent}) async {
    await _scheduleSyncService.waitForIdle();
    if (!ref.mounted) return;
    _achievementService.trackRefresh();
    if (state.isHistoryMode) {
      final targetDate = state.displayDate;
      await loadHistoryData(targetDate);
      if (!ref.mounted) return;
    } else {
      await loadData(
          silent: silent, force: true, diagnosticSource: 'manual_refresh');
      if (!ref.mounted) return;
      if (state.activeAddress != null) {
        unawaited(refreshActiveHouseStatus(forceRefresh: true));
      }
    }
    if (state.powerMonitorEnabled) {
      _powerMonitor.forceRefresh();
      if (state.dataSourceMode == DataSourceMode.real) {
        await loadRealOutageData(state.displayDate);
        if (!ref.mounted) return;
        recalculateDisplayData();
      }
    }
  }

  // --- UPDATE NOTIFICATIONS ONLY ---
  Future<void> updateNotificationsOnly() =>
      _scheduleNotificationCoordinator.updateNotificationsOnly(
        allSchedules: state.allSchedules,
        currentGroup: state.qualifiedCurrentGroup,
      );
}

final homeNotifierProvider =
    NotifierProvider<HomeNotifier, HomeState>(HomeNotifier.new);
