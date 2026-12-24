import '../../services/schedule_clock.dart';
import 'package:flutter/material.dart';

import '../../models/address_models.dart';
import '../../models/data_source_mode.dart';
import '../../models/dtek_region.dart';
import '../../models/emergency_status.dart';
import '../../models/hour_segment.dart';
import '../../models/interval_info.dart';
import '../../models/kyiv_oblast_raion.dart';
import '../../models/power_event.dart';
import '../../models/schedule_status.dart';
import '../../models/schedule_view_mode.dart';
import '../../services/emergency_relevance_evaluator.dart';
import '../../services/parser_service.dart';
import '../../services/schedule_version_filter.dart';

@immutable
class HomeState {
  final Map<String, FullSchedule> allSchedules;
  final DtekRegion currentRegion;
  final String currentGroup;
  final List<String> notificationGroups;
  final bool isLoading;
  final bool isRefreshing;
  final String statusMessage;
  final Color statusColor;
  final ScheduleViewMode viewMode;
  final DateTime? historyDate;
  final DailySchedule? historySchedule;
  final List<ScheduleVersion> historyVersions;
  final int selectedVersionIndex;
  final bool hideUnchangedScheduleVersions;
  final Map<String, int> lastUpdateOldStats;
  final bool wasUpdated;
  final bool isCachedData;
  final DataSourceMode dataSourceMode;
  final bool powerMonitorEnabled;
  final List<PowerOutageInterval> realOutageIntervals;
  final String powerStatus;
  final List<List<HourSegment>>? realHourSegments;
  final DailySchedule? currentDisplaySchedule;
  final List<IntervalInfo> cachedIntervals;
  final bool isRealSourceConfigured;
  final bool hasRealCoverage;
  final bool isEmergencyActive;
  final bool isEmergencyStatusStale;
  final bool isEmergencyPossible;
  final String emergencyNoticeText;
  final EmergencyScope? emergencyScope;
  final Set<KyivOblastRaion> emergencyAffectedRaions;
  final List<SavedAddress> savedAddresses;
  final SavedAddress? activeAddress;
  final Map<String, HouseOutageStatus> addressStatuses;
  final bool isHouseStatusLoading;
  final String? houseStatusError;
  final bool hideHouseStatusCard;
  final bool alwaysShowHouseStatusCard;
  final bool hideEmergencyAlertBanner;
  final bool isDtekVerificationRequired;
  final Map<DtekRegion, bool> verificationRequiredByRegion;

  const HomeState({
    this.allSchedules = const {},
    this.currentRegion = DtekRegion.krem,
    this.currentGroup = "GPV2.1",
    this.notificationGroups = const [],
    this.isLoading = true,
    this.isRefreshing = false,
    this.statusMessage = "Завантаження...",
    this.statusColor = Colors.grey,
    this.viewMode = ScheduleViewMode.today,
    this.historyDate,
    this.historySchedule,
    this.historyVersions = const [],
    this.selectedVersionIndex = -1,
    this.hideUnchangedScheduleVersions = true,
    this.lastUpdateOldStats = const {},
    this.wasUpdated = false,
    this.isCachedData = false,
    this.dataSourceMode = DataSourceMode.predicted,
    this.powerMonitorEnabled = false,
    this.realOutageIntervals = const [],
    this.powerStatus = 'unknown',
    this.realHourSegments,
    this.currentDisplaySchedule,
    this.cachedIntervals = const [],
    this.isRealSourceConfigured = false,
    this.hasRealCoverage = false,
    this.isEmergencyActive = false,
    this.isEmergencyStatusStale = false,
    this.isEmergencyPossible = false,
    this.emergencyNoticeText = '',
    this.emergencyScope,
    this.emergencyAffectedRaions = const <KyivOblastRaion>{},
    this.savedAddresses = const [],
    this.activeAddress,
    this.addressStatuses = const {},
    this.isHouseStatusLoading = false,
    this.houseStatusError,
    this.hideHouseStatusCard = false,
    this.alwaysShowHouseStatusCard = false,
    this.hideEmergencyAlertBanner = false,
    this.isDtekVerificationRequired = false,
    this.verificationRequiredByRegion = const {},
  });

  /// Cross-region qualified identifier for the active group (empty if none).
  String get qualifiedCurrentGroup =>
      currentGroup.isEmpty ? '' : qualifyGroup(currentRegion, currentGroup);

  /// Schedule entry for the currently selected `(currentRegion, currentGroup)`.
  FullSchedule? get currentFullSchedule {
    final key = qualifiedCurrentGroup;
    if (key.isEmpty) return null;
    return allSchedules[key];
  }

  /// Whether UI should render concise region badges (`Київ` / `Обл.`).
  ///
  /// Stays `false` for Oblast-only users to keep the interface uncluttered.
  bool get showRegionBadge =>
      currentRegion == DtekRegion.kem ||
      savedAddresses.any((a) => a.region == DtekRegion.kem) ||
      notificationGroups
          .any((g) => parseQualifiedGroup(g).region == DtekRegion.kem);

  /// Returns `true` when [region] currently requires interactive verification.
  bool isVerificationRequiredFor(DtekRegion region) =>
      verificationRequiredByRegion[region] ??
      (region == currentRegion && isDtekVerificationRequired);

  /// Numerically sorted bare group IDs available for [region].
  List<String> availableGroupsForRegion(DtekRegion region) {
    final set = <String>{};
    if (region == DtekRegion.krem) {
      set.addAll(ParserService.allGroups);
    }
    for (final key in allSchedules.keys) {
      final parsed = parseQualifiedGroup(key);
      if (parsed.region == region && parsed.group.isNotEmpty) {
        set.add(parsed.group);
      }
    }
    for (final address in savedAddresses) {
      if (address.region == region) {
        set.addAll(address.groups.where((g) => g.isNotEmpty));
      }
    }
    for (final raw in notificationGroups) {
      final parsed = parseQualifiedGroup(raw);
      if (parsed.region == region && parsed.group.isNotEmpty) {
        set.add(parsed.group);
      }
    }
    if (currentRegion == region && currentGroup.isNotEmpty) {
      set.add(parseQualifiedGroup(currentGroup).group);
    }
    return ParserService.sortGroupIds(set);
  }

  HouseOutageStatus? get activeHouseStatus =>
      activeAddress == null ? null : addressStatuses[activeAddress!.id];

  /// Whether the house status card above the grid should be rendered.
  ///
  /// By default (`alwaysShowHouseStatusCard == false`), once an address is
  /// configured the card is shown only for alert-worthy outages (emergency
  /// unscheduled, emergency repair, or planned repair) so unreliable DTEK
  /// "power is on" statuses do not mislead users.
  bool get shouldShowHouseStatusCard {
    if (isHistoryMode || hideHouseStatusCard) return false;
    if (activeAddress == null) return true;
    if (alwaysShowHouseStatusCard) return true;
    return activeHouseStatus?.kind.isAlertWorthy == true;
  }

  /// Resolved district-aware presentation for the emergency alert banner.
  EmergencyBannerPresentation get emergencyBannerPresentation {
    if (!isEmergencyActive || hideEmergencyAlertBanner) {
      return EmergencyBannerPresentation.hidden;
    }
    return EmergencyRelevanceEvaluator.evaluateForBanner(
      status: EmergencyStatus(
        region: currentRegion,
        active: isEmergencyActive,
        isPossible: isEmergencyPossible,
        noticeText: emergencyNoticeText,
        scope: emergencyScope,
        affectedRaions: emergencyAffectedRaions,
      ),
      isStale: isEmergencyStatusStale,
      activeAddress: activeAddress,
      hideBanner: hideEmergencyAlertBanner,
    );
  }

  /// Whether the regional emergency alert banner should be rendered.
  bool get shouldShowEmergencyAlertBanner =>
      emergencyBannerPresentation.isVisible;

  bool get isHistoryMode =>
      viewMode == ScheduleViewMode.history ||
      viewMode == ScheduleViewMode.yesterday;

  ScheduleVersionProjection get versionProjection =>
      ScheduleVersionFilter.project(historyVersions,
          hideUnchanged: hideUnchangedScheduleVersions);

  DateTime get displayDate => displayDateAt(ScheduleClock.now());

  DateTime displayDateAt(DateTime now) {
    final local = ScheduleClock.from(now);
    if (viewMode == ScheduleViewMode.today) {
      return DateTime(local.year, local.month, local.day);
    }
    if (viewMode == ScheduleViewMode.tomorrow) {
      return DateTime(local.year, local.month, local.day + 1);
    }
    if (viewMode == ScheduleViewMode.yesterday) {
      return DateTime(local.year, local.month, local.day - 1);
    }
    return historyDate ?? DateTime(local.year, local.month, local.day);
  }

  bool get isAtEarliestDate {
    final firstAllowed = DateTime(2024);
    return displayDate.isBefore(firstAllowed) ||
        DateUtils.isSameDay(displayDate, firstAllowed);
  }

  /// Whether the real data source is missing when in real mode for today.
  bool get isMissingRealDataSource {
    if (!powerMonitorEnabled || dataSourceMode != DataSourceMode.real) {
      return false;
    }
    if (viewMode != ScheduleViewMode.today) {
      return false;
    }
    if (realOutageIntervals.isNotEmpty) {
      return false;
    }
    return !isRealSourceConfigured;
  }

  /// Whether valid data is available to display the schedule in the current view mode.
  bool get hasDisplayData {
    final schedule = currentDisplaySchedule;
    final bool isRealMode =
        powerMonitorEnabled && dataSourceMode == DataSourceMode.real;

    if (!isRealMode) {
      return schedule != null && !schedule.isEmpty;
    }

    if (viewMode == ScheduleViewMode.today) {
      return realHourSegments != null;
    }

    if (viewMode == ScheduleViewMode.tomorrow) {
      return realHourSegments != null && schedule != null && !schedule.isEmpty;
    }

    // Yesterday or archived date in history: valid if active monitoring coverage or recorded outages
    return realHourSegments != null &&
        (hasRealCoverage || realOutageIntervals.isNotEmpty);
  }

  HomeState copyWith({
    Map<String, FullSchedule>? allSchedules,
    DtekRegion? currentRegion,
    String? currentGroup,
    List<String>? notificationGroups,
    bool? isLoading,
    bool? isRefreshing,
    String? statusMessage,
    Color? statusColor,
    ScheduleViewMode? viewMode,
    DateTime? historyDate,
    bool clearHistoryDate = false,
    DailySchedule? historySchedule,
    bool clearHistorySchedule = false,
    List<ScheduleVersion>? historyVersions,
    int? selectedVersionIndex,
    bool? hideUnchangedScheduleVersions,
    Map<String, int>? lastUpdateOldStats,
    bool? wasUpdated,
    bool? isCachedData,
    DataSourceMode? dataSourceMode,
    bool? powerMonitorEnabled,
    List<PowerOutageInterval>? realOutageIntervals,
    String? powerStatus,
    List<List<HourSegment>>? realHourSegments,
    bool clearRealHourSegments = false,
    DailySchedule? currentDisplaySchedule,
    bool clearCurrentDisplaySchedule = false,
    List<IntervalInfo>? cachedIntervals,
    bool? isRealSourceConfigured,
    bool? hasRealCoverage,
    bool? isEmergencyActive,
    bool? isEmergencyStatusStale,
    bool? isEmergencyPossible,
    String? emergencyNoticeText,
    EmergencyScope? emergencyScope,
    bool clearEmergencyScope = false,
    Set<KyivOblastRaion>? emergencyAffectedRaions,
    List<SavedAddress>? savedAddresses,
    SavedAddress? activeAddress,
    bool clearActiveAddress = false,
    Map<String, HouseOutageStatus>? addressStatuses,
    bool? isHouseStatusLoading,
    String? houseStatusError,
    bool clearHouseStatusError = false,
    bool? hideHouseStatusCard,
    bool? alwaysShowHouseStatusCard,
    bool? hideEmergencyAlertBanner,
    bool? isDtekVerificationRequired,
    Map<DtekRegion, bool>? verificationRequiredByRegion,
  }) {
    return HomeState(
      allSchedules: allSchedules ?? this.allSchedules,
      currentRegion: currentRegion ?? this.currentRegion,
      currentGroup: currentGroup ?? this.currentGroup,
      notificationGroups: notificationGroups ?? this.notificationGroups,
      isLoading: isLoading ?? this.isLoading,
      isRefreshing: isRefreshing ?? this.isRefreshing,
      statusMessage: statusMessage ?? this.statusMessage,
      statusColor: statusColor ?? this.statusColor,
      viewMode: viewMode ?? this.viewMode,
      historyDate: clearHistoryDate ? null : (historyDate ?? this.historyDate),
      historySchedule: clearHistorySchedule
          ? null
          : (historySchedule ?? this.historySchedule),
      historyVersions: historyVersions ?? this.historyVersions,
      selectedVersionIndex: selectedVersionIndex ?? this.selectedVersionIndex,
      hideUnchangedScheduleVersions:
          hideUnchangedScheduleVersions ?? this.hideUnchangedScheduleVersions,
      lastUpdateOldStats: lastUpdateOldStats ?? this.lastUpdateOldStats,
      wasUpdated: wasUpdated ?? this.wasUpdated,
      isCachedData: isCachedData ?? this.isCachedData,
      dataSourceMode: dataSourceMode ?? this.dataSourceMode,
      powerMonitorEnabled: powerMonitorEnabled ?? this.powerMonitorEnabled,
      realOutageIntervals: realOutageIntervals ?? this.realOutageIntervals,
      powerStatus: powerStatus ?? this.powerStatus,
      realHourSegments: clearRealHourSegments
          ? null
          : (realHourSegments ?? this.realHourSegments),
      currentDisplaySchedule: clearCurrentDisplaySchedule
          ? null
          : (currentDisplaySchedule ?? this.currentDisplaySchedule),
      cachedIntervals: cachedIntervals ?? this.cachedIntervals,
      isRealSourceConfigured:
          isRealSourceConfigured ?? this.isRealSourceConfigured,
      hasRealCoverage: hasRealCoverage ?? this.hasRealCoverage,
      isEmergencyActive: isEmergencyActive ?? this.isEmergencyActive,
      isEmergencyPossible: isEmergencyPossible ?? this.isEmergencyPossible,
      emergencyNoticeText: emergencyNoticeText ?? this.emergencyNoticeText,
      emergencyScope: clearEmergencyScope
          ? null
          : (emergencyScope ?? this.emergencyScope),
      emergencyAffectedRaions:
          emergencyAffectedRaions ?? this.emergencyAffectedRaions,
      isEmergencyStatusStale:
          isEmergencyStatusStale ?? this.isEmergencyStatusStale,
      savedAddresses: savedAddresses ?? this.savedAddresses,
      activeAddress:
          clearActiveAddress ? null : (activeAddress ?? this.activeAddress),
      addressStatuses: addressStatuses ?? this.addressStatuses,
      isHouseStatusLoading:
          isHouseStatusLoading ?? this.isHouseStatusLoading,
      houseStatusError: clearHouseStatusError
          ? null
          : (houseStatusError ?? this.houseStatusError),
      hideHouseStatusCard: hideHouseStatusCard ?? this.hideHouseStatusCard,
      alwaysShowHouseStatusCard:
          alwaysShowHouseStatusCard ?? this.alwaysShowHouseStatusCard,
      hideEmergencyAlertBanner:
          hideEmergencyAlertBanner ?? this.hideEmergencyAlertBanner,
      isDtekVerificationRequired:
          isDtekVerificationRequired ?? this.isDtekVerificationRequired,
      verificationRequiredByRegion:
          verificationRequiredByRegion ?? this.verificationRequiredByRegion,
    );
  }
}
