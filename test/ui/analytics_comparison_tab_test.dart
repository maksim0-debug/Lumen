import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumen/models/dtek_region.dart';
import 'package:lumen/models/power_event.dart';
import 'package:lumen/models/power_monitor_status.dart';
import 'package:lumen/services/analytics_service.dart';
import 'package:lumen/services/history_service.dart';
import 'package:lumen/services/power_monitor_service.dart';
import 'package:lumen/services/schedule_clock.dart';
import 'package:lumen/services/schedule_day_store.dart';
import 'package:lumen/ui/analytics_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _StubPowerMonitor implements PowerMonitorService {
  @override
  Future<List<PowerEvent>> getLocalEvents() async => const [];

  @override
  Future<List<PowerOutageInterval>> getOutageIntervalsForDate(
    DateTime date, {
    List<PowerEvent>? preloadedEvents,
  }) async =>
      const [];

  @override
  DateTime? get lastSuccessfulSync => null;

  @override
  PowerMonitorSnapshot get snapshot => PowerMonitorSnapshot.unknown();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Database db;
  late HistoryService history;
  late AnalyticsService analytics;
  final now = ScheduleClock.calendar(2026, 12, 24, 10);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await db.execute(
        'CREATE TABLE schedule_history (id INTEGER PRIMARY KEY AUTOINCREMENT, '
        'group_key TEXT, target_date TEXT, schedule_code TEXT, dtek_updated_at TEXT)');
    await ScheduleDayStore.createSchema(db);
    history = HistoryService.forTesting(db);
    analytics = AnalyticsService(
      powerMonitor: _StubPowerMonitor(),
      historyService: history,
      now: () => now,
    );
  });

  tearDown(() async => db.close());

  testWidgets('Comparison tab displays Kyiv (KEM) queues and updates on region switch',
      (tester) async {
    await tester.runAsync(() async {
      await history.persistVersion(
        groupKey: 'GPV1.1',
        targetDate: '2026-12-24',
        scheduleCode: '1' * 2 + '0' * 22,
        dtekUpdatedAt: '24.12.2026 08:00',
        region: DtekRegion.kem,
      );
      await history.persistVersion(
        groupKey: 'GPV18.1',
        targetDate: '2026-12-24',
        scheduleCode: '1' * 5 + '0' * 19,
        dtekUpdatedAt: '24.12.2026 08:00',
        region: DtekRegion.kem,
      );
      await history.persistVersion(
        groupKey: 'GPV2.1',
        targetDate: '2026-12-24',
        scheduleCode: '1' * 4 + '0' * 20,
        dtekUpdatedAt: '24.12.2026 08:00',
        region: DtekRegion.krem,
      );
    });

    tester.view.physicalSize = const Size(900, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(MaterialApp(
      theme: ThemeData.dark().copyWith(platform: TargetPlatform.windows),
      home: AnalyticsScreen(
        groupKey: 'kem:GPV18.1',
        analyticsService: analytics,
        historyService: history,
      ),
    ));

    Future<void> waitUntilLoaded() async {
      for (var i = 0; i < 60; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)));
        await tester.pump(const Duration(milliseconds: 50));
        if (find.byType(CircularProgressIndicator).evaluate().isEmpty) {
          return;
        }
      }
    }

    await waitUntilLoaded();

    // Switch to Comparison tab ("Порівняння")
    await tester.tap(find.text('Порівняння'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await waitUntilLoaded();

    expect(find.text('Недостатньо даних'), findsNothing);
    expect(find.text('Черга 1.1'), findsWidgets);
    expect(find.text('Черга 18.1 (Ви)'), findsOneWidget);
    expect(find.text('Черга 18.1'), findsWidgets);

    // Switch region to Kyiv Oblast (KREM) via header selector
    await tester.tap(find.byKey(const ValueKey('analytics_queue_selector')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(find.text('Область'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(find.byKey(const ValueKey('queue_chip_krem_GPV2.1')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await waitUntilLoaded();

    // Comparison tab should reload KREM groups and display Група 2.1
    expect(find.text('Група 2.1 (Ви)'), findsOneWidget);
    expect(find.text('Черга 18.1'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)));
    await tester.pump();
  });
}
