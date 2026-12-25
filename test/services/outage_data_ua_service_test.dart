import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lumen/models/dtek_region.dart';
import 'package:lumen/models/emergency_status.dart';
import 'package:lumen/models/kyiv_oblast_raion.dart';
import 'package:lumen/models/schedule_status.dart';
import 'package:lumen/services/background_service.dart';
import 'package:lumen/services/emergency_status_service.dart';
import 'package:lumen/services/history_service.dart';
import 'package:lumen/services/outage_data_ua_service.dart';
import 'package:lumen/services/parser_service.dart';
import 'package:lumen/services/schedule_change_notification_service.dart';
import 'package:lumen/services/schedule_change_notification_store.dart';
import 'package:lumen/services/schedule_clock.dart';
import 'package:lumen/services/schedule_ingestion_service.dart';
import 'package:lumen/services/schedule_sync_service.dart';
import 'package:lumen/services/worker_schedule_service.dart';
import 'package:lumen/utils/app_formatters.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:timezone/timezone.dart' as tz;

class _FailingParser extends ParserService {
  final Object errorToThrow;
  final bool verificationRequiredFlag;

  _FailingParser(this.errorToThrow, {this.verificationRequiredFlag = false})
      : super.forTesting(windows: true);

  @override
  bool get isVerificationRequired => verificationRequiredFlag;

  @override
  Future<Map<String, FullSchedule>> fetchAllSchedules() async {
    throw errorToThrow;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Database db;
  late HistoryService history;
  late ScheduleIngestionService ingestion;
  late EmergencyStatusService emergencyService;
  late DateTime now;

  Map<String, String> makeHours(String status) => {
        for (var h = 1; h <= 24; h++) '$h': status,
      };

  int kyivMidnightEpoch(DateTime dt, {int dayOffset = 0}) {
    final kyiv = tz.TZDateTime.from(dt, ScheduleClock.location);
    final midnight = tz.TZDateTime(
      ScheduleClock.location,
      kyiv.year,
      kyiv.month,
      kyiv.day + dayOffset,
    );
    return midnight.millisecondsSinceEpoch ~/ 1000;
  }

  String formatSourceUpdate(DateTime dt) {
    final k = ScheduleClock.from(dt);
    return '${k.day.toString().padLeft(2, '0')}.'
        '${k.month.toString().padLeft(2, '0')}.${k.year} '
        '${k.hour.toString().padLeft(2, '0')}:${k.minute.toString().padLeft(2, '0')}';
  }

  Map<String, Object?> makeOutagePayload({
    DtekRegion region = DtekRegion.krem,
    int dayOffset = 0,
    String status = 'no',
    String? tomorrowStatus,
    bool ok = true,
    Object? attention = const {
      'text': 'Ми проводимо технічні роботи, деякі сервіси тимчасово недоступні.'
    },
    int kemGroupCount = 60,
    DateTime? lastUpdatedAt,
    DateTime? factUpdatedAt,
  }) {
    final todayEpoch = kyivMidnightEpoch(now, dayOffset: dayOffset);
    final groups = region == DtekRegion.krem
        ? DtekRegionConfig.kremStaticGroups
        : [for (var i = 1; i <= kemGroupCount; i++) 'GPV$i.1'];
    final data = <String, Object?>{
      '$todayEpoch': {for (final g in groups) g: makeHours(status)},
    };
    if (tomorrowStatus != null) {
      final tomorrowEpoch = kyivMidnightEpoch(now, dayOffset: dayOffset + 1);
      data['$tomorrowEpoch'] = {
        for (final g in groups) g: makeHours(tomorrowStatus)
      };
    }
    return {
      'regionId': DtekRegionConfig.forRegion(region).outageDataUaRegionId,
      'lastUpdated': (lastUpdatedAt ?? now.subtract(const Duration(minutes: 2)))
          .toUtc()
          .toIso8601String(),
      'lastUpdateStatus': {
        'status': ok ? 'parsed' : 'error',
        'ok': ok,
        'code': ok ? 200 : 503,
      },
      'attention': attention,
      'fact': {
        'today': todayEpoch,
        'update': formatSourceUpdate(
            factUpdatedAt ?? now.subtract(const Duration(minutes: 5))),
        'data': data,
      },
    };
  }

  Map<String, Object?> makeWorkerSnapshot({
    int sequence = 1,
    String journalId = 'journal-opt-1',
  }) {
    final update = formatSourceUpdate(now.subtract(const Duration(minutes: 3)));
    return {
      'v': 1,
      'journalId': journalId,
      'sequence': sequence,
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

  group('OutageDataUaService parsing and mirror resilience', () {
    test('fetches KREM JSON, persists all 12 groups, and marks tech-works attention unconfirmed', () async {
      final service = OutageDataUaService(
        region: DtekRegion.krem,
        history: history,
        emergencyStatus: emergencyService,
        now: () => now,
        request: (_) async => makeOutagePayload(
          region: DtekRegion.krem,
          status: 'no',
          tomorrowStatus: 'first',
        ),
      );

      final parsed = OutageDataUaService.parsePayload(
        makeOutagePayload(region: DtekRegion.krem),
        region: DtekRegion.krem,
        now: now,
      );
      expect(parsed.emergency!.active, isFalse);
      expect(parsed.emergency!.confirmed, isFalse);

      final schedules = await service.fetch();
      expect(schedules.length, 12);
      expect(schedules['GPV2.1']!.today.scheduleHash, '1' * 24);
      expect(schedules['GPV2.1']!.tomorrow.scheduleHash, '2' * 24);

      final status = await emergencyService.read(region: DtekRegion.krem);
      expect(status.active, isFalse);
    });

    test('clamps emergency.observedAt to lastUpdated and omits stale emergency while keeping valid schedule', () {
      final parsed = OutageDataUaService.parsePayload(
        makeOutagePayload(
          region: DtekRegion.krem,
          lastUpdatedAt: now.subtract(const Duration(hours: 2, minutes: 30)),
          attention: const {
            'text': 'За наказом НЕК Укренерго введені екстрені відключення електроенергії.'
          },
        ),
        region: DtekRegion.krem,
        now: now,
      );

      expect(parsed.snapshot.schedules.length, 12);
      expect(parsed.emergency, isNull);
    });

    test('mirror tech-works banner NEVER cancels a fresh active emergency from Worker/FCM', () async {
      final activeAt = now.subtract(const Duration(minutes: 4)).millisecondsSinceEpoch;
      await emergencyService.observe(
        EmergencyObservation(
          true,
          activeAt,
          region: DtekRegion.krem,
          confirmed: true,
          isPossible: false,
          noticeText: 'Екстрені відключення з головної сторінки ДТЕК',
          scope: EmergencyScope.global,
        ),
        now: activeAt,
      );

      final service = OutageDataUaService(
        region: DtekRegion.krem,
        history: history,
        emergencyStatus: emergencyService,
        now: () => now,
        request: (_) async => makeOutagePayload(
          region: DtekRegion.krem,
          lastUpdatedAt: now.subtract(const Duration(minutes: 1)),
          attention: const {
            'text': 'Ми проводимо технічні роботи, деякі сервіси тимчасово недоступні.'
          },
        ),
      );

      await service.fetch();
      final status = await emergencyService.read(region: DtekRegion.krem);
      expect(status.active, isTrue);
      expect(status.scope, EmergencyScope.global);
    });

    test('fetches KEM JSON with 60 dynamic groups and records global emergency', () async {
      final service = OutageDataUaService(
        region: DtekRegion.kem,
        history: history,
        emergencyStatus: emergencyService,
        now: () => now,
        request: (_) async => makeOutagePayload(
          region: DtekRegion.kem,
          status: 'second',
          attention: const {
            'text':
                'За наказом НЕК Укренерго введені екстрені відключення електроенергії.\nГрафіки відключень при цьому не діють.'
          },
        ),
      );

      final schedules = await service.fetch();
      expect(schedules.length, 60);
      expect(schedules['kem:GPV60.1']!.today.scheduleHash, '3' * 24);

      final status = await emergencyService.read(region: DtekRegion.kem);
      expect(status.active, isTrue);
      expect(status.isPossible, isFalse);
      expect(status.scope, EmergencyScope.global);
    });

    test('extracts Kyiv Oblast raions from outage-data-ua attention.text', () async {
      final service = OutageDataUaService(
        region: DtekRegion.krem,
        history: history,
        emergencyStatus: emergencyService,
        now: () => now,
        request: (_) async => makeOutagePayload(
          region: DtekRegion.krem,
          attention: const {
            'text':
                'У Бучанському та Броварському районах застосовано аварійні відключення.'
          },
        ),
      );

      await service.fetch();
      final status = await emergencyService.read(region: DtekRegion.krem);
      expect(status.active, isTrue);
      expect(status.scope, EmergencyScope.raions);
      expect(
        status.affectedRaions,
        equals({KyivOblastRaion.brovary, KyivOblastRaion.bucha}),
      );
    });

    test('watermark rejection of older mirror snapshot retains newer SQLite state without retrying mirror #2', () async {
      // Seed a newer snapshot (e.g. from FCM push 2 min ago).
      final newerUpdate = formatSourceUpdate(now.subtract(const Duration(minutes: 2)));
      final todayStr = AppFormatters.formatDateKey(ScheduleClock.from(now));
      final tomorrowStr = AppFormatters.formatDateKey(ScheduleClock.day(now, 1));
      await history.persistSnapshot(
        schedules: {
          for (final g in DtekRegionConfig.kremStaticGroups)
            g: FullSchedule(
              today: DailySchedule(List.filled(24, LightStatus.on)),
              tomorrow: DailySchedule.empty(),
              lastUpdatedSource: newerUpdate,
            ),
        },
        todayDate: todayStr,
        tomorrowDate: tomorrowStr,
        dtekUpdatedAt: newerUpdate,
        region: DtekRegion.krem,
      );

      var mirrorCalls = 0;
      final service = OutageDataUaService(
        region: DtekRegion.krem,
        history: history,
        emergencyStatus: emergencyService,
        now: () => now,
        request: (_) async {
          mirrorCalls++;
          // Mirror still serves an older version (10 min ago).
          return makeOutagePayload(
            region: DtekRegion.krem,
            status: 'no',
            factUpdatedAt: now.subtract(const Duration(minutes: 10)),
            lastUpdatedAt: now.subtract(const Duration(minutes: 1)),
            attention: const {
              'text': 'За наказом НЕК Укренерго введені екстрені відключення електроенергії.'
            },
          );
        },
      );

      final result = await service.fetch();
      // Must NOT retry mirror #2 or throw to Tier 3 WebView!
      expect(mirrorCalls, 1);
      // Newer local SQLite schedule (all 'on') is retained.
      expect(result['GPV2.1']!.today.scheduleHash, '0' * 24);
      // Emergency observation was still processed independently of watermark rejection.
      final status = await emergencyService.read(region: DtekRegion.krem);
      expect(status.active, isTrue);
    });

    test('falls back to clean mirror on ok: false, and short-circuits same-host transport errors', () async {
      final requested = <Uri>[];
      final service = OutageDataUaService(
        region: DtekRegion.krem,
        history: history,
        emergencyStatus: emergencyService,
        now: () => now,
        request: (uri) async {
          requested.add(uri);
          if (uri.toString().contains('uapowerguardkit')) {
            return makeOutagePayload(region: DtekRegion.krem, ok: false);
          }
          return makeOutagePayload(region: DtekRegion.krem, status: 'first');
        },
      );

      final schedules = await service.fetch();
      expect(requested.length, 2);
      expect(requested[0].toString(), contains('uapowerguardkit/outage-data-ua'));
      expect(requested[1].toString(), contains('osinniy/outage-data-ua-clean'));
      expect(schedules['GPV1.1']!.today.scheduleHash, '2' * 24);

      // Same-host SocketException MUST short-circuit without waiting a second timeout.
      var transportAttempts = 0;
      final offlineService = OutageDataUaService(
        region: DtekRegion.krem,
        history: history,
        emergencyStatus: emergencyService,
        now: () => now,
        request: (_) async {
          transportAttempts++;
          throw const SocketException('Network unreachable');
        },
      );
      await expectLater(offlineService.fetch(), throwsA(isA<SocketException>()));
      expect(transportAttempts, 1);
    });

    test('rejects wrong regionId, stale calendar day, and invalid/future/ancient lastUpdated', () {
      expect(
        () => OutageDataUaService.parsePayload(
          makeOutagePayload(region: DtekRegion.kem),
          region: DtekRegion.krem,
          now: now,
        ),
        throwsFormatException,
      );
      expect(
        () => OutageDataUaService.parsePayload(
          makeOutagePayload(region: DtekRegion.krem, dayOffset: -1),
          region: DtekRegion.krem,
          now: now,
        ),
        throwsFormatException,
      );
      expect(
        () => OutageDataUaService.parsePayload(
          makeOutagePayload(
            region: DtekRegion.krem,
            lastUpdatedAt: now.add(const Duration(minutes: 20)),
          ),
          region: DtekRegion.krem,
          now: now,
        ),
        throwsFormatException,
      );
      expect(
        () => OutageDataUaService.parsePayload(
          makeOutagePayload(
            region: DtekRegion.krem,
            lastUpdatedAt: now.subtract(const Duration(hours: 48)),
          ),
          region: DtekRegion.krem,
          now: now,
        ),
        throwsFormatException,
      );
    });
  });

  group('Battery optimization & 3-tier fallback cascades', () {
    test('WorkerScheduleService skips redundant /api/v1/publications when cursor matches latest snapshot', () async {
      var publicationsRequests = 0;
      var currentSequence = 1;
      final worker = WorkerScheduleService(
        ingestion: ingestion,
        emergencyStatus: emergencyService,
        request: (uri) async {
          if (uri.path.endsWith('snapshot')) {
            return {
              'snapshot': makeWorkerSnapshot(sequence: currentSequence),
              'lastCheckedAt': now.millisecondsSinceEpoch,
            };
          }
          publicationsRequests++;
          return {
            'journalId': 'journal-opt-1',
            'publications': [makeWorkerSnapshot(sequence: currentSequence)],
            'gap': false,
            'reset': false,
            'oldestSequence': 1,
            'latestSequence': currentSequence,
            'nextAfter': currentSequence,
            'hasMore': false,
          };
        },
      );

      // First fetch initializes cursor -> 1 publications request.
      await worker.fetch();
      expect(publicationsRequests, 1);

      // Second fetch sees unchanged (journalId, sequence) -> 0 extra requests!
      await worker.fetch();
      expect(publicationsRequests, 1);

      // Third fetch with newer sequence -> fetches publications again!
      currentSequence = 2;
      await worker.fetch();
      expect(publicationsRequests, 2);
    });

    test('Android background cascade stops at Tier 1 or Tier 2 without waking direct WebView parser', () async {
      final dummy = {
        'GPV2.1': FullSchedule(
          today: DailySchedule(List.filled(24, LightStatus.on)),
          tomorrow: DailySchedule.empty(),
        ),
      };

      var tier1 = 0;
      var tier2 = 0;
      var tier3 = 0;
      var emergencyChecks = 0;

      // Tier 1 succeeds -> Tier 2 & Tier 3 untouched.
      final res1 = await fetchBackgroundSchedules(
        resolveActiveRegions: () async => {DtekRegion.krem},
        fetchWorker: (_) async {
          tier1++;
          return dummy;
        },
        fetchOutageDataUa: (_) async {
          tier2++;
          return dummy;
        },
        fetchDirect: (_) async {
          tier3++;
          return dummy;
        },
        deliverFreshEmergency: (_) async => emergencyChecks++,
      );
      expect(res1.keys, contains('GPV2.1'));
      expect(tier1, 1);
      expect(tier2, 0);
      expect(tier3, 0);

      // Tier 1 fails, Tier 2 succeeds with non-empty schedules -> Tier 3 (WebView)
      // NEVER wakes up, and no redundant emergency check runs before applyBackgroundSchedules.
      final res2 = await fetchBackgroundSchedules(
        resolveActiveRegions: () async => {DtekRegion.krem},
        fetchWorker: (_) async => throw Exception('Worker 503'),
        fetchOutageDataUa: (_) async {
          tier2++;
          return dummy;
        },
        fetchDirect: (_) async {
          tier3++;
          return dummy;
        },
        deliverFreshEmergency: (_) async => emergencyChecks++,
      );
      expect(res2.keys, contains('GPV2.1'));
      expect(tier2, 1);
      expect(tier3, 0);
      expect(emergencyChecks, 0);

      // Both Tier 1 & Tier 2 fail -> Tier 3 runs as emergency last resort.
      final res3 = await fetchBackgroundSchedules(
        resolveActiveRegions: () async => {DtekRegion.krem},
        fetchWorker: (_) async => throw Exception('Worker down'),
        fetchOutageDataUa: (_) async => throw Exception('GitHub down'),
        fetchDirect: (_) async {
          tier3++;
          return dummy;
        },
        deliverFreshEmergency: (_) async => emergencyChecks++,
      );
      expect(res3.keys, contains('GPV2.1'));
      expect(tier3, 1);
      expect(emergencyChecks, 1);
    });

    test('Desktop ScheduleSyncService silently falls back to Worker -> outage-data-ua on CAPTCHA', () async {
      final dummy = {
        'GPV2.1': FullSchedule(
          today: DailySchedule(List.filled(24, LightStatus.off)),
          tomorrow: DailySchedule.empty(),
        ),
      };
      var workerCalled = 0;
      var mirrorCalled = 0;

      final sync = ScheduleSyncService(
        parser: _FailingParser(
          const DtekVerificationRequiredException(),
          verificationRequiredFlag: true,
        ),
        historyService: history,
        workerFetch: (_) async {
          workerCalled++;
          throw Exception('Worker offline');
        },
        outageDataUaFetch: (_) async {
          mirrorCalled++;
          return dummy;
        },
      );

      final result = await sync.syncSchedules(force: true);
      expect(result.isSuccess, isTrue);
      expect(result.schedules!['GPV2.1']!.today.scheduleHash, '1' * 24);
      expect(workerCalled, 1);
      expect(mirrorCalled, 1);
    });
  });
}
