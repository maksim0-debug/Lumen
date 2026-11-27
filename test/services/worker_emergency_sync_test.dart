import 'package:flutter_test/flutter_test.dart';
import 'package:lumen/models/emergency_status.dart';
import 'package:lumen/services/emergency_status_service.dart';
import 'package:lumen/services/history_service.dart';
import 'package:lumen/services/parser_service.dart';
import 'package:lumen/services/schedule_change_notification_service.dart';
import 'package:lumen/services/schedule_change_notification_store.dart';
import 'package:lumen/services/schedule_clock.dart';
import 'package:lumen/services/schedule_ingestion_service.dart';
import 'package:lumen/services/worker_schedule_service.dart';
import 'package:lumen/utils/app_formatters.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Database db;
  late HistoryService history;
  late ScheduleIngestionService ingestion;
  late EmergencyStatusService emergencyService;
  late DateTime now;

  Map<String, Object?> snapshotFixture() {
    final source = ScheduleClock.from(now.subtract(const Duration(minutes: 5)));
    final update = '${source.day.toString().padLeft(2, '0')}.'
        '${source.month.toString().padLeft(2, '0')}.${source.year} '
        '${source.hour.toString().padLeft(2, '0')}:${source.minute.toString().padLeft(2, '0')}';
    return {
      'v': 1,
      'journalId': 'journal-1',
      'sequence': 1,
      'todayDate': AppFormatters.formatDateKey(ScheduleClock.from(now)),
      'tomorrowDate': AppFormatters.formatDateKey(ScheduleClock.day(now, 1)),
      'sourceVersion': ScheduleClock.parseVersion(update),
      'sourceUpdatedAt': update,
      'alerts': 0,
      'groups': {
        for (final g in ParserService.allGroups) g: ['0' * 24, null],
      },
    };
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'notification_groups': ['GPV2.1'],
    });
    sqfliteFfiInit();
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    await db.execute(
      'CREATE TABLE schedule_history (id INTEGER PRIMARY KEY AUTOINCREMENT, '
      'group_key TEXT, target_date TEXT, schedule_code TEXT, dtek_updated_at TEXT)',
    );
    await ScheduleChangeNotificationStore.createSchema(db);
    history = HistoryService.forTesting(db);
    emergencyService = EmergencyStatusService.forTesting(() async => db);
    now = ScheduleClock.now();
    final changes = ScheduleChangeNotificationService(
      store: ScheduleChangeNotificationStore(database: () async => db),
      now: () => now,
      show: (_) async {},
    );
    ingestion = ScheduleIngestionService(
      history: history,
      changes: changes,
      now: () => now,
    );
  });

  tearDown(() async => db.close());

  test('WorkerScheduleService refreshes stale emergency status on Android from /api/v1/snapshot', () async {
    final staleTime = now.subtract(const Duration(hours: 2)).millisecondsSinceEpoch;
    // Seed an older emergency status that is now stale (> 30 min old).
    await emergencyService.observe(
      EmergencyObservation(
        true,
        staleTime,
        confirmed: true,
        isPossible: true,
        noticeText: 'Можливі екстрені відключення у Київській області.',
      ),
      now: staleTime,
    );
    final before = await emergencyService.read();
    expect(before.active, isTrue);
    expect(before.isFreshAt(now.millisecondsSinceEpoch), isFalse);

    final freshObservedAt =
        now.subtract(const Duration(minutes: 2)).millisecondsSinceEpoch;
    final worker = WorkerScheduleService(
      ingestion: ingestion,
      emergencyStatus: emergencyService,
      request: (uri) async {
        if (uri.path.endsWith('snapshot')) {
          return {
            'snapshot': snapshotFixture(),
            'lastCheckedAt': freshObservedAt,
            'emergency': {
              'active': true,
              'observedAt': freshObservedAt,
              'changedAt': staleTime,
              'seenAt': freshObservedAt,
              'isPossible': true,
              'noticeText': 'Можливі екстрені відключення у Київській області.',
            },
          };
        }
        return {
          'journalId': 'journal-1',
          'publications': [snapshotFixture()],
          'gap': false,
          'reset': false,
          'oldestSequence': 1,
          'latestSequence': 1,
          'nextAfter': 1,
          'hasMore': false,
        };
      },
    );

    await worker.fetch();
    final after = await emergencyService.read();
    expect(after.active, isTrue);
    expect(after.isPossible, isTrue);
    expect(after.observedAt, freshObservedAt);
    expect(after.isFreshAt(now.millisecondsSinceEpoch), isTrue);
  });

  test('WorkerScheduleService clears active emergency when /api/v1/snapshot reports cancellation', () async {
    final earlier = now.subtract(const Duration(minutes: 10)).millisecondsSinceEpoch;
    await emergencyService.observe(
      EmergencyObservation(true, earlier, confirmed: true),
      now: earlier,
    );

    final freshObservedAt =
        now.subtract(const Duration(minutes: 1)).millisecondsSinceEpoch;
    final worker = WorkerScheduleService(
      ingestion: ingestion,
      emergencyStatus: emergencyService,
      request: (uri) async {
        if (uri.path.endsWith('snapshot')) {
          return {
            'snapshot': snapshotFixture(),
            'lastCheckedAt': freshObservedAt,
            'emergency': {
              'active': false,
              'observedAt': freshObservedAt,
              'changedAt': freshObservedAt,
              'seenAt': freshObservedAt,
              'isPossible': false,
              'noticeText': '',
            },
          };
        }
        return {
          'journalId': 'journal-1',
          'publications': [snapshotFixture()],
          'gap': false,
          'reset': false,
          'oldestSequence': 1,
          'latestSequence': 1,
          'nextAfter': 1,
          'hasMore': false,
        };
      },
    );

    await worker.fetch();
    final after = await emergencyService.read();
    expect(after.active, isFalse);
    expect(after.isFreshAt(now.millisecondsSinceEpoch), isTrue);
  });
}
