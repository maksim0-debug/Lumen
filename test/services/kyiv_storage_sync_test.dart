import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lumen/models/address_models.dart';
import 'package:lumen/models/dtek_region.dart';
import 'package:lumen/models/emergency_status.dart';
import 'package:lumen/models/schedule_change_event.dart';
import 'package:lumen/models/schedule_snapshot.dart';
import 'package:lumen/models/schedule_status.dart';
import 'package:lumen/services/address_storage_service.dart';
import 'package:lumen/services/background_service.dart';
import 'package:lumen/services/desktop_sync_service.dart';
import 'package:lumen/services/emergency_notification_service.dart';
import 'package:lumen/services/emergency_status_service.dart';
import 'package:lumen/services/history_service.dart';
import 'package:lumen/services/notification_service.dart';
import 'package:lumen/services/parser_service.dart';
import 'package:lumen/services/preferences_helper.dart';
import 'package:lumen/services/schedule_calculation_service.dart';
import 'package:lumen/services/schedule_change_notification_service.dart';
import 'package:lumen/services/schedule_change_notification_store.dart';
import 'package:lumen/services/schedule_clock.dart';
import 'package:lumen/services/schedule_day_store.dart';
import 'package:lumen/services/schedule_diff_formatter.dart';
import 'package:lumen/services/schedule_ingestion_service.dart';
import 'package:lumen/services/widget_service.dart';
import 'package:lumen/services/worker_schedule_service.dart';
import 'package:lumen/utils/app_formatters.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Future<Database> _openMemoryDb() async {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  final db = await openDatabase(
    inMemoryDatabasePath,
    singleInstance: false,
  );
  await db.execute('''
    CREATE TABLE schedule_history (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      group_key TEXT,
      target_date TEXT,
      schedule_code TEXT,
      dtek_updated_at TEXT
    )
  ''');
  await db.execute('''
    CREATE TABLE app_logs (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      timestamp TEXT,
      level TEXT,
      message TEXT
    )
  ''');
  await db.execute('''
    CREATE TABLE power_events (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      firebase_key TEXT UNIQUE,
      status TEXT NOT NULL,
      timestamp TEXT NOT NULL,
      device TEXT,
      synced_at TEXT,
      is_manual INTEGER DEFAULT 0
    )
  ''');
  await ScheduleChangeNotificationStore.createSchema(db);
  await ScheduleDayStore.createSchema(db);
  return db;
}

String _todayKey() => AppFormatters.formatDateKey(ScheduleClock.now());
String _tomorrowKey() =>
    AppFormatters.formatDateKey(ScheduleClock.day(ScheduleClock.now(), 1));

String _updatedAtForNow({int minuteOffset = 0}) {
  final t = ScheduleClock.now().add(Duration(minutes: minuteOffset));
  String p(int v) => v.toString().padLeft(2, '0');
  return '${p(t.day)}.${p(t.month)}.${t.year} ${p(t.hour)}:${p(t.minute)}:00';
}

DailySchedule _patternSchedule(String code) =>
    DailySchedule.fromEncodedString(code);

Map<String, FullSchedule> _kem60Schedules(String updatedAt) {
  final map = <String, FullSchedule>{};
  for (var major = 1; major <= 60; major++) {
    final code = (major.isEven ? '01' : '10') * 12;
    map['GPV$major.1'] = FullSchedule(
      today: _patternSchedule(code),
      tomorrow: DailySchedule.empty(),
      lastUpdatedSource: updatedAt,
    );
  }
  return map;
}

class _FakeNotifications extends Fake implements NotificationService {
  final List<({String group, bool cancelExisting})> calls = [];

  @override
  Future<void> init({bool requestPermissions = true}) async {}

  @override
  Future<void> scheduleNotificationsForToday(
    FullSchedule fullSchedule, {
    String? groupName,
    bool cancelExisting = true,
    bool rethrowOnError = false,
  }) async {
    calls.add((group: groupName ?? '', cancelExisting: cancelExisting));
  }
}

class _FakeChanges extends Fake implements ScheduleChangeNotificationService {
  @override
  Future<void> observeSchedules(
    Map<String, FullSchedule> schedules, {
    bool deliver = true,
  }) async {}

  @override
  Future<void> stageSnapshot(
    DatabaseExecutor txn,
    ScheduleSnapshot snapshot, {
    bool fromPush = false,
    ScheduleChangeEvent? trigger,
    bool alreadyDisplayed = false,
  }) async {}
}

class _FakeWidgets extends Fake implements WidgetService {
  @override
  Future<void> updateWidget(
    Map<String, FullSchedule> allSchedules, {
    Set<String> prioritizedGroups = const {},
    List<String> alerts = const [],
  }) async {}
}

class _FakeEmergencyNotifications extends EmergencyNotificationService {
  final List<EmergencyStatus> notified = [];

  _FakeEmergencyNotifications({required super.statusService});

  @override
  Future<void> notifyStatus(
    EmergencyStatus status, {
    bool rethrowOnError = false,
  }) async {
    notified.add(status);
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('AddressStorageService region migration and isolation', () {
    test(
        'migrates legacy saved_addresses preserving м. Київ as krem and isolates kem row',
        () async {
      final db = await _openMemoryDb();
      addTearDown(db.close);

      await db.execute('''
        CREATE TABLE saved_addresses (
          id TEXT PRIMARY KEY,
          city TEXT NOT NULL,
          street TEXT NOT NULL DEFAULT '',
          house TEXT NOT NULL DEFAULT '',
          label TEXT NOT NULL DEFAULT '',
          groups_json TEXT NOT NULL DEFAULT '[]',
          preferred_group TEXT NOT NULL DEFAULT 'GPV2.1',
          is_favorite INTEGER NOT NULL DEFAULT 0,
          notify_outages INTEGER NOT NULL DEFAULT 1,
          sort_order INTEGER NOT NULL DEFAULT 0,
          created_at INTEGER NOT NULL DEFAULT 0
        )
      ''');
      await db.insert('saved_addresses', {
        'id': 'legacy_kyiv',
        'city': 'м. Київ',
        'street': 'вул. Хрещатик',
        'house': '1',
        'label': 'Legacy',
        'groups_json': jsonEncode(['GPV2.1']),
        'preferred_group': 'GPV2.1',
        'is_favorite': 1,
        'notify_outages': 1,
        'sort_order': 0,
        'created_at': 1000,
      });

      final storage = AddressStorageService.forTesting(() async => db);
      final before = await storage.getAllAddresses();
      expect(before, hasLength(1));
      expect(before.single.region, DtekRegion.krem);
      expect(await storage.getActiveRegions(), {DtekRegion.krem});

      final kemAddress = await storage.saveAddress(const SavedAddress(
        id: 'kem_kyiv',
        region: DtekRegion.kem,
        city: 'м. Київ',
        street: 'вул. Хрещатик',
        house: '1',
        label: 'Kyiv City',
        groups: ['GPV18.1'],
        preferredGroup: 'GPV18.1',
      ));
      expect(kemAddress.id, 'kem_kyiv');
      expect(kemAddress.region, DtekRegion.kem);

      final all = await storage.getAllAddresses();
      expect(all, hasLength(2));
      expect(all.where((a) => a.region == DtekRegion.krem), hasLength(1));
      expect(all.where((a) => a.region == DtekRegion.kem), hasLength(1));
      expect(
        await storage.getActiveRegions(),
        {DtekRegion.krem, DtekRegion.kem},
      );

      final defaults = AddressStorageService.resolveCityDefaults(
        savedAddresses: [kemAddress],
        lastSelectedCity: 'м. Київ',
        lastSelectedRegion: DtekRegion.kem,
      );
      expect(defaults.initialCity, 'м. Київ');
      expect(defaults.initialRegion, DtekRegion.kem);
      expect(defaults.recentCities, ['м. Київ']);
      expect(defaults.recentEntries, [(region: DtekRegion.kem, city: 'м. Київ')]);
    });
  });

  group('HistoryService & ScheduleDayStore multi-region migration and bulk read',
      () {
    test('migrates legacy dtek_snapshot_state and isolates 60 KEM + KREM queues',
        () async {
      final db = await _openMemoryDb();
      addTearDown(db.close);

      await db.execute('''
        CREATE TABLE dtek_snapshot_state (
          id INTEGER PRIMARY KEY CHECK (id = 1),
          today_date TEXT NOT NULL,
          version INTEGER NOT NULL,
          fingerprint TEXT NOT NULL
        )
      ''');
      final today = _todayKey();
      final tomorrow = _tomorrowKey();
      final legacyUpdated = _updatedAtForNow(minuteOffset: -5);
      final kremUpdated = _updatedAtForNow(minuteOffset: -2);
      final kemUpdated = _updatedAtForNow(minuteOffset: -1);
      final legacyVer = ScheduleClock.parseVersion(legacyUpdated);
      await db.insert('dtek_snapshot_state', {
        'id': 1,
        'today_date': today,
        'version': legacyVer,
        'fingerprint': jsonEncode([today, tomorrow]),
      });

      final history = HistoryService.forTesting(db);
      // Verify legacy id=1 row migrated intact as region='krem' (rejects conflict at same version).
      await expectLater(
        history.persistSnapshot(
          schedules: {
            'GPV1.1': FullSchedule(
              today: _patternSchedule('0' * 24),
              tomorrow: DailySchedule.empty(),
              lastUpdatedSource: legacyUpdated,
            ),
          },
          todayDate: today,
          tomorrowDate: tomorrow,
          dtekUpdatedAt: legacyUpdated,
          region: DtekRegion.krem,
        ),
        throwsFormatException,
      );

      await history.persistSnapshot(
        schedules: {
          'GPV1.1': FullSchedule(
            today: _patternSchedule('0' * 24),
            tomorrow: DailySchedule.empty(),
            lastUpdatedSource: kremUpdated,
          ),
        },
        todayDate: today,
        tomorrowDate: tomorrow,
        dtekUpdatedAt: kremUpdated,
        region: DtekRegion.krem,
      );

      // Persist 60 KEM queues including GPV1.1 (must not collide with KREM GPV1.1).
      await history.persistSnapshot(
        schedules: _kem60Schedules(kemUpdated),
        todayDate: today,
        tomorrowDate: tomorrow,
        dtekUpdatedAt: kemUpdated,
        region: DtekRegion.kem,
      );

      final stateRows = await db.query('dtek_snapshot_state');
      expect(stateRows.map((r) => r['region']).toSet(), {'krem', 'kem'});

      final all = await history.getLastKnownSchedules();
      expect(all.length, 61);
      expect(all['GPV1.1']!.today.scheduleHash, '0' * 24);
      expect(all['kem:GPV1.1']!.today.scheduleHash, '10' * 12);
      expect(all['kem:GPV60.1']!.today.scheduleHash, '01' * 12);
      expect(
        all.keys.toList(),
        equals(all.keys.toList()..sort(compareGroupIds)),
      );

      final kemOnly =
          await history.getLastKnownSchedules(region: DtekRegion.kem);
      expect(kemOnly.length, 60);
      expect(kemOnly.keys.every((k) => k.startsWith('kem:')), isTrue);

      final kremOnly =
          await history.getLastKnownSchedules(region: DtekRegion.krem);
      expect(kremOnly.keys, ['GPV1.1']);

      // Round-trip export/import preserves kem:GPV18.1 (':' has no '_').
      final exported = await history.exportHistoryToJson();
      final decoded = jsonDecode(exported) as Map<String, dynamic>;
      expect(decoded.containsKey('history_v2_${today}_kem:GPV18.1'), isTrue);

      final db2 = await _openMemoryDb();
      addTearDown(db2.close);
      final history2 = HistoryService.forTesting(db2);
      await history2.importHistoryFromJson(exported);
      final importedKem =
          await history2.getVersionsForDate(DateTime.parse(today), 'kem:GPV18.1');
      expect(importedKem, isNotEmpty);
      expect(importedKem.single.hash, '01' * 12);
    });
  });

  group('ScheduleIngestionService & WorkerScheduleService v2 region support',
      () {
    test('migrates legacy local_work/cursor tables and archives 60-queue v2 page',
        () async {
      final db = await _openMemoryDb();
      addTearDown(db.close);

      await db.execute('''
        CREATE TABLE schedule_local_work (
          id INTEGER PRIMARY KEY CHECK(id=1),
          identity TEXT NOT NULL,
          revision INTEGER NOT NULL,
          processed INTEGER NOT NULL DEFAULT 0,
          claim_until INTEGER NOT NULL DEFAULT 0
        )
      ''');
      await db.insert('schedule_local_work', {
        'id': 1,
        'identity': 'legacy',
        'revision': 3,
        'processed': 3,
        'claim_until': 0,
      });
      await db.execute('''
        CREATE TABLE schedule_journal_cursor (
          endpoint TEXT PRIMARY KEY,
          journal_id TEXT NOT NULL,
          sequence INTEGER NOT NULL
        )
      ''');
      await db.insert('schedule_journal_cursor', {
        'endpoint': 'https://worker.example',
        'journal_id': 'j-krem',
        'sequence': 5,
      });

      final today = _todayKey();
      final tomorrow = _tomorrowKey();
      final updatedAt = _updatedAtForNow();
      final version = ScheduleClock.parseVersion(updatedAt);
      final nowMs = ScheduleClock.now().millisecondsSinceEpoch;
      final kemGroups = {
        for (var i = 1; i <= 60; i++)
          'GPV$i.1': [(i.isEven ? '01' : '10') * 12, '9' * 24],
      };
      final v2Snapshot = {
        'v': 2,
        'region': 'kem',
        'journalId': 'j-kem',
        'sequence': 1,
        'todayDate': today,
        'tomorrowDate': tomorrow,
        'sourceVersion': version,
        'sourceUpdatedAt': updatedAt,
        'alerts': <String>[],
        'groups': kemGroups,
      };
      final requestedUris = <Uri>[];
      final history = HistoryService.forTesting(db);
      final ingestion = ScheduleIngestionService(
        history: history,
        changes: _FakeChanges(),
      );
      final emergency = EmergencyStatusService.forTesting(() async => db);

      final worker = WorkerScheduleService(
        endpoint: Uri.parse('https://worker.example'),
        region: DtekRegion.kem,
        ingestion: ingestion,
        emergencyStatus: emergency,
        request: (uri) async {
          requestedUris.add(uri);
          if (uri.path == '/api/v1/snapshot') {
            return {
              'region': 'kem',
              'lastCheckedAt': nowMs,
              'snapshot': v2Snapshot,
              'emergency': {
                'active': true,
                'observedAt': nowMs,
                'isPossible': false,
                'noticeText': 'У Києві екстрені відключення',
              },
            };
          }
          return {
            'journalId': 'j-kem',
            'publications': [v2Snapshot],
            'nextAfter': 1,
            'hasMore': false,
            'gap': false,
            'reset': false,
            'oldestSequence': 1,
            'latestSequence': 1,
          };
        },
      );

      final schedules = await worker.fetch();
      expect(schedules.length, 60);
      expect(schedules.containsKey('kem:GPV60.1'), isTrue);
      expect(
        requestedUris.every((u) => u.queryParameters['region'] == 'kem'),
        isTrue,
      );

      final cursors = await db.query('schedule_journal_cursor');
      expect(cursors.length, 2);
      final kremCursor =
          cursors.singleWhere((r) => r['region'] == 'krem');
      final kemCursor = cursors.singleWhere((r) => r['region'] == 'kem');
      expect(kremCursor['sequence'], 5);
      expect(kemCursor['sequence'], 1);

      expect((await emergency.read(region: DtekRegion.kem)).active, isTrue);
      expect((await emergency.read(region: DtekRegion.krem)).active, isNull);

      final workRows = await db.query('schedule_local_work');
      expect(workRows.map((r) => r['region']).toSet(), {'krem', 'kem'});
    });
  });

  group('EmergencyStatusService migration and per-region isolation', () {
    test('migrates legacy id=1 table without claim columns and isolates kem',
        () async {
      final db = await _openMemoryDb();
      addTearDown(db.close);

      final nowMs = DateTime.now().millisecondsSinceEpoch;
      await db.execute('''
        CREATE TABLE emergency_status (
          id INTEGER PRIMARY KEY CHECK (id = 1),
          payload TEXT NOT NULL,
          notified_at INTEGER NOT NULL DEFAULT 0
        )
      ''');
      await db.insert('emergency_status', {
        'id': 1,
        'payload': jsonEncode(EmergencyStatus(
          active: false,
          observedAt: nowMs - 1000,
          changedAt: nowMs - 1000,
          seenAt: nowMs - 1000,
        ).toJson()),
        'notified_at': nowMs - 1000,
      });

      final service = EmergencyStatusService.forTesting(() async => db);
      expect((await service.read(region: DtekRegion.krem)).active, isFalse);

      final kem = await service.observe(
        EmergencyObservation(
          true,
          nowMs,
          region: DtekRegion.kem,
          confirmed: true,
          noticeText: 'Екстрені у Києві',
        ),
        now: nowMs,
      );
      expect(kem.region, DtekRegion.kem);
      expect(kem.active, isTrue);
      expect((await service.read(region: DtekRegion.krem)).active, isFalse);

      final acked = await service.acknowledge(kem);
      expect(acked, isTrue);
      final kremRow = (await db.query('emergency_status',
              where: 'region = ?', whereArgs: ['krem']))
          .single;
      final kemRow = (await db.query('emergency_status',
              where: 'region = ?', whereArgs: ['kem']))
          .single;
      expect(kremRow['notified_at'], nowMs - 1000);
      expect(kemRow['notified_at'], nowMs);
    });
  });

  group('Preferences, formatters, background, desktop sync and widget payload',
      () {
    test('PreferencesHelper keeps Oblast-only users on krem only', () async {
      SharedPreferences.setMockInitialValues({
        'notification_groups': ['GPV2.1', 'GPV3.2'],
      });
      final prefs = await SharedPreferences.getInstance();
      expect(PreferencesHelper.getActiveRegions(prefs), {DtekRegion.krem});

      await prefs.setStringList(
          'notification_groups', ['GPV2.1', 'kem:GPV18.1']);
      expect(
        PreferencesHelper.getActiveRegions(prefs),
        {DtekRegion.krem, DtekRegion.kem},
      );
    });

    test('diff formatter and clipboard summary show region when requested', () {
      final today = _todayKey();
      final schedule = _patternSchedule('11110000' * 3);
      final content = ScheduleDiffFormatter.format(
        currentSchedule: schedule,
        group: 'kem:GPV18.1',
        dayType: 'today',
        targetDate: today,
        published: true,
        includeGroup: true,
        includeRegion: true,
      );
      expect(content.title, contains('Київ · Група 18.1'));

      final defaultContent = ScheduleDiffFormatter.format(
        currentSchedule: schedule,
        group: 'kem:GPV18.1',
        dayType: 'today',
        targetDate: today,
        published: true,
        includeGroup: true,
      );
      expect(defaultContent.title, contains('(Група 18.1)'));
      expect(defaultContent.title, isNot(contains('Київ')));

      final summary = ScheduleCalculationService.formatScheduleClipboardSummary(
        group: 'kem:GPV18.1',
        outageInfoText: 'Час без світла: 12:00 (50%)',
        intervals: const [],
      );
      expect(summary, startsWith('Київ · Група 18.1'));
    });

    test('applyBackgroundSchedules scopes cancelExisting per region', () async {
      SharedPreferences.setMockInitialValues({
        'notification_groups': [
          'GPV2.1',
          'GPV2.2',
          'kem:GPV18.1',
          'kem:GPV18.2',
        ],
      });
      final db = await _openMemoryDb();
      addTearDown(db.close);
      final emergency = EmergencyStatusService.forTesting(() async => db);
      final notifications = _FakeNotifications();
      final sample = FullSchedule(
        today: _patternSchedule('0' * 24),
        tomorrow: DailySchedule.empty(),
        lastUpdatedSource: _updatedAtForNow(),
      );

      await applyBackgroundSchedules(
        {
          'GPV2.1': sample,
          'GPV2.2': sample,
          'kem:GPV18.1': sample,
          'kem:GPV18.2': sample,
        },
        changes: _FakeChanges(),
        notifications: notifications,
        widgets: _FakeWidgets(),
        emergencyStatus: emergency,
        emergencyNotifications:
            _FakeEmergencyNotifications(statusService: emergency),
      );
      expect(notifications.calls, [
        (group: 'GPV2.1', cancelExisting: true),
        (group: 'GPV2.2', cancelExisting: false),
        (group: 'kem:GPV18.1', cancelExisting: true),
        (group: 'kem:GPV18.2', cancelExisting: false),
      ]);
    });

    test('DesktopSyncService isolates CAPTCHA pause and routes kem query/limits',
        () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);

      Uri? lastRequestUri;
      int? lastBodyLength;
      server.listen((req) async {
        lastRequestUri = req.uri;
        final body = await req.fold<List<int>>([], (a, b) => a..addAll(b));
        lastBodyLength = body.length;
        final payload = jsonEncode({
          'status': 'success',
          'checkedGroups': 60,
          'errors': <String>[],
          'padding': 'x' * (120 * 1024), // > 64 KiB, < 256 KiB
        });
        req.response.statusCode = 200;
        req.response.write(payload);
        await req.response.close();
      });

      final fetchedRegions = <DtekRegion>[];
      final config = DesktopAdminConfig(
        adminKey: 'test-key-only',
        workerUrl: 'http://127.0.0.1:${server.port}',
      );
      final service = DesktopSyncService.forTesting(
        getActiveRegions: () async => {DtekRegion.krem, DtekRegion.kem},
        isRegionVerificationPaused: (r) => r == DtekRegion.kem,
        fetchRegion: (r) async {
          fetchedRegions.add(r);
          return const ParserFetchResult(
            {},
            '<html>ok</html>',
          );
        },
        loadConfig: () async => config,
      );
      addTearDown(service.dispose);

      await service.syncNow();
      expect(fetchedRegions, [DtekRegion.krem]);

      final kemHtml = 'a' * (3 * 1024 * 1024); // 3 MiB allowed for KEM, not KREM.
      await expectLater(
        service.pushToWorker(config, kemHtml, region: DtekRegion.krem),
        throwsFormatException,
      );
      await service.pushToWorker(config, kemHtml, region: DtekRegion.kem);
      expect(lastRequestUri?.queryParameters['region'], 'kem');
      expect(lastRequestUri?.queryParameters['source'], 'desktop_bridge');
      expect(lastBodyLength, 3 * 1024 * 1024);
    });

    test('WidgetService builds v2 payload <= 65536 bytes with monotonic watermarks',
        () {
      final kremTime = _updatedAtForNow(minuteOffset: -5);
      final kemTime = _updatedAtForNow(minuteOffset: -1);
      final schedules = <String, FullSchedule>{
        'GPV2.1': FullSchedule(
          today: _patternSchedule('0' * 24),
          tomorrow: DailySchedule.empty(),
          lastUpdatedSource: kremTime,
        ),
        'GPV1.1': FullSchedule(
          today: _patternSchedule('1' * 24),
          tomorrow: DailySchedule.empty(),
          lastUpdatedSource: 'Немає (Offline/Cache)',
        ),
        for (final entry in _kem60Schedules(kemTime).entries)
          qualifyGroup(DtekRegion.kem, entry.key): entry.value,
      };

      final raw = WidgetService.buildSnapshotPayload(
        schedules,
        prioritizedGroups: {'kem:GPV18.1'},
        alerts: ['GPV2.1', 'kem:GPV18.1'],
      );
      expect(utf8.encode(raw).length, lessThanOrEqualTo(65536));
      final json = jsonDecode(raw) as Map<String, dynamic>;
      expect(json['v'], 2);
      expect(json['sourceVersion'], ScheduleClock.parseVersion(kemTime));
      expect(json['regionWatermarks']['krem'],
          ScheduleClock.parseVersion(kremTime));
      expect(
          json['regionWatermarks']['kem'], ScheduleClock.parseVersion(kemTime));
      expect(json['alerts'], ['GPV2.1', 'kem:GPV18.1']);
      expect((json['groups'] as Map).containsKey('GPV2.1'), isTrue);
      expect((json['groups'] as Map).containsKey('kem:GPV18.1'), isTrue);
    });
  });
}
