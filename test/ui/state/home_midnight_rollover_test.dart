import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumen/models/data_source_mode.dart';
import 'package:lumen/models/dtek_region.dart';
import 'package:lumen/models/emergency_status.dart';
import 'package:lumen/models/power_event.dart';
import 'package:lumen/models/schedule_status.dart';
import 'package:lumen/models/schedule_view_mode.dart';
import 'package:lumen/services/achievement_service.dart';
import 'package:lumen/services/emergency_status_service.dart';
import 'package:lumen/services/history_service.dart';
import 'package:lumen/services/parser_service.dart';
import 'package:lumen/services/power_monitor_service.dart';
import 'package:lumen/services/schedule_clock.dart';
import 'package:lumen/services/schedule_notification_coordinator.dart';
import 'package:lumen/services/schedule_sync_service.dart';
import 'package:lumen/ui/home_screen.dart';
import 'package:lumen/ui/state/app_update_notifier.dart';
import 'package:lumen/ui/state/home_notifier.dart';
import 'package:lumen/utils/app_formatters.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../../helpers/idle_app_update_notifier.dart';

class _FakePathProvider extends Fake
    with MockPlatformInterfaceMixin
    implements PathProviderPlatform {
  @override
  Future<String?> getApplicationDocumentsPath() async => '.';
}

class _FakeHistoryService extends Fake implements HistoryService {
  @override
  Future<List<ScheduleVersion>> getVersionsForDate(
          DateTime date, String groupKey,
          {DtekRegion? region}) async =>
      const [];

  @override
  Future<String?> getLatestUpdatedAt(
          {required String groupKey,
          required String targetDate,
          DtekRegion? region}) async =>
      null;

  @override
  Future<Map<String, FullSchedule>> getLastKnownSchedules(
          {DtekRegion? region}) async =>
      const {};

  @override
  Future<void> logAction(String message, {String level = 'INFO'}) async {}
}

class _FakeEmergencyStatusService extends Fake
    implements EmergencyStatusService {
  @override
  Stream<EmergencyStatus> get changes => const Stream<EmergencyStatus>.empty();

  @override
  Future<EmergencyStatus> read({DtekRegion region = DtekRegion.krem}) async =>
      EmergencyStatus(region: region);
}

class _WidgetRolloverHomeNotifier extends HomeNotifier {
  final HomeState initialState;

  _WidgetRolloverHomeNotifier({
    required super.now,
    required this.initialState,
    required super.scheduleSyncService,
    required super.historyService,
    required super.powerMonitor,
    required super.emergencyStatusService,
    required super.scheduleNotificationCoordinator,
    required super.achievementService,
  });

  @override
  HomeState build() {
    super.build();
    return initialState;
  }

  @override
  Future<void> loadPreferencesAndData({bool refreshSchedules = true}) async {}

  @override
  Future<void> initPowerMonitor() async {}
}

class _TestParser extends ParserService {
  _TestParser() : super.forTesting();

  ({ParserFetchResult value, int completedAt})? recent;
  Future<({ParserFetchResult value, int completedAt})?>? pending;
  Map<String, FullSchedule> data = {};
  int fetches = 0;

  @override
  Future<({ParserFetchResult value, int completedAt})?>
      recentAndroidSnapshot() async {
    return pending != null ? await pending : recent;
  }

  @override
  Future<Map<String, FullSchedule>> fetchAllSchedules() async {
    fetches++;
    return data;
  }
}

class _FakeNotifications extends Fake
    implements ScheduleNotificationCoordinator {
  @override
  Future<void> handleScheduleUpdate({
    required Map<String, FullSchedule> allSchedules,
    required String currentGroup,
  }) async {}

  @override
  Future<void> updateNotificationsOnly({
    required Map<String, FullSchedule> allSchedules,
    required String currentGroup,
  }) async {}
}

class _FakeAchievements extends Fake implements AchievementService {
  @override
  Future<void> checkAll({
    Map<String, FullSchedule>? schedules,
    String? currentGroup,
  }) async {}
}

class _FakePowerMonitor extends Fake implements PowerMonitorService {
  final List<DateTime> requestedDates = [];

  @override
  void Function(String status)? onStatusChanged;

  @override
  void addEventsSyncedListener(VoidCallback listener) {}

  @override
  void removeEventsSyncedListener(VoidCallback listener) {}

  @override
  void handleAppLifecycleState(
    AppLifecycleState state, {
    bool? foregroundOnlyOverride,
  }) {}

  @override
  bool get isOffline => false;

  @override
  bool get isSourceConfigured => true;

  @override
  String get currentStatus => 'online';

  @override
  Future<void> init() async {}

  @override
  Future<List<PowerEvent>> getLocalEvents() async => const [];

  @override
  Future<List<PowerOutageInterval>> getOutageIntervalsForDate(
    DateTime date, {
    List<PowerEvent>? preloadedEvents,
  }) async {
    requestedDates.add(date);
    return const [];
  }

  @override
  Future<bool> hasCoverageForDate(
    DateTime date, {
    List<PowerEvent>? preloadedEvents,
  }) async =>
      true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final originalPathProvider = PathProviderPlatform.instance;

  setUpAll(() {
    PathProviderPlatform.instance = _FakePathProvider();
  });

  tearDownAll(() {
    PathProviderPlatform.instance = originalPathProvider;
  });

  late Database db;
  late HistoryService history;
  late _TestParser parser;
  late ScheduleSyncService sync;
  late _FakePowerMonitor powerMonitor;
  late ProviderContainer container;
  late HomeNotifier home;
  late DateTime now;

  final dayDSchedule = DailySchedule.fromEncodedString('0' * 24);
  final dayD1Schedule = DailySchedule.fromEncodedString('1' * 24);
  final dayD2Schedule = DailySchedule.fromEncodedString('2' * 24);

  Future<void> initContainer(DateTime initialNow) async {
    now = initialNow;
    SharedPreferences.setMockInitialValues({
      'enable_logging': false,
      'selected_group': 'GPV2.1',
      'power_monitor_enabled': false,
    });
    sqfliteFfiInit();
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await db.execute(
      'CREATE TABLE schedule_history (id INTEGER PRIMARY KEY AUTOINCREMENT, '
      'group_key TEXT, target_date TEXT, schedule_code TEXT, dtek_updated_at TEXT)',
    );
    await db.execute(
      'CREATE TABLE app_logs (id INTEGER PRIMARY KEY AUTOINCREMENT, '
      'timestamp TEXT, level TEXT, message TEXT)',
    );
    history = HistoryService.forTesting(db);
    parser = _TestParser()
      ..data = {
        'GPV2.1': FullSchedule(
          today: dayD1Schedule,
          tomorrow: dayD2Schedule,
          lastUpdatedSource: '25.12.2026 00:05',
        ),
      };
    sync = ScheduleSyncService(parser: parser, historyService: history);
    powerMonitor = _FakePowerMonitor();
    container = ProviderContainer(
      overrides: [
        appUpdateProvider.overrideWith(IdleAppUpdateNotifier.new),
        homeNotifierProvider.overrideWith(
          () => HomeNotifier(
            now: () => now,
            scheduleSyncService: sync,
            historyService: history,
            powerMonitor: powerMonitor,
            emergencyStatusService:
                EmergencyStatusService.forTesting(() async => db),
            scheduleNotificationCoordinator: _FakeNotifications(),
            achievementService: _FakeAchievements(),
          ),
        ),
      ],
    );
    home = container.read(homeNotifierProvider.notifier);
  }

  Future<void> disposeContainer() async {
    container.dispose();
    await db.close();
  }

  group('Midnight rollover from tomorrow to today', () {
    test(
        'Given tomorrow selected at 23:00 on Day D, when app resumes at 01:00 on Day D+1, switches synchronously to today',
        () async {
      await initContainer(ScheduleClock.calendar(2026, 12, 24, 23, 0));
      addTearDown(disposeContainer);

      home.state = home.state.copyWith(
        isLoading: false,
        allSchedules: {
          'GPV2.1': FullSchedule(
            today: dayDSchedule,
            tomorrow: dayD1Schedule,
            lastUpdatedSource: '24.12.2026 21:00',
          ),
        },
      );
      await home.setViewMode(ScheduleViewMode.tomorrow);
      expect(home.state.viewMode, ScheduleViewMode.tomorrow);
      expect(home.state.currentDisplaySchedule?.scheduleHash,
          dayD1Schedule.scheduleHash);

      // Pause app, cross midnight to 01:00 on Day D+1.
      now = ScheduleClock.calendar(2026, 12, 25, 1, 0);

      final pending =
          Completer<({ParserFetchResult value, int completedAt})?>();
      parser.pending = pending.future;

      final resumeFuture = home.refreshAfterResume();

      // Must switch immediately before async resume completes so UI does not flicker "Завтра".
      expect(home.state.viewMode, ScheduleViewMode.today);
      expect(home.state.currentDisplaySchedule?.scheduleHash,
          dayD1Schedule.scheduleHash);
      expect(home.state.allSchedules['GPV2.1']?.today.scheduleHash,
          dayD1Schedule.scheduleHash);
      expect(home.state.allSchedules['GPV2.1']?.tomorrow.isEmpty, isTrue);

      pending.complete((
        value: ParserFetchResult(parser.data, null),
        completedAt: now.millisecondsSinceEpoch,
      ));
      await resumeFuture;

      expect(home.state.viewMode, ScheduleViewMode.today);
      expect(home.state.currentDisplaySchedule?.scheduleHash,
          dayD1Schedule.scheduleHash);
      expect(home.state.allSchedules['GPV2.1']?.tomorrow.scheduleHash,
          dayD2Schedule.scheduleHash);
    });

    test(
        'Given tomorrow selected via navigateDate(+1) at 23:59, when midnight ticks to 00:00, switches to today once without double rotation',
        () async {
      await initContainer(ScheduleClock.calendar(2026, 12, 24, 23, 59));
      addTearDown(disposeContainer);

      home.state = home.state.copyWith(
        isLoading: false,
        allSchedules: {
          'GPV2.1': FullSchedule(
            today: dayDSchedule,
            tomorrow: dayD1Schedule,
            lastUpdatedSource: '24.12.2026 21:00',
          ),
        },
      );
      await home.navigateDate(1);
      expect(home.state.viewMode, ScheduleViewMode.tomorrow);

      // Midnight strikes.
      now = ScheduleClock.calendar(2026, 12, 25, 0, 0);
      final rolledOver = await home.handleDayRolloverIfNeeded();

      expect(rolledOver, isTrue);
      expect(home.state.viewMode, ScheduleViewMode.today);
      expect(home.state.allSchedules['GPV2.1']?.today.scheduleHash,
          dayD1Schedule.scheduleHash);
      expect(home.state.allSchedules['GPV2.1']?.tomorrow.isEmpty, isTrue);

      // Subsequent minute tick on the same day must be a no-op and preserve today's schedule.
      now = ScheduleClock.calendar(2026, 12, 25, 0, 1);
      final rolledOverAgain = await home.handleDayRolloverIfNeeded();

      expect(rolledOverAgain, isFalse);
      expect(home.state.viewMode, ScheduleViewMode.today);
      expect(home.state.allSchedules['GPV2.1']?.today.scheduleHash,
          dayD1Schedule.scheduleHash);
    });

    test(
        'Given tomorrow selected at 23:00 on Day D, stays on tomorrow at 23:59 on the same day',
        () async {
      await initContainer(ScheduleClock.calendar(2026, 12, 24, 23, 0));
      addTearDown(disposeContainer);

      home.state = home.state.copyWith(
        isLoading: false,
        allSchedules: {
          'GPV2.1': FullSchedule(
            today: dayDSchedule,
            tomorrow: dayD1Schedule,
            lastUpdatedSource: '24.12.2026 21:00',
          ),
        },
      );
      await home.setViewMode(ScheduleViewMode.tomorrow);

      now = ScheduleClock.calendar(2026, 12, 24, 23, 59);
      final rolledOver = await home.handleDayRolloverIfNeeded();

      expect(rolledOver, isFalse);
      expect(home.state.viewMode, ScheduleViewMode.tomorrow);
      expect(home.state.currentDisplaySchedule?.scheduleHash,
          dayD1Schedule.scheduleHash);
    });

    test(
        'Given user selects tomorrow AFTER midnight on Day D+1 before stale snapshot applies, fresh tomorrow selection is preserved',
        () async {
      await initContainer(ScheduleClock.calendar(2026, 12, 24, 23, 0));
      addTearDown(disposeContainer);

      home.state = home.state.copyWith(
        isLoading: false,
        allSchedules: {
          'GPV2.1': FullSchedule(
            today: dayDSchedule,
            tomorrow: dayD1Schedule,
            lastUpdatedSource: '24.12.2026 21:00',
          ),
        },
      );

      // Midnight passes while user was on today; user immediately selects tomorrow on Day D+1.
      now = ScheduleClock.calendar(2026, 12, 25, 0, 5);
      await home.setViewMode(ScheduleViewMode.tomorrow);
      expect(home.state.viewMode, ScheduleViewMode.tomorrow);

      // Now a snapshot arrives for Day D+1.
      parser.recent = (
        value: ParserFetchResult(parser.data, null),
        completedAt: now.millisecondsSinceEpoch,
      );
      await home.refreshAfterResume();

      expect(home.state.viewMode, ScheduleViewMode.tomorrow);
      expect(home.state.currentDisplaySchedule?.scheduleHash,
          dayD2Schedule.scheduleHash);
    });

    test(
        'Given 2+ days elapse after selecting tomorrow, resets to today and clears stale in-memory schedules',
        () async {
      await initContainer(ScheduleClock.calendar(2026, 12, 24, 23, 0));
      addTearDown(disposeContainer);

      home.state = home.state.copyWith(
        isLoading: false,
        allSchedules: {
          'GPV2.1': FullSchedule(
            today: dayDSchedule,
            tomorrow: dayD1Schedule,
            lastUpdatedSource: '24.12.2026 21:00',
          ),
        },
      );
      await home.setViewMode(ScheduleViewMode.tomorrow);

      now = ScheduleClock.calendar(2026, 12, 26, 1, 0);
      final rolledOver =
          await home.handleDayRolloverIfNeeded(reloadCache: false);

      expect(rolledOver, isTrue);
      expect(home.state.viewMode, ScheduleViewMode.today);
      expect(home.state.allSchedules['GPV2.1']?.today.isEmpty, isTrue);
      expect(home.state.allSchedules['GPV2.1']?.tomorrow.isEmpty, isTrue);
    });

    test(
        'Handles Kyiv DST spring-forward 23-hour day correctly when rolling over tomorrow to today',
        () async {
      // 2026-03-29 in Europe/Kyiv is a 23-hour day (clocks jump 03:00 -> 04:00).
      await initContainer(ScheduleClock.calendar(2026, 3, 29, 0, 30));
      addTearDown(disposeContainer);

      home.state = home.state.copyWith(
        isLoading: false,
        allSchedules: {
          'GPV2.1': FullSchedule(
            today: dayDSchedule,
            tomorrow: dayD1Schedule,
            lastUpdatedSource: '29.03.2026 00:15',
          ),
        },
      );
      await home.setViewMode(ScheduleViewMode.tomorrow);

      // 23 hours 31 minutes later is already the next calendar day (2026-03-30).
      now = ScheduleClock.calendar(2026, 3, 30, 0, 1);
      final rolledOver =
          await home.handleDayRolloverIfNeeded(reloadCache: false);

      expect(rolledOver, isTrue);
      expect(home.state.viewMode, ScheduleViewMode.today);
      expect(home.state.allSchedules['GPV2.1']?.today.scheduleHash,
          dayD1Schedule.scheduleHash);
    });

    test(
        'Handles Kyiv DST fall-back 25-hour day correctly when rolling over tomorrow to today',
        () async {
      // 2026-10-25 in Europe/Kyiv is a 25-hour day.
      await initContainer(ScheduleClock.calendar(2026, 10, 25, 23, 0));
      addTearDown(disposeContainer);

      home.state = home.state.copyWith(
        isLoading: false,
        allSchedules: {
          'GPV2.1': FullSchedule(
            today: dayDSchedule,
            tomorrow: dayD1Schedule,
            lastUpdatedSource: '25.10.2026 20:00',
          ),
        },
      );
      await home.setViewMode(ScheduleViewMode.tomorrow);

      now = ScheduleClock.calendar(2026, 10, 26, 0, 1);
      final rolledOver =
          await home.handleDayRolloverIfNeeded(reloadCache: false);

      expect(rolledOver, isTrue);
      expect(home.state.viewMode, ScheduleViewMode.today);
      expect(home.state.allSchedules['GPV2.1']?.today.scheduleHash,
          dayD1Schedule.scheduleHash);
    });

    test('Backward clock adjustment does not reset tomorrow selection',
        () async {
      await initContainer(ScheduleClock.calendar(2026, 12, 25, 0, 5));
      addTearDown(disposeContainer);

      await home.setViewMode(ScheduleViewMode.tomorrow);
      expect(home.state.viewMode, ScheduleViewMode.tomorrow);

      // Clock steps backward across midnight (e.g. NTP adjustment).
      now = ScheduleClock.calendar(2026, 12, 24, 23, 59);
      final rolledOver = await home.handleDayRolloverIfNeeded();

      expect(rolledOver, isFalse);
      expect(home.state.viewMode, ScheduleViewMode.tomorrow);
    });

    test('History and yesterday modes are preserved across midnight', () async {
      await initContainer(ScheduleClock.calendar(2026, 12, 24, 23, 30));
      addTearDown(disposeContainer);

      final archivedDate = DateTime(2026, 12, 20);
      home.state = home.state.copyWith(
        viewMode: ScheduleViewMode.history,
        historyDate: archivedDate,
        historySchedule: dayDSchedule,
      );

      now = ScheduleClock.calendar(2026, 12, 25, 1, 0);
      await home.handleDayRolloverIfNeeded(reloadCache: false);

      expect(home.state.viewMode, ScheduleViewMode.history);
      expect(home.state.historyDate, archivedDate);
      expect(home.state.historySchedule?.scheduleHash,
          dayDSchedule.scheduleHash);
    });

    test('Real mode reloads outage data for new today on midnight rollover',
        () async {
      await initContainer(ScheduleClock.calendar(2026, 12, 24, 23, 0));
      addTearDown(disposeContainer);

      home.state = home.state.copyWith(
        powerMonitorEnabled: true,
        dataSourceMode: DataSourceMode.real,
        isLoading: false,
      );
      await home.setViewMode(ScheduleViewMode.tomorrow);
      powerMonitor.requestedDates.clear();

      now = ScheduleClock.calendar(2026, 12, 25, 0, 1);
      final rolledOver = await home.handleDayRolloverIfNeeded();

      expect(rolledOver, isTrue);
      expect(home.state.viewMode, ScheduleViewMode.today);
      expect(powerMonitor.requestedDates, isNotEmpty);
      expect(
        DateUtils.isSameDay(
          powerMonitor.requestedDates.last,
          DateTime(2026, 12, 25),
        ),
        isTrue,
      );
    });

    test(
        'Incoming cached snapshot after midnight resets stale tomorrow selection to today',
        () async {
      await initContainer(ScheduleClock.calendar(2026, 12, 24, 23, 0));
      addTearDown(disposeContainer);

      await home.setViewMode(ScheduleViewMode.tomorrow);
      expect(home.state.viewMode, ScheduleViewMode.tomorrow);

      await db.insert('schedule_history', {
        'group_key': 'GPV2.1',
        'target_date': AppFormatters.formatDateKey(ScheduleClock.now()),
        'schedule_code': dayD1Schedule.scheduleHash,
        'dtek_updated_at': '25.12.2026 00:05',
      });

      now = ScheduleClock.calendar(2026, 12, 25, 0, 5);
      await home.refreshReceivedSchedules();

      expect(home.state.viewMode, ScheduleViewMode.today);
    });

    ProviderContainer createWidgetContainer(DateTime initialNow) {
      now = initialNow;
      SharedPreferences.setMockInitialValues({
        'enable_logging': false,
        'selected_group': 'GPV2.1',
        'power_monitor_enabled': false,
      });
      final fakeHistory = _FakeHistoryService();
      final widgetParser = _TestParser()
        ..data = {
          'GPV2.1': FullSchedule(
            today: dayD1Schedule,
            tomorrow: dayD2Schedule,
            lastUpdatedSource: '25.12.2026 00:05',
          ),
        };
      final widgetSync = ScheduleSyncService(
        parser: widgetParser,
        historyService: fakeHistory,
      );
      return ProviderContainer(
        overrides: [
          appUpdateProvider.overrideWith(IdleAppUpdateNotifier.new),
          homeNotifierProvider.overrideWith(
            () => _WidgetRolloverHomeNotifier(
              now: () => now,
              initialState: HomeState(
                isLoading: false,
                allSchedules: {
                  'GPV2.1': FullSchedule(
                    today: dayDSchedule,
                    tomorrow: dayD1Schedule,
                    lastUpdatedSource: '24.12.2026 21:00',
                  ),
                },
                currentDisplaySchedule: dayDSchedule,
              ),
              scheduleSyncService: widgetSync,
              historyService: fakeHistory,
              powerMonitor: _FakePowerMonitor(),
              emergencyStatusService: _FakeEmergencyStatusService(),
              scheduleNotificationCoordinator: _FakeNotifications(),
              achievementService: _FakeAchievements(),
            ),
          ),
        ],
      );
    }

    testWidgets(
        'HomeScreen automatically switches "Завтра" chip to "Сьогодні" when resumed after midnight',
        (tester) async {
      final widgetContainer =
          createWidgetContainer(ScheduleClock.calendar(2026, 12, 24, 23, 0));
      addTearDown(widgetContainer.dispose);

      tester.view.physicalSize = const Size(800, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: widgetContainer,
          child: const MaterialApp(home: HomeScreen()),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // User taps "Завтра" at 23:00.
      await tester.tap(find.widgetWithText(ChoiceChip, 'Завтра'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Завтра'))
            .selected,
        isTrue,
      );

      // User minimizes app at 23:00 and reopens at 01:00 the next day.
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      now = ScheduleClock.calendar(2026, 12, 25, 1, 0);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Сьогодні'))
            .selected,
        isTrue,
      );
      expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Завтра'))
            .selected,
        isFalse,
      );

      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets(
        'HomeScreen switches "Завтра" chip to "Сьогодні" on inactive -> resumed transition across midnight',
        (tester) async {
      final widgetContainer =
          createWidgetContainer(ScheduleClock.calendar(2026, 12, 24, 23, 55));
      addTearDown(widgetContainer.dispose);

      tester.view.physicalSize = const Size(800, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: widgetContainer,
          child: const MaterialApp(home: HomeScreen()),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      await tester.tap(find.widgetWithText(ChoiceChip, 'Завтра'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Завтра'))
            .selected,
        isTrue,
      );

      tester.binding
          .handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      now = ScheduleClock.calendar(2026, 12, 25, 0, 5);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Сьогодні'))
            .selected,
        isTrue,
      );
      expect(
        tester
            .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Завтра'))
            .selected,
        isFalse,
      );

      await tester.pump(const Duration(seconds: 1));
    });
  });
}
