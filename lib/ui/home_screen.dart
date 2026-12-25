import '../services/schedule_clock.dart';
import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/data_source_mode.dart';
import '../models/dtek_region.dart';
import '../models/schedule_status.dart';
import '../models/schedule_view_mode.dart';
import '../services/achievement_service.dart';
import '../services/app_logger.dart';
import '../services/darkness_theme_service.dart';
import '../services/desktop_tray_coordinator.dart';
import '../services/desktop_sync_service.dart';
import '../services/parser_service.dart';
import '../services/visible_schedule_ticker.dart';
import '../services/widget_refresh_service.dart';
import '../services/preferences_helper.dart';
import '../services/schedule_calculation_service.dart';
import '../utils/app_formatters.dart';
import 'achievements_screen.dart';
import 'analytics_screen.dart';
import 'dtek_verification_screen.dart';
import 'dialogs/address_manager_sheet.dart';
import 'dialogs/app_update_dialog.dart';
import 'dialogs/house_notice_dialog.dart';
import 'dialogs/hour_detail_dialog.dart';
import 'dialogs/queue_picker_sheet.dart';
import 'dialogs/shortcut_help_dialog.dart';
import 'dialogs/version_picker_sheet.dart';
import 'state/app_update_notifier.dart';
import 'helpers/horizontal_swipe_detector.dart';
import 'logs_page.dart';
import 'settings_page.dart';
import 'shortcuts/app_intents.dart';
import 'shortcuts/keyboard_shortcut_wrapper.dart';
import 'shortcuts/shortcut_registry.dart';
import 'state/home_notifier.dart';
import 'state/schedule_version_preferences.dart';
import 'widgets/festive/festive_decorations.dart';
import 'widgets/festive/festive_garland_bar.dart';
import 'widgets/festive/new_year_snow_overlay.dart';
import 'widgets/home/countdown_card.dart';
import 'widgets/home/manual_refresh_indicator.dart';
import 'widgets/home/darkness_stage_banner.dart';
import 'widgets/home/data_source_toggle.dart';
import 'widgets/home/displayed_schedule_acknowledgment.dart';
import 'widgets/home/displayed_emergency_acknowledgment.dart';
import 'widgets/home/dtek_verification_banner.dart';
import 'widgets/home/emergency_alert_banner.dart';
import 'widgets/home/house_status_card.dart';
import 'widgets/home/predicted_mode_grid_cell.dart';
import 'widgets/home/real_mode_grid_cell.dart';
import 'widgets/home/schedule_intervals_list.dart';

class HomeScreen extends ConsumerStatefulWidget {
  final VoidCallback? onThemeChanged;
  final VoidCallback? onScaleChanged;

  const HomeScreen({super.key, this.onThemeChanged, this.onScaleChanged});

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends ConsumerState<HomeScreen>
    with WidgetsBindingObserver {
  final DesktopTrayCoordinator _desktopTrayCoordinator =
      DesktopTrayCoordinator();
  final AchievementService _achievementService = AchievementService();
  final FocusNode _focusNode = FocusNode();
  bool _isNavigating = false;

  int _lastAutoRefreshMinute = -1;
  int _lastRenderedMinute = -1;
  late final VisibleScheduleTicker _ticker;
  WidgetRefreshService? _widgetRefreshService;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(DesktopSyncService().init());
    _initAchievements();
    _ticker = VisibleScheduleTicker(
      foregroundOnly: defaultTargetPlatform == TargetPlatform.android,
      initialState: WidgetsBinding.instance.lifecycleState,
      now: ScheduleClock.now,
      onMinute: _onMinute,
      onResume: () {
        unawaited(ref.read(homeNotifierProvider.notifier).refreshAfterResume());
      },
    );

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_initializeHome());
      ref.read(homeNotifierProvider.notifier).initPowerMonitor();
      unawaited(ref.read(appUpdateProvider.notifier).checkSilently());
    });
  }

  Future<void> _initializeHome() async {
    final notifier = ref.read(homeNotifierProvider.notifier);
    try {
      // Native Android capability is independent of theme/platform overrides.
      await notifier.loadPreferencesAndData(
          refreshSchedules: !Platform.isAndroid);
      if (!mounted || !Platform.isAndroid) return;
      final service = WidgetRefreshService(onRefresh: () async {
        if (!mounted) return;
        Navigator.of(context).popUntil((route) => route.isFirst);
        await notifier.refreshFromWidget();
      });
      _widgetRefreshService = service;
      final refreshed = await service.start();
      if (mounted && !refreshed) await notifier.loadData();
    } catch (error, stack) {
      AppLogger.e('Cannot initialize home screen',
          tag: 'Home', error: error, stackTrace: stack);
    }
  }

  void _onMinute(DateTime current) {
    if (!mounted) return;
    final darknessTheme = DarknessThemeService();
    darknessTheme.checkSeasonalEvent();
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    if (darknessTheme.shouldTriggerNewYearFirework &&
        (lifecycle == null || lifecycle == AppLifecycleState.resumed)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        unawaited(NewYearSnowBurstHub.triggerFireworkIfDue(darknessTheme));
      });
    }
    final notifier = ref.read(homeNotifierProvider.notifier);
    unawaited(notifier.handleDayRolloverIfNeeded());
    if (!DesktopSyncService().isInitialized &&
        current.minute % 15 == 0 &&
        current.minute != _lastAutoRefreshMinute) {
      _lastAutoRefreshMinute = current.minute;
      unawaited(
          notifier.loadData(silent: true, diagnosticSource: 'home_timer'));
    }
    if (current.minute != _lastRenderedMinute) {
      _lastRenderedMinute = current.minute;
      notifier.recalculateDisplayData();
      unawaited(notifier.refreshEmergencyStatus());
    }
  }

  Future<void> _initAchievements() async {
    _achievementService.onAchievementUnlocked = (achievement) {
      if (mounted) {
        AchievementUnlockedOverlay.show(context, achievement);
      }
    };
    await _achievementService.loadAllStates();
    if (!mounted) return;
    _achievementService.trackAppSession();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _focusNode.dispose();
    _desktopTrayCoordinator.dispose();
    _ticker.dispose();
    _widgetRefreshService?.dispose();
    _achievementService.onAchievementUnlocked = null;
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _ticker.lifecycleChanged(state);
    ref
        .read(homeNotifierProvider.notifier)
        .powerMonitor
        .handleAppLifecycleState(state);
    if (state == AppLifecycleState.resumed && mounted) {
      unawaited(
          ref.read(homeNotifierProvider.notifier).handleDayRolloverIfNeeded());
      unawaited(ref.read(appUpdateProvider.notifier).checkSilently());
      setState(() {});
    }
  }

  void _showVersionPicker(HomeState state) {
    VersionPickerSheet.show(
      context: context,
      versions: state.historyVersions,
      selectedVersionIndex: state.selectedVersionIndex,
      onVersionSelected: (index) {
        ref.read(homeNotifierProvider.notifier).selectPublication(
              state.historyVersions[index],
              group: state.currentGroup,
              date: state.displayDate,
            );
      },
      contentBuilder: (_) => Consumer(builder: (context, ref, child) {
        final current = ref.watch(homeNotifierProvider);
        final date = current.displayDate;
        return VersionPickerSheet(
          key: ValueKey(
              '${current.qualifiedCurrentGroup}:${AppFormatters.formatDateKey(date)}'),
          versions: current.historyVersions,
          selectedVersionIndex: current.selectedVersionIndex,
          contextLabel:
              '${current.showRegionBadge ? AppFormatters.formatGroupBadge(current.currentGroup, region: current.currentRegion) : AppFormatters.formatGroupName(current.currentGroup)}'
              ' · ${AppFormatters.formatDate(date)}',
          onVersionSelected: (index) =>
              ref.read(homeNotifierProvider.notifier).selectPublication(
                    current.historyVersions[index],
                    group: current.qualifiedCurrentGroup,
                    date: date,
                  ),
        );
      }),
    );
  }

  Future<void> _selectDateAndLoad(HomeState state) async {
    final now = ScheduleClock.now();
    final today = DateTime(now.year, now.month, now.day);
    final firstAllowed = DateTime(2024);
    DateTime defaultInitial =
        state.historyDate ?? DateTime(now.year, now.month, now.day - 1);
    if (defaultInitial.isAfter(today)) {
      defaultInitial = today;
    }
    if (defaultInitial.isBefore(firstAllowed)) {
      defaultInitial = firstAllowed;
    }

    final DateTime? picked = await showDatePicker(
      context: context,
      initialDate: defaultInitial,
      firstDate: firstAllowed,
      lastDate: today,
      locale: const Locale("uk", "UA"),
    );
    if (picked != null) {
      if (DateUtils.isSameDay(picked, today)) {
        await ref
            .read(homeNotifierProvider.notifier)
            .setViewMode(ScheduleViewMode.today);
      } else {
        await ref.read(homeNotifierProvider.notifier).selectDate(picked);
      }
    } else {
      ref.read(homeNotifierProvider.notifier).cancelDateSelection();
    }
  }

  String _getOutageInfoText(HomeState state) {
    return ScheduleCalculationService.getOutageInfoText(
      state.currentDisplaySchedule,
      state.viewMode == ScheduleViewMode.tomorrow,
      powerMonitorEnabled: state.powerMonitorEnabled,
      dataSourceMode: state.dataSourceMode,
      realOutageIntervals: state.realOutageIntervals,
      displayDate: state.displayDate,
      wasUpdated: state.wasUpdated,
      currentGroup: state.currentGroup,
      lastUpdateOldStats: state.lastUpdateOldStats,
    );
  }

  String? _getScheduleVersionString(HomeState state) {
    if (state.historyVersions.isNotEmpty) {
      final version = (state.selectedVersionIndex >= 0 &&
              state.selectedVersionIndex < state.historyVersions.length)
          ? state.historyVersions[state.selectedVersionIndex]
          : state.historyVersions.last;
      return version.timeString;
    }

    final source = state.currentFullSchedule?.lastUpdatedSource;
    if (source != null) {
      final clean = source
          .replaceFirst('Оновлено ДТЕК:', '')
          .replaceFirst("З пам'яті:", '')
          .trim();
      if (clean.isNotEmpty && clean != 'Невідомо' && clean != 'Немає даних') {
        return clean;
      }
    }

    return null;
  }

  String _getScheduleClipboardText(HomeState state) {
    if (!state.hasDisplayData || state.isMissingRealDataSource) {
      return "";
    }

    final outageText = _getOutageInfoText(state);
    final intervals = state.cachedIntervals.isNotEmpty
        ? state.cachedIntervals
        : (state.powerMonitorEnabled &&
                state.dataSourceMode == DataSourceMode.real
            ? ScheduleCalculationService.generateRealIntervals(
                state.realOutageIntervals,
                state.displayDate,
                isOffline: ref
                    .read(homeNotifierProvider.notifier)
                    .powerMonitor
                    .isOffline,
                baseSchedule: state.currentDisplaySchedule,
              )
            : ScheduleCalculationService.generateIntervals(
                state.currentDisplaySchedule));

    final versionStr = _getScheduleVersionString(state);
    final effectiveMode = state.powerMonitorEnabled
        ? state.dataSourceMode
        : DataSourceMode.predicted;

    return ScheduleCalculationService.formatScheduleClipboardSummary(
      group: state.currentGroup,
      date: state.displayDate,
      dataSourceMode: effectiveMode,
      scheduleVersion: versionStr,
      outageInfoText: outageText,
      intervals: intervals,
    );
  }

  Widget _buildDarknessStageBar() => DarknessStageBanner(
        onThemeChanged: widget.onThemeChanged,
      );

  Widget _buildEmergencyAlertBanner(HomeState state, HomeNotifier notifier) =>
      DisplayedEmergencyAcknowledgment(
        status: notifier.emergencyStatus,
        onAcknowledge: notifier.acknowledgeDisplayedEmergency,
        child: EmergencyAlertBanner(
          isActive: true,
          isStale: state.isEmergencyStatusStale,
          isPossible: state.isEmergencyPossible,
          noticeText: state.emergencyNoticeText,
          presentation: state.emergencyBannerPresentation,
          region: state.showRegionBadge ? state.currentRegion : null,
          onLongPress: () => _confirmHideEmergencyBanner(notifier, state.currentRegion),
        ),
      );

  Widget _buildDataSourceToggle(HomeState state, HomeNotifier notifier,
          {required bool isMobile}) =>
      DataSourceToggle(
        powerMonitorEnabled: state.powerMonitorEnabled,
        currentMode: state.dataSourceMode,
        onModeChanged: notifier.switchMode,
        powerStatus: state.powerStatus,
        leadingNotice: !isMobile && state.shouldShowEmergencyAlertBanner
            ? _buildEmergencyAlertBanner(state, notifier)
            : null,
      );

  Widget _buildPlaceholder(BuildContext context, String message) {
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 280, maxHeight: 500),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(40),
          child: Text(
            message,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 16,
              color: Theme.of(context)
                  .textTheme
                  .bodyLarge
                  ?.color
                  ?.withValues(alpha: 0.7),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildGrid(HomeState state, int columns) {
    if (state.isMissingRealDataSource) {
      return _buildPlaceholder(
        context,
        "URL бази даних не налаштовано. Перейдіть в Налаштування.",
      );
    }

    if (!state.hasDisplayData) {
      return _buildPlaceholder(context, "Дані відсутні");
    }

    final bool isRealMode = state.powerMonitorEnabled &&
        state.dataSourceMode == DataSourceMode.real;
    final schedule = state.currentDisplaySchedule;
    final realHourSegments = state.realHourSegments;

    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      padding: const EdgeInsets.all(12),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: columns,
        childAspectRatio: 1.5,
        crossAxisSpacing: 8,
        mainAxisSpacing: 8,
      ),
      itemCount: 24,
      itemBuilder: (context, index) {
        final bool isCurrentHour = state.viewMode == ScheduleViewMode.today &&
            ScheduleClock.now().hour == index;

        if (isRealMode &&
            realHourSegments != null &&
            index < realHourSegments.length) {
          return RealModeGridCell(
            hour: index,
            segments: realHourSegments[index],
            isCurrentHour: isCurrentHour,
            viewMode: state.viewMode,
            onLongPress: () => _showHourDetailTooltip(state, index),
          );
        }

        final status = schedule?.hours[index] ?? LightStatus.unknown;
        return PredictedModeGridCell(
          hour: index,
          status: status,
          isCurrentHour: isCurrentHour,
        );
      },
    );
  }

  void _showHourDetailTooltip(HomeState state, int hour) {
    final segments = state.realHourSegments;
    if (segments == null || hour >= segments.length) return;
    HourDetailDialog.show(
      context: context,
      hour: hour,
      segments: segments[hour],
    );
  }

  void _showIntervalMenu(BuildContext context, dynamic interval) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text("Меню не підтримується для цього режиму")),
    );
  }

  void _openAnalytics(String groupKey) {
    if (_isNavigating) return;
    _isNavigating = true;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => AnalyticsScreen(groupKey: groupKey),
      ),
    ).whenComplete(() {
      _isNavigating = false;
    });
  }

  Future<void> _openSettings() async {
    if (_isNavigating) return;
    _isNavigating = true;
    try {
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (context) => SettingsPage(
            onNotificationsChanged: ref.read(homeNotifierProvider.notifier).updateNotificationsOnly,
            onThemeChanged: widget.onThemeChanged,
            onScaleChanged: widget.onScaleChanged,
          ),
        ),
      );
    } finally {
      _isNavigating = false;
    }
    if (!mounted) return;
    ref.read(homeNotifierProvider.notifier).loadPreferencesAndData();
    ref.read(homeNotifierProvider.notifier).initPowerMonitor();
  }

  void _openAchievements() {
    if (_isNavigating) return;
    _isNavigating = true;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => const AchievementsScreen(),
      ),
    ).whenComplete(() {
      _isNavigating = false;
    });
  }

  void _openLogs() {
    if (_isNavigating) return;
    _isNavigating = true;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => const LogsPage(),
      ),
    ).whenComplete(() {
      _isNavigating = false;
    });
  }

  Future<void> _openDtekVerification(
    HomeNotifier notifier, {
    required DtekRegion region,
  }) async {
    if (_isNavigating) return;
    _isNavigating = true;
    ParserFetchResult? result;
    try {
      result = await DtekVerificationScreen.open(
        context,
        region: region,
        parser: notifier.parserServiceFor(region),
      );
    } finally {
      _isNavigating = false;
    }
    if (!mounted || result == null) return;
    final publishedToWorker = await notifier.applyInteractiveVerificationResult(
      result,
      region: region,
    );
    if (!mounted) return;
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          publishedToWorker
              ? 'Перевірку пройдено — графік оновлено та надіслано на сервер'
              : 'Перевірку пройдено — графік оновлено',
        ),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Future<void> _openManualQueuePicker(
    BuildContext context,
    HomeState state,
    HomeNotifier notifier,
  ) async {
    final selected = await QueuePickerSheet.showSingle(
      context,
      initialRegion: state.currentRegion,
      currentGroup: state.currentGroup,
      kremGroups: ParserService.allGroups,
      kemGroups: state.availableGroupsForRegion(DtekRegion.kem),
    );
    if (selected == null) return;
    await notifier.changeGroup(selected.bareGroup, region: selected.region);
  }

  Widget _buildAppBarTitle(
      BuildContext context, HomeState state, HomeNotifier notifier, bool isDark) {
    final accent = DarknessThemeService().isEnabled
        ? Theme.of(context).colorScheme.primary
        : (isDark ? Colors.orange : Colors.deepPurple);
    final activeAddress = state.activeAddress;
    if (activeAddress == null) {
      final label = state.currentGroup.isEmpty
          ? 'Оберіть чергу'
          : (state.showRegionBadge
              ? AppFormatters.formatGroupBadge(state.currentGroup,
                  region: state.currentRegion, short: true)
              : AppFormatters.formatGroupName(state.currentGroup));
      return ConstrainedBox(
        constraints: BoxConstraints(
            maxWidth: MediaQuery.textScalerOf(context).scale(220)),
        child: InkWell(
          key: const ValueKey('home_manual_queue_selector'),
          borderRadius: BorderRadius.circular(10),
          onTap: () => _openManualQueuePicker(context, state, notifier),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 19,
                      fontWeight: FontWeight.bold,
                      color: isDark ? Colors.white : Colors.black87,
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                Icon(Icons.arrow_drop_down, size: 24, color: accent),
              ],
            ),
          ),
        ),
      );
    }

    final locationBadge = activeAddress.locationBadgeLabel(
      fallbackToRegionBadge: state.showRegionBadge,
      avoidDuplicateIn: activeAddress.displayTitle,
    );
    final subtitleStyle = TextStyle(
      fontSize: 11,
      fontWeight: FontWeight.w600,
      color: Theme.of(context).colorScheme.onSurfaceVariant,
    );

    final Widget subtitleWidget;
    if (locationBadge != null && locationBadge.isNotEmpty) {
      final queueSuffix = state.currentGroup.isEmpty
          ? 'без черги'
          : AppFormatters.formatGroupNumber(state.currentGroup);
      subtitleWidget = Row(
        key: const ValueKey('home_active_address_subtitle'),
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Flexible(
            child: Text(
              locationBadge,
              key: const ValueKey('home_active_address_location_badge'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: subtitleStyle,
            ),
          ),
          Text(
            ' · $queueSuffix',
            key: const ValueKey('home_active_address_queue_suffix'),
            maxLines: 1,
            softWrap: false,
            style: subtitleStyle,
          ),
        ],
      );
    } else {
      final plainSubtitle = state.currentGroup.isEmpty
          ? 'Черга не вказана'
          : AppFormatters.formatGroupName(state.currentGroup);
      subtitleWidget = Text(
        plainSubtitle,
        key: const ValueKey('home_active_address_subtitle'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: subtitleStyle,
      );
    }

    final selector = ConstrainedBox(
      constraints: BoxConstraints(
          maxWidth: MediaQuery.textScalerOf(context).scale(220)),
      child: InkWell(
        key: const ValueKey('home_active_address_selector'),
        borderRadius: BorderRadius.circular(10),
        onTap: () => AddressManagerSheet.show(context),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.location_on_rounded, size: 17, color: accent),
                  const SizedBox(width: 4),
                  Flexible(
                    child: Text(
                      activeAddress.displayTitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.bold,
                        color: isDark ? Colors.white : Colors.black87,
                      ),
                    ),
                  ),
                  Icon(Icons.arrow_drop_down, size: 22, color: accent),
                ],
              ),
              subtitleWidget,
            ],
          ),
        ),
      ),
    );

    final tooltipText = activeAddress.fullAddress;
    if (tooltipText.isEmpty) return selector;
    return Tooltip(
      message: tooltipText,
      child: selector,
    );
  }

  void _openHouseNoticeDialog(HomeState state, HomeNotifier notifier) {
    final activeAddress = state.activeAddress;
    if (activeAddress == null) {
      AddressManagerSheet.show(context);
      return;
    }
    HouseNoticeDialog.show(
      context,
      address: activeAddress,
      status: state.activeHouseStatus,
      isRegionalEmergencyActive: state.isEmergencyActive,
      isRegionalEmergencyPossible: state.isEmergencyPossible,
      regionalEmergencyNoticeText: state.emergencyNoticeText,
      onRefresh: () => notifier.refreshActiveHouseStatus(forceRefresh: true),
      onManageAddresses: () => AddressManagerSheet.show(context),
    );
  }

  void _confirmHideHouseCard(HomeNotifier notifier) {
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Приховати картку будинку?'),
        content: const Text(
          'Статус будинку буде приховано з головного екрана. Ви завжди зможете повернути його в Налаштуваннях → Оформлення та інтерфейс.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Скасувати'),
          ),
          FilledButton(
            onPressed: () async {
              Navigator.of(dialogContext).pop();
              await notifier.setHideHouseStatusCard(true);
              if (mounted) {
                ScaffoldMessenger.of(context).hideCurrentSnackBar();
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: const Text('Картку будинку приховано'),
                    behavior: SnackBarBehavior.floating,
                    action: SnackBarAction(
                      label: 'Повернути',
                      onPressed: () => notifier.setHideHouseStatusCard(false),
                    ),
                  ),
                );
              }
            },
            child: const Text('Приховати'),
          ),
        ],
      ),
    );
  }

  void _confirmHideEmergencyBanner(HomeNotifier notifier, DtekRegion region) {
    final scope = region == DtekRegion.kem ? 'у Києві' : 'в області';
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Приховати картку екстрених відключень?'),
        content: Text(
          'Сповіщення про екстрені відключення $scope буде приховано з головного екрана, навіть коли вони діють. Ви завжди зможете повернути його в Налаштуваннях → Оформлення та інтерфейс.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Скасувати'),
          ),
          FilledButton(
            onPressed: () async {
              Navigator.of(dialogContext).pop();
              await notifier.setHideEmergencyAlertBanner(true);
              if (mounted) {
                ScaffoldMessenger.of(context).hideCurrentSnackBar();
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content:
                        const Text('Картку екстрених відключень приховано'),
                    behavior: SnackBarBehavior.floating,
                    action: SnackBarAction(
                      label: 'Повернути',
                      onPressed: () =>
                          notifier.setHideEmergencyAlertBanner(false),
                    ),
                  ),
                );
              }
            },
            child: const Text('Приховати'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(homeNotifierProvider);
    final notifier = ref.read(homeNotifierProvider.notifier);
    return DisplayedScheduleAcknowledgment(
      event: HomeNotifier.scheduleEventForDisplayedState(
          state, ScheduleClock.now()),
      onAcknowledge: notifier.acknowledgeDisplayedSchedule,
      child: _buildContent(context, state, notifier),
    );
  }

  Widget _buildContent(
      BuildContext context, HomeState state, HomeNotifier notifier) {
    final screenWidth = MediaQuery.of(context).size.width;
    final int cols = screenWidth > 800 ? 8 : (screenWidth > 600 ? 6 : 4);

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final platform = Theme.of(context).platform;
    final isMobile =
        platform == TargetPlatform.android || platform == TargetPlatform.iOS;

    return KeyboardShortcutWrapper(
      focusNode: _focusNode,
      shortcuts: AppKeyboardShortcuts.homeShortcuts,
      actions: {
        NavigateDateIntent: CallbackAction<NavigateDateIntent>(
          onInvoke: (intent) {
            notifier.navigateDate(intent.offset);
            return null;
          },
        ),
        JumpToTodayIntent: CallbackAction<JumpToTodayIntent>(
          onInvoke: (intent) {
            final current = ref.read(homeNotifierProvider);
            if (current.viewMode != ScheduleViewMode.today) {
              notifier.setViewMode(ScheduleViewMode.today);
            } else if (current.selectedVersionIndex != -1 &&
                current.historyVersions.isNotEmpty) {
              notifier.selectVersion(current.historyVersions.length - 1);
              if (context.mounted) {
                ScaffoldMessenger.of(context).hideCurrentSnackBar();
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content:
                        Text("Повернуто до актуального графіка на сьогодні"),
                    duration: Duration(seconds: 1),
                    behavior: SnackBarBehavior.floating,
                  ),
                );
              }
            }
            return null;
          },
        ),
        JumpToYesterdayIntent: CallbackAction<JumpToYesterdayIntent>(
          onInvoke: (intent) {
            final current = ref.read(homeNotifierProvider);
            if (current.viewMode != ScheduleViewMode.yesterday) {
              notifier.setViewMode(ScheduleViewMode.yesterday);
            }
            return null;
          },
        ),
        JumpToTomorrowIntent: CallbackAction<JumpToTomorrowIntent>(
          onInvoke: (intent) {
            final current = ref.read(homeNotifierProvider);
            if (current.viewMode != ScheduleViewMode.tomorrow) {
              notifier.setViewMode(ScheduleViewMode.tomorrow);
            }
            return null;
          },
        ),
        CopyScheduleSummaryIntent: CallbackAction<CopyScheduleSummaryIntent>(
          onInvoke: (intent) async {
            final current = ref.read(homeNotifierProvider);
            final text = _getScheduleClipboardText(current);
            if (text.isNotEmpty) {
              await Clipboard.setData(ClipboardData(text: text));
              if (context.mounted) {
                ScaffoldMessenger.of(context).hideCurrentSnackBar();
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text(
                        "Інформацію про відключення скопійовано в буфер обміну"),
                    duration: Duration(seconds: 2),
                    behavior: SnackBarBehavior.floating,
                  ),
                );
              }
            } else if (context.mounted) {
              ScaffoldMessenger.of(context).hideCurrentSnackBar();
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text("Немає даних для копіювання"),
                  duration: Duration(seconds: 1),
                  behavior: SnackBarBehavior.floating,
                ),
              );
            }
            return null;
          },
        ),
        ToggleDataSourceModeIntent: CallbackAction<ToggleDataSourceModeIntent>(
          onInvoke: (intent) {
            notifier.toggleDataSourceMode();
            return null;
          },
        ),
        SetDataSourceModeIntent: CallbackAction<SetDataSourceModeIntent>(
          onInvoke: (intent) {
            notifier.switchMode(intent.mode);
            return null;
          },
        ),
        CycleGroupIntent: CallbackAction<CycleGroupIntent>(
          onInvoke: (intent) {
            notifier.cycleGroup(intent.direction);
            return null;
          },
        ),
        SelectGroupNumberIntent: CallbackAction<SelectGroupNumberIntent>(
          onInvoke: (intent) {
            notifier.selectGroupByIndex(intent.groupNumber);
            return null;
          },
        ),
        RefreshDataIntent: CallbackAction<RefreshDataIntent>(
          onInvoke: (intent) {
            notifier.refresh();
            return null;
          },
        ),
        OpenDatePickerIntent: CallbackAction<OpenDatePickerIntent>(
          onInvoke: (intent) {
            _selectDateAndLoad(ref.read(homeNotifierProvider));
            return null;
          },
        ),
        OpenVersionPickerIntent: CallbackAction<OpenVersionPickerIntent>(
          onInvoke: (intent) {
            if (VersionPickerSheet.isOpen) {
              Navigator.of(context).maybePop();
              return null;
            }
            final current = ref.read(homeNotifierProvider);
            if (current.historyVersions.isNotEmpty) {
              _showVersionPicker(current);
            }
            return null;
          },
        ),
        CycleVersionIntent: CallbackAction<CycleVersionIntent>(
          onInvoke: (intent) {
            final current = ref.read(homeNotifierProvider);
            if (!ref.read(scheduleVersionPreferencesProvider).isLoaded) {
              return null;
            }
            final visibleCount =
                current.versionProjection.visibleIndices.length;
            if (visibleCount > 1) {
              notifier.cycleVersion(intent.direction);
              final updated = ref.read(homeNotifierProvider);
              final ver = updated.selectedVersionIndex >= 0 &&
                      updated.selectedVersionIndex <
                          updated.historyVersions.length
                  ? updated.historyVersions[updated.selectedVersionIndex]
                  : null;
              if (ver != null && context.mounted) {
                ScaffoldMessenger.of(context).hideCurrentSnackBar();
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      ver.isUnavailable
                          ? 'Графік відсутній: ${ver.timeString}'
                          : 'Версія графіка: ${ver.timeString} (${ver.outageString})',
                    ),
                    duration: const Duration(seconds: 1),
                    behavior: SnackBarBehavior.floating,
                  ),
                );
              }
            } else if (visibleCount == 1) {
              if (context.mounted) {
                ScaffoldMessenger.of(context).hideCurrentSnackBar();
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(current.historyVersions.length > 1
                        ? 'Доступна одна версія після приховування повторів'
                        : 'Доступна лише одна версія графіка за цей день'),
                    duration: const Duration(seconds: 1),
                    behavior: SnackBarBehavior.floating,
                  ),
                );
              }
            } else if (current.historyVersions.isEmpty) {
              if (context.mounted) {
                ScaffoldMessenger.of(context).hideCurrentSnackBar();
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('Для обраного дня немає збережених версій'),
                    duration: Duration(seconds: 1),
                    behavior: SnackBarBehavior.floating,
                  ),
                );
              }
            }
            return null;
          },
        ),
        ToggleThemeIntent: CallbackAction<ToggleThemeIntent>(
          onInvoke: (intent) async {
            try {
              final prefs = await PreferencesHelper.getSafeInstance();
              final current = prefs.getBool('is_dark_mode') ?? true;
              final next = !current;
              await prefs.setBool('is_dark_mode', next);
              AchievementService().trackThemeToggle();
              widget.onThemeChanged?.call();
              if (context.mounted) {
                ScaffoldMessenger.of(context).hideCurrentSnackBar();
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      next ? 'Увімкнено темну тему' : 'Увімкнено світлу тему',
                    ),
                    duration: const Duration(seconds: 1),
                    behavior: SnackBarBehavior.floating,
                  ),
                );
              }
            } catch (e) {
              AppLogger.e('Error toggling theme via shortcut',
                  tag: 'HomeScreen', error: e);
            }
            return null;
          },
        ),
        OpenAnalyticsIntent: CallbackAction<OpenAnalyticsIntent>(
          onInvoke: (intent) {
            final current = ref.read(homeNotifierProvider);
            _openAnalytics(current.qualifiedCurrentGroup.isNotEmpty
                ? current.qualifiedCurrentGroup
                : 'GPV2.1');
            return null;
          },
        ),
        OpenSettingsIntent: CallbackAction<OpenSettingsIntent>(
          onInvoke: (intent) {
            _openSettings();
            return null;
          },
        ),
        OpenAchievementsIntent: CallbackAction<OpenAchievementsIntent>(
          onInvoke: (intent) {
            _openAchievements();
            return null;
          },
        ),
        OpenLogsIntent: CallbackAction<OpenLogsIntent>(
          onInvoke: (intent) {
            _openLogs();
            return null;
          },
        ),
        ToggleShortcutHelpIntent: CallbackAction<ToggleShortcutHelpIntent>(
          onInvoke: (intent) {
            ShortcutHelpDialog.show(context);
            return null;
          },
        ),
        CloseTopModalOrGoBackIntent:
            CallbackAction<CloseTopModalOrGoBackIntent>(
          onInvoke: (intent) {
            Navigator.of(context).maybePop();
            return null;
          },
        ),
      },
      child: HorizontalSwipeDetector(
        behavior: HitTestBehavior.translucent,
        minDistance: 60.0,
        onSwipeLeft: () => notifier.navigateDate(1),
        onSwipeRight: () => notifier.navigateDate(-1),
        child: Scaffold(
          appBar: AppBar(
            title: _buildAppBarTitle(context, state, notifier, isDark),
            centerTitle: true,
            flexibleSpace: DarknessThemeService().isNewYearThemeActive
                ? const FestiveAppBarStarryBackground()
                : null,
            actions: [
              IconButton(
                icon: Icon(Icons.refresh,
                    color: isDark ? Colors.white : Colors.black87),
                tooltip: 'Оновити (R / F5)',
                onPressed: () async {
                  await notifier.refresh();
                },
              ),
              IconButton(
                icon: Icon(Icons.analytics_outlined,
                    color: DarknessThemeService().isEnabled
                        ? Theme.of(context).colorScheme.primary
                        : (isDark ? Colors.orange : Colors.deepPurple)),
                tooltip: 'Аналітика (G / F2)',
                onPressed: () => _openAnalytics(
                    state.qualifiedCurrentGroup.isNotEmpty
                        ? state.qualifiedCurrentGroup
                        : 'GPV2.1'),
              ),
              if (Theme.of(context).platform == TargetPlatform.windows ||
                  Theme.of(context).platform == TargetPlatform.linux ||
                  Theme.of(context).platform == TargetPlatform.macOS ||
                  MediaQuery.sizeOf(context).width >= 500)
                IconButton(
                  icon: Icon(Icons.keyboard_outlined,
                      color: isDark ? Colors.white70 : Colors.black54),
                  tooltip: 'Гарячі клавіші (F1)',
                  onPressed: () => ShortcutHelpDialog.show(context),
                ),
              Consumer(
                builder: (context, ref, child) {
                  final updateState = ref.watch(appUpdateProvider);
                  if (!updateState.shouldShowBadge ||
                      updateState.updateInfo == null) {
                    return const SizedBox.shrink();
                  }
                  return IconButton(
                    icon: Badge(
                      label: const Text(
                        'NEW',
                        style: TextStyle(
                          fontSize: 9,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      backgroundColor: Theme.of(context).colorScheme.primary,
                      textColor: Theme.of(context).colorScheme.onPrimary,
                      child: Icon(
                        Icons.system_update_rounded,
                        color: Theme.of(context).colorScheme.primary,
                      ),
                    ),
                    tooltip:
                        'Доступне оновлення Lumen v${updateState.updateInfo!.latestVersion}',
                    onPressed: () => AppUpdateDialog.show(
                      context,
                      updateState.updateInfo!,
                    ),
                  );
                },
              ),
              IconButton(
                icon: Icon(Icons.settings,
                    color: isDark ? Colors.white : Colors.black87),
                tooltip: 'Налаштування (O / F10)',
                onPressed: _openSettings,
              ),
            ],
          ),
          body: Stack(
            children: [
              Column(
                children: [
                  if (DarknessThemeService().isNewYearThemeActive)
                    const FestiveGarlandBar(),
                  Padding(
                    padding: EdgeInsets.symmetric(
                      vertical:
                          DarknessThemeService().isNewYearThemeActive ? 6.0 : 12.0,
                    ),
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          IconButton(
                            icon: DarknessThemeService().buildArrowIcon(
                              forward: false,
                              color: state.isAtEarliestDate
                                  ? (Theme.of(context)
                                              .textTheme
                                              .titleLarge
                                              ?.color ??
                                          Colors.white)
                                      .withValues(alpha: 0.3)
                                  : (Theme.of(context)
                                          .textTheme
                                          .titleLarge
                                          ?.color ??
                                      Colors.white),
                            ),
                            onPressed: state.isAtEarliestDate
                                ? null
                                : () => notifier.navigateDate(-1),
                          ),
                          Padding(
                            padding:
                                const EdgeInsets.symmetric(horizontal: 4.0),
                            child: ChoiceChip(
                              label: const Text('Минуле'),
                              selected: state.isHistoryMode,
                              onSelected: (bool selected) async {
                                await _selectDateAndLoad(state);
                              },
                            ),
                          ),
                          Padding(
                            padding:
                                const EdgeInsets.symmetric(horizontal: 4.0),
                            child: ChoiceChip(
                              label: const Text('Сьогодні'),
                              selected:
                                  state.viewMode == ScheduleViewMode.today,
                              onSelected: (bool selected) {
                                if (selected &&
                                    state.viewMode != ScheduleViewMode.today) {
                                  notifier.setViewMode(ScheduleViewMode.today);
                                }
                              },
                            ),
                          ),
                          Padding(
                            padding:
                                const EdgeInsets.symmetric(horizontal: 4.0),
                            child: ChoiceChip(
                              label: const Text('Завтра'),
                              selected:
                                  state.viewMode == ScheduleViewMode.tomorrow,
                              onSelected: (bool selected) {
                                if (selected &&
                                    state.viewMode !=
                                        ScheduleViewMode.tomorrow) {
                                  notifier
                                      .setViewMode(ScheduleViewMode.tomorrow);
                                }
                              },
                            ),
                          ),
                          IconButton(
                            icon: DarknessThemeService().buildArrowIcon(
                              forward: true,
                              color: state.viewMode == ScheduleViewMode.tomorrow
                                  ? (Theme.of(context)
                                              .textTheme
                                              .titleLarge
                                              ?.color ??
                                          Colors.white)
                                      .withValues(alpha: 0.3)
                                  : (Theme.of(context)
                                          .textTheme
                                          .titleLarge
                                          ?.color ??
                                      Colors.white),
                            ),
                            onPressed:
                                state.viewMode == ScheduleViewMode.tomorrow
                                    ? null
                                    : () => notifier.navigateDate(1),
                          ),
                        ],
                      ),
                    ),
                  ),
                  _buildDataSourceToggle(state, notifier, isMobile: isMobile),
                  _buildDarknessStageBar(),
                  GestureDetector(
                    onTap: (state.historyVersions.isNotEmpty)
                        ? () => _showVersionPicker(state)
                        : null,
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Flexible(
                            child: Text(state.statusMessage,
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                    color: state.statusColor,
                                    fontSize: 12,
                                    fontWeight: FontWeight.bold))),
                        if (state.historyVersions.isNotEmpty)
                          const Icon(Icons.arrow_drop_down,
                              color: Colors.grey, size: 16),
                      ],
                    ),
                  ),
                  if (state.isDtekVerificationRequired && !state.isHistoryMode)
                    DtekVerificationBanner(
                      region: state.currentRegion,
                      isBusy: state.isRefreshing,
                      onVerify: () => _openDtekVerification(
                        notifier,
                        region: state.currentRegion,
                      ),
                    )
                  else if (!state.isHistoryMode &&
                      !state.isLoading &&
                      state.statusColor == Colors.red)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: TextButton.icon(
                        key: const ValueKey('dtek_manual_verify_link'),
                        onPressed: state.isRefreshing
                            ? null
                            : () => _openDtekVerification(
                                  notifier,
                                  region: state.currentRegion,
                                ),
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          padding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 4),
                        ),
                        icon: const Icon(Icons.verified_user_outlined, size: 15),
                        label: Text(
                          state.showRegionBadge
                              ? 'Пройти перевірку ДТЕК (${DtekRegionConfig.forRegion(state.currentRegion).shortBadge})'
                              : 'Пройти перевірку ДТЕК',
                          style: const TextStyle(fontSize: 12),
                        ),
                      ),
                    ),
                  if (isMobile && state.shouldShowEmergencyAlertBanner)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                      child: Center(
                          child: _buildEmergencyAlertBanner(state, notifier)),
                    ),
                  if (!state.isLoading) ...[
                    if (state.viewMode == ScheduleViewMode.today) ...[
                      const SizedBox(height: 8),
                      CountdownCard(
                        fullSchedule: state.currentFullSchedule,
                      ),
                    ],
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8.0),
                      child: Text(
                        _getOutageInfoText(state),
                        style: TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 14,
                            color:
                                Theme.of(context).textTheme.bodyLarge?.color ??
                                    Colors.black87),
                      ),
                    ),
                  ],
                  Expanded(
                    child: ManualRefreshIndicator(
                      operation:
                          state.isRefreshing ? notifier.refreshOperation : null,
                      onRefresh: () async {
                        if (DarknessThemeService().isNewYearThemeActive) {
                          NewYearSnowBurstHub.triggerBurst(
                            normalizedOrigin: const Offset(0.5, 0.12),
                            style: SnowBurstStyle.snowShake,
                          );
                        }
                        await notifier.refresh(silent: true);
                      },
                      child: state.isLoading && !state.isRefreshing
                          ? const Center(
                              child: CircularProgressIndicator(
                                  color: Colors.orange))
                          : ListView(
                              physics: const AlwaysScrollableScrollPhysics(),
                              children: [
                                if (state.shouldShowHouseStatusCard)
                                  HouseStatusCard(
                                    address: state.activeAddress,
                                    status: state.activeHouseStatus,
                                    currentGroup: state.currentGroup,
                                    showRegionBadge: state.showRegionBadge,
                                    isLoading: state.isHouseStatusLoading,
                                    errorMessage: state.houseStatusError,
                                    isRegionalEmergencyActive:
                                        state.isEmergencyActive,
                                    isRegionalEmergencyPossible:
                                        state.isEmergencyPossible,
                                    onTapDetails: () =>
                                        _openHouseNoticeDialog(state, notifier),
                                    onManageAddresses: () =>
                                        AddressManagerSheet.show(context),
                                    onRefresh: () =>
                                        notifier.refreshActiveHouseStatus(
                                            forceRefresh: true),
                                    onLongPress: () =>
                                        _confirmHideHouseCard(notifier),
                                    onSelectGroup: notifier.selectAddressGroup,
                                  ),
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 12.0),
                                  child: _buildGrid(state, cols),
                                ),
                                if (state.hasDisplayData &&
                                    !state.isMissingRealDataSource)
                                  ScheduleIntervalsList(
                                    intervals: state.cachedIntervals,
                                    onIntervalLongPress: _showIntervalMenu,
                                  ),
                              ],
                            ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
