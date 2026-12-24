import 'package:flutter_test/flutter_test.dart';
import 'package:lumen/models/analytics_models.dart';
import 'package:lumen/models/dtek_region.dart';
import 'package:lumen/models/power_event.dart';
import 'package:lumen/models/power_monitor_status.dart';
import 'package:lumen/models/schedule_status.dart';
import 'package:lumen/services/analytics_service.dart';
import 'package:lumen/services/history_service.dart';
import 'package:lumen/services/parser_service.dart';
import 'package:lumen/services/power_monitor_service.dart';
import 'package:lumen/services/schedule_clock.dart';
import 'package:lumen/services/schedule_day_store.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _StubPowerMonitor implements PowerMonitorService {
  @override
  Future<List<PowerEvent>> getLocalEvents() async => const [];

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

  Future<void> saveVersion({
    required String groupKey,
    required String targetDate,
    required String scheduleCode,
    required String updatedAt,
    DtekRegion? region,
  }) =>
      history.persistVersion(
        groupKey: groupKey,
        targetDate: targetDate,
        scheduleCode: scheduleCode,
        dtekUpdatedAt: updatedAt,
        region: region,
      );

  group('GroupStats.displayName', () {
    test('formats KREM groups as Група and KEM queues as Черга', () {
      expect(
        GroupStats(groupKey: 'GPV2.1', totalOffMinutes: 0, daysWithData: 1)
            .displayName,
        'Група 2.1',
      );
      expect(
        GroupStats(
                groupKey: 'kem:GPV18.1', totalOffMinutes: 0, daysWithData: 1)
            .displayName,
        'Черга 18.1',
      );
      expect(
        GroupStats(
                groupKey: 'krem:GPV6.2', totalOffMinutes: 0, daysWithData: 1)
            .displayName,
        'Група 6.2',
      );
    });
  });

  group('AnalyticsService.getGroupComparison', () {
    test('returns Kyiv (KEM) queues isolated from Oblast (KREM) groups',
        () async {
      // KREM data on 2026-12-24
      await saveVersion(
        groupKey: 'GPV1.1',
        targetDate: '2026-12-24',
        scheduleCode: '1' * 10 + '0' * 14, // 600 min off
        updatedAt: '24.12.2026 08:00',
        region: DtekRegion.krem,
      );

      // KEM data on 2026-12-24 (3 queues with different outage totals)
      await saveVersion(
        groupKey: 'GPV18.1',
        targetDate: '2026-12-24',
        scheduleCode: '1' * 4 + '2' * 1 + '3' * 1 + '4' * 1 + '0' * 17,
        // 4*60 + 30 + 30 + 30 = 330 min
        updatedAt: '24.12.2026 08:00',
        region: DtekRegion.kem,
      );
      await saveVersion(
        groupKey: 'GPV2.1',
        targetDate: '2026-12-24',
        scheduleCode: '1' * 2 + '0' * 22, // 120 min
        updatedAt: '24.12.2026 08:00',
        region: DtekRegion.kem,
      );
      await saveVersion(
        groupKey: 'GPV60.1',
        targetDate: '2026-12-24',
        scheduleCode: '1' * 8 + '0' * 16, // 480 min
        updatedAt: '24.12.2026 08:00',
        region: DtekRegion.kem,
      );

      final kemResult = await analytics.getGroupComparison(
        startDayOffset: 0,
        endDayOffset: 0,
        region: DtekRegion.kem,
      );

      expect(
        kemResult.ranked.map((g) => g.groupKey).toList(),
        ['kem:GPV2.1', 'kem:GPV18.1', 'kem:GPV60.1'],
      );
      expect(kemResult.ranked.map((g) => g.totalOffMinutes).toList(),
          [120, 330, 480]);
      expect(kemResult.ranked.every((g) => g.daysWithData == 1), isTrue);
      expect(kemResult.bestGroup, 'kem:GPV2.1');
      expect(kemResult.worstGroup, 'kem:GPV60.1');
      expect(kemResult.averageOffMinutes, closeTo((120 + 330 + 480) / 3, 0.01));
    });

    test('returns empty ranked list for KEM when no data exists in period',
        () async {
      await saveVersion(
        groupKey: 'GPV1.1',
        targetDate: '2026-12-24',
        scheduleCode: '1' * 6 + '0' * 18,
        updatedAt: '24.12.2026 08:00',
        region: DtekRegion.krem,
      );

      final kemResult = await analytics.getGroupComparison(
        startDayOffset: 0,
        endDayOffset: 0,
        region: DtekRegion.kem,
      );

      expect(kemResult.ranked, isEmpty);
      expect(kemResult.bestGroup, isEmpty);
      expect(kemResult.worstGroup, isEmpty);
      expect(kemResult.averageOffMinutes, 0.0);
    });

    test(
        'KREM keeps all 12 static groups, ranks groups with data ahead of 0-data groups, and excludes KEM',
        () async {
      await saveVersion(
        groupKey: 'GPV18.1',
        targetDate: '2026-12-24',
        scheduleCode: '1' * 12 + '0' * 12,
        updatedAt: '24.12.2026 08:00',
        region: DtekRegion.kem,
      );
      await saveVersion(
        groupKey: 'GPV3.1',
        targetDate: '2026-12-24',
        scheduleCode: '1' * 5 + '0' * 19, // 300 min
        updatedAt: '24.12.2026 08:00',
        region: DtekRegion.krem,
      );
      await saveVersion(
        groupKey: 'GPV1.2',
        targetDate: '2026-12-24',
        scheduleCode: '1' * 2 + '0' * 22, // 120 min
        updatedAt: '24.12.2026 08:00',
        region: DtekRegion.krem,
      );

      final kremResult = await analytics.getGroupComparison(
        startDayOffset: 0,
        endDayOffset: 0,
        region: DtekRegion.krem,
      );

      expect(kremResult.ranked.length, ParserService.allGroups.length);
      expect(
        kremResult.ranked
            .every((g) => parseQualifiedGroup(g.groupKey).region == DtekRegion.krem),
        isTrue,
      );
      // Groups with data must be ranked before groups with 0 days of data
      expect(kremResult.ranked[0].groupKey, 'GPV1.2');
      expect(kremResult.ranked[0].totalOffMinutes, 120);
      expect(kremResult.ranked[1].groupKey, 'GPV3.1');
      expect(kremResult.ranked[1].totalOffMinutes, 300);
      expect(kremResult.ranked[2].daysWithData, 0);
      expect(kremResult.bestGroup, 'GPV1.2');
      expect(kremResult.worstGroup, 'GPV3.1');
      expect(kremResult.averageOffMinutes, closeTo(210.0, 0.01));
    });

    test('distinguishes all-on schedule (0 off) from withdrawn schedule (9*24)',
        () async {
      // Queue 1.1: genuine all-green day (0 outage minutes, 1 day of data)
      await saveVersion(
        groupKey: 'GPV1.1',
        targetDate: '2026-12-24',
        scheduleCode: '0' * 24,
        updatedAt: '24.12.2026 08:00',
        region: DtekRegion.kem,
      );
      // Queue 2.1: had 4h outage, then withdrawn via emptyCode
      await saveVersion(
        groupKey: 'GPV2.1',
        targetDate: '2026-12-24',
        scheduleCode: '1' * 4 + '0' * 20,
        updatedAt: '24.12.2026 07:00',
        region: DtekRegion.kem,
      );
      await saveVersion(
        groupKey: 'GPV2.1',
        targetDate: '2026-12-24',
        scheduleCode: DailySchedule.emptyCode,
        updatedAt: '24.12.2026 08:00',
        region: DtekRegion.kem,
      );

      final result = await analytics.getGroupComparison(
        startDayOffset: 0,
        endDayOffset: 0,
        region: DtekRegion.kem,
      );

      expect(result.ranked.length, 1);
      expect(result.ranked.single.groupKey, 'kem:GPV1.1');
      expect(result.ranked.single.totalOffMinutes, 0);
      expect(result.ranked.single.daysWithData, 1);
    });

    test('aggregates multi-day KEM period and tie-breaks numerically',
        () async {
      // Both 2.1 and 10.1 have 120 min total across 2 days
      for (final group in ['GPV10.1', 'GPV2.1']) {
        await saveVersion(
          groupKey: group,
          targetDate: '2026-12-24',
          scheduleCode: '1' * 1 + '0' * 23,
          updatedAt: '24.12.2026 08:00',
          region: DtekRegion.kem,
        );
        await saveVersion(
          groupKey: group,
          targetDate: '2026-12-23',
          scheduleCode: '1' * 1 + '0' * 23,
          updatedAt: '23.12.2026 08:00',
          region: DtekRegion.kem,
        );
      }

      final result = await analytics.getGroupComparison(
        startDayOffset: 0,
        endDayOffset: 6,
        region: DtekRegion.kem,
      );

      expect(result.ranked.map((g) => g.groupKey).toList(),
          ['kem:GPV2.1', 'kem:GPV10.1']);
      expect(result.ranked.first.totalOffMinutes, 120);
      expect(result.ranked.first.daysWithData, 2);
    });

    test('reads KEM observations from dtek_day_observations and getVersionsForDate',
        () async {
      await db.insert('dtek_day_observations', {
        'group_key': 'kem:GPV18.1',
        'target_date': '2026-12-24',
        'snapshot_date': '2026-12-24',
        'source_version': ScheduleClock.parseVersion('24.12.2026 08:00'),
        'schedule_code': '1' * 3 + '0' * 21,
        'dtek_updated_at': '24.12.2026 08:00',
        'history_id': null,
      });

      final versions = await history.getVersionsForDate(
        now,
        'GPV18.1',
        region: DtekRegion.kem,
      );
      expect(versions, hasLength(1));
      expect(versions.single.outageMinutes, 180);

      final result = await analytics.getGroupComparison(
        startDayOffset: 0,
        endDayOffset: 0,
        region: DtekRegion.kem,
      );
      expect(result.ranked, hasLength(1));
      expect(result.ranked.single.groupKey, 'kem:GPV18.1');
      expect(result.ranked.single.totalOffMinutes, 180);
    });
  });
}
