import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:lumen/models/emergency_status.dart';
import 'package:lumen/services/emergency_status_service.dart';
import 'package:lumen/services/emergency_notification_service.dart';
import 'package:lumen/services/parser_service.dart';
import 'package:lumen/services/schedule_clock.dart';
import 'package:lumen/services/desktop_sync_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Database db;
  late EmergencyStatusService service;
  late int now;
  setUp(() async {
    sqfliteFfiInit();
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath,
        options: OpenDatabaseOptions(singleInstance: false));
    service = EmergencyStatusService.forTesting(() async => db);
    now = DateTime.now().millisecondsSinceEpoch;
  });
  tearDown(() async => db.close());

  test(
      'fresh source switches global to local and immediately hides for stabilization or absent notice',
      () async {
    final parser = ParserService();
    final cases = jsonDecode(File('test/fixtures/emergency_status_cases.json')
        .readAsStringSync()) as List;
    var observedAt = now - 100;
    for (final name in [
      'full standard screenshot',
      'district emergency from screenshot',
      'stabilization from screenshot',
      'full standard screenshot',
      'complete schedule page without notice'
    ]) {
      final example = cases
          .cast<Map<String, dynamic>>()
          .singleWhere((item) => item['name'] == name);
      final result = await parser.parseFetchedPage('null',
          originalHtml: example['html'] as String,
          emergencyService: service,
          observedAt: observedAt++);
      final state =
          await EmergencyStatusService.forTesting(() async => db).read();
      expect(state.active, example['active']);
      expect(state.cancellationSince, null);
      expect(state.isFreshAt(now), true);
      expect(state.noticeText, result.emergency!.noticeText);
      expect(state.isPossible, example['possible'] ?? false);
    }
  });

  test(
      'legacy cache loads and new metadata survives persistence without exporting HTML markup',
      () async {
    final old = {
      'active': true,
      'observedAt': now,
      'changedAt': now,
      'seenAt': now
    };
    expect(EmergencyStatus.fromJson(old).noticeText, '');
    expect(EmergencyStatus.fromJson(old).isPossible, false);
    const notice = 'Аварійні відключення.\n\nТекст </script> з сайту.';
    final result = await ParserService().parseFetchedPage('null',
        originalHtml:
            "<div id='modal-attention'><p>Аварійні відключення.</p><p>Текст &lt;/script&gt; з сайту.</p></div>",
        observedAt: now,
        emergencyService: service);
    expect(result.emergency!.noticeText, notice);
    expect(result.html, contains(r'\u003c/script>'));
    expect(RegExp('</script>').allMatches(result.html!).length, 1);
    final restored =
        await EmergencyStatusService.forTesting(() async => db).read();
    expect(restored.noticeText, notice);
    expect(restored.isPossible, true);
    expect(restored.changedAt, now);
  });

  test(
      'schema migration is shared by concurrent reads and cached per connection',
      () async {
    await db.execute('CREATE TABLE emergency_status ('
        'id INTEGER PRIMARY KEY, payload TEXT NOT NULL, '
        'notified_at INTEGER NOT NULL DEFAULT 0)');
    final tracked = _TrackingDatabase(db);
    final repository = EmergencyStatusService.forTesting(() async => tracked);
    await Future.wait(List.generate(8, (_) => repository.read()));
    await repository.read();
    expect(tracked.transactions, 1);
    final columns = (await db.rawQuery('PRAGMA table_info(emergency_status)'))
        .map((column) => column['name']);
    expect(columns, containsAll(['claim_version', 'claim_until']));
  });

  test('schema initialization retries after a failed migration', () async {
    final tracked = _TrackingDatabase(db)..failNextTransaction = true;
    final repository = EmergencyStatusService.forTesting(() async => tracked);
    await repository.read();
    expect(
        await db.rawQuery(
            "SELECT name FROM sqlite_master WHERE name = 'emergency_status'"),
        isEmpty);
    await repository.read();
    await repository.read();
    expect(tracked.transactions, 2);
    expect(
        await db.rawQuery(
            "SELECT name FROM sqlite_master WHERE name = 'emergency_status'"),
        hasLength(1));
  });

  test('replacement database is migrated even after a previous successful read',
      () async {
    final replacement = await databaseFactoryFfi.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(singleInstance: false));
    addTearDown(replacement.close);
    final first = _TrackingDatabase(db);
    final second = _TrackingDatabase(replacement);
    Database current = first;
    final repository = EmergencyStatusService.forTesting(() async => current);
    await repository.read();
    current = second;
    await repository.read();
    await repository.read();
    expect(first.transactions, 1);
    expect(second.transactions, 1);
    expect(await replacement.rawQuery('PRAGMA table_info(emergency_status)'),
        hasLength(5));
  });

  test(
      'delivery lease does not block writes and the newer status replaces the displayed message',
      () async {
    final active =
        await service.observe(EmergencyObservation(true, now - 1000));
    final shown = <bool>[];
    final notifications = EmergencyNotificationService(
        statusService: service,
        enabled: () async => true,
        show: (value) async {
          shown.add(value);
          if (value) {
            // This would deadlock if delivery held the SQLite transaction open.
            await service
                .observe(EmergencyObservation(false, now, confirmed: true));
          }
        });
    await notifications
        .notifyStatus(active)
        .timeout(const Duration(seconds: 2));
    expect(shown, [true, false]);
    final state = await service.read();
    expect(
        await service.deliverNotification(state, () async => fail('Duplicate')),
        false);
  });

  test('inactive baseline stays silent and an abandoned delivery lease expires',
      () async {
    final inactive =
        await service.observe(EmergencyObservation(false, now - 1000));
    expect(
        await service.deliverNotification(
            inactive, () async => fail('Baseline')),
        false);
    final active = await service.observe(EmergencyObservation(true, now));
    await db.update(
        'emergency_status', {'claim_version': now, 'claim_until': now + 30000});
    expect(
        await service.deliverNotification(
            active, () async => fail('Lease in use')),
        false);
    await db.update('emergency_status', {'claim_until': now - 1});
    expect(await service.deliverNotification(active, () async {}), true);
  });

  test(
      'runtime fact and HTML are decoded from one capture, including platform encoding',
      () {
    final capture = {
      'fact': {
        'data': {'runtime': true}
      },
      'html': '<script>DisconSchedule.fact=null;</script>'
    };
    for (final value in [
      capture,
      jsonEncode(capture),
      jsonEncode(jsonEncode(capture))
    ]) {
      final decoded = ParserService.decodeRuntimeCapture(value);
      expect(jsonDecode(decoded.json), capture['fact']);
      expect(decoded.html, capture['html']);
    }
    expect(() => ParserService.decodeRuntimeCapture('null'),
        throwsFormatException);
  });

  test(
      'schedule fallback retains status-only observation without duplicating metadata',
      () {
    final earlier =
        ParserFetchResult({}, null, emergency: EmergencyObservation(true, now));
    const schedule =
        ParserFetchResult({}, '<script>DisconSchedule.fact={};</script>');
    final merged = schedule.retainEmergencyFrom(earlier);
    expect(merged.emergency!.observedAt, now);
    expect(merged.html, contains('DisconSchedule.fact={}'));
    expect(RegExp('lumen-emergency').allMatches(merged.html!).length, 1);
    expect(identical(merged.retainEmergencyFrom(earlier), merged), true);
    final cachedRetry =
        const ParserFetchResult({}, '<script>DisconSchedule.fact={};</script>')
            .retainEmergencyFrom(ParserFetchResult({}, null,
                emergency: EmergencyObservation(false, now - 1000)));
    final latest = cachedRetry.retainEmergencyFrom(earlier);
    expect(latest.emergency!.active, true);
    expect(latest.emergency!.observedAt, now);
    expect(RegExp('lumen-emergency').allMatches(latest.html!).length, 1);
    expect(latest.html, isNot(contains('"active":false')));
  });

  Map<String, dynamic> push(bool active, int observedAt) => {
        'group': 'EMERGENCY',
        'type': 'emergency_alert',
        'isEmergency': '$active',
        'observedAt': '$observedAt',
        'expiresAt':
            '${observedAt + EmergencyObservation.maxAge.inMilliseconds}',
      };

  test('push normalization preserves native and string boolean states', () {
    for (final active in [true, false]) {
      for (final value in [active, '$active']) {
        final parsed = EmergencyPush.parse(
            {...push(active, now), 'isEmergency': value}, now);
        expect(parsed, isNotNull);
        expect(parsed!.observation.active, active);
        expect(parsed.observation.confirmed, true);
      }
    }
    for (final invalid in [null, 0, 1, 'TRUE', 'False', ' true ', [], {}]) {
      expect(
          EmergencyPush.parse(
              {...push(true, now), 'isEmergency': invalid}, now),
          null);
    }
  });

  test('local emergency push carries classification and original notice', () {
    for (final possible in [true, 'true']) {
      final parsed = EmergencyPush.parse({
        ...push(true, now),
        'isPossible': possible,
        'noticeText': 'Аварійні відключення у Бучанському районі.'
      }, now)!;
      expect(parsed.observation.isPossible, true);
      expect(parsed.observation.noticeText,
          'Аварійні відключення у Бучанському районі.');
    }
    for (final invalid in [1, 'TRUE', [], {}]) {
      expect(
          EmergencyPush.parse({...push(true, now), 'isPossible': invalid}, now),
          null);
    }
  });

  test(
      'unknown, active, cancellation confirmation, reactivation and stale order',
      () async {
    expect((await service.read()).active, null);
    var state =
        await service.observe(EmergencyObservation(true, now), now: now);
    expect(state.active, true);
    state = await service.observe(EmergencyObservation(false, now + 1000),
        now: now + 1000);
    expect(state.active, true);
    expect(state.cancellationSince, now + 1000);
    state = await service.observe(EmergencyObservation(false, now + 5000),
        now: now + 5000);
    expect(state.active, true);
    state = await service.observe(EmergencyObservation(false, now + 31000),
        now: now + 31000);
    expect(state.active, false);
    expect(state.changedAt, now + 31000);
    state = await service.observe(EmergencyObservation(true, now + 30000),
        now: now + 32000);
    expect(state.active, false,
        reason: 'Late earlier observation cannot revert cancellation');
    state = await service.observe(EmergencyObservation(true, now + 32000),
        now: now + 32000);
    expect(state.active, true);
    expect(state.cancellationSince, null);
    expect(state.isFreshAt(now + 32 * 60000), false);
    expect(state.active, true, reason: 'Staleness is not a cancellation');
  });

  test('confirmation expires; active refresh clears a cancellation candidate',
      () {
    final active =
        const EmergencyStatus().accept(EmergencyObservation(true, now), now);
    final candidate =
        active.accept(EmergencyObservation(false, now + 1000), now + 1000);
    final refreshed =
        candidate.accept(EmergencyObservation(true, now + 2000), now + 2000);
    expect(refreshed.cancellationSince, null);
    expect(refreshed.changedAt, now);
    final late = candidate.accept(
        EmergencyObservation(false, now + 21 * 60000), now + 21 * 60000);
    expect(late.active, true);
    expect(late.cancellationSince, now + 21 * 60000);
  });

  test(
      'worker confirmation can confirm a local cancellation candidate at the same capture time',
      () async {
    await service.observe(EmergencyObservation(true, now - 1000));
    final pending = await service.observe(EmergencyObservation(false, now));
    expect(pending.active, true);
    final confirmed = await service
        .observe(EmergencyObservation(false, now, confirmed: true));
    expect(confirmed.active, false);
    expect(confirmed.cancellationSince, null);
    expect(confirmed.changedAt, now);
  });

  test(
      'old/future observations do not replace persisted state; independent readers agree',
      () async {
    await service.observe(EmergencyObservation(true, now));
    for (final time in [now - 16 * 60000, now + 61000]) {
      await service.observe(EmergencyObservation(false, time));
    }
    final another = EmergencyStatusService.forTesting(() async => db);
    expect((await another.read()).active, true);
    await another
        .observe(EmergencyObservation(false, now + 1, confirmed: true));
    expect((await service.read()).active, false);
  });

  test('SQLite serializes competing observations and notification claims',
      () async {
    await Future.wait(List.generate(
        8,
        (i) => service.observe(
            EmergencyObservation(i.isEven, now + i, confirmed: true))));
    final state = await service.read();
    expect(state.seenAt, now + 7);
    expect(state.active, false);
    var shown = 0;
    final claims = await Future.wait(List.generate(
        8,
        (_) => service.deliverNotification(state, () async {
              shown++;
            })));
    expect(shown, 1);
    expect(claims.where((accepted) => accepted).length, 1);
  });

  test(
      'failed notification remains retryable and superseded status cannot display',
      () async {
    final active = await service.observe(EmergencyObservation(true, now));
    await expectLater(
        service.deliverNotification(active, () async {
          throw StateError('platform unavailable');
        }),
        throwsStateError);
    expect(await service.deliverNotification(active, () async {}), true);
    await service
        .observe(EmergencyObservation(false, now + 1, confirmed: true));
    expect(
        await service.deliverNotification(active, () async {
          fail('A superseded status must not display');
        }),
        false);
  });

  test('pushes honor settings, expiry, ordering, duplicates, and midnight',
      () async {
    var enabled = false;
    final shown = <bool>[];
    final notifications = EmergencyNotificationService(
        statusService: service,
        enabled: () async => enabled,
        show: (active) async => shown.add(active));
    expect(await notifications.handlePush(push(true, now - 100)), true);
    expect((await service.read()).active, true);
    expect(shown, isEmpty);
    enabled = true;
    await notifications.handlePush(push(true, now - 100));
    await notifications.handlePush(push(true, now - 100));
    expect(shown, [true]);
    await notifications.handlePush(push(false, now - 200));
    expect((await service.read()).active, true);
    await notifications.handlePush(push(false, now - 50));
    expect(shown, [true, false]);
    expect(await notifications.handlePush(push(true, now - 16 * 60000)), false);
    expect(
        await notifications.handlePush({'type': 'emergency_cancelled'}), false);
    final midnight = DateTime.utc(2026, 10, 7, 21).millisecondsSinceEpoch;
    expect(EmergencyPush.parse(push(true, midnight - 1000), midnight + 1000),
        isNotNull);
    expect(
        EmergencyPush.parse(
            {...push(true, now), 'expiresAt': '${now + 16 * 60000}'}, now),
        null);
  });

  test('fresh status remains available if persistence temporarily fails',
      () async {
    var failing = true;
    final repository = EmergencyStatusService.forTesting(() async {
      if (failing) throw StateError('database unavailable');
      return db;
    });
    await repository.observe(EmergencyObservation(true, now));
    expect((await repository.read()).active, true);
    failing = false;
    await repository.observe(EmergencyObservation(true, now + 1));
    expect(
        (await EmergencyStatusService.forTesting(() async => db).read()).active,
        true);
  });

  test('bad schedules and history failures cannot erase emergency observations',
      () async {
    final parser = ParserService();
    const notice =
        "<div id='modal-attention'>Введені екстрені відключення.</div>";
    final emergencyOnly = await parser.parseFetchedPage('null',
        originalHtml: notice,
        emergencyService: service,
        observedAt: now,
        persistSchedules: (_) async =>
            fail('Invalid schedule must not persist'));
    expect(emergencyOnly.schedules, isEmpty);
    expect(emergencyOnly.emergency!.active, true);
    expect(emergencyOnly.html, contains('lumen-emergency'));
    final today = ScheduleClock.day(ScheduleClock.now());
    final stamp = today.millisecondsSinceEpoch ~/ 1000;
    final fact = {
      'today': stamp,
      'update': '${today.day}.${today.month}.${today.year} 00:00',
      'data': {
        '$stamp': {
          for (final group in ParserService.allGroups)
            group: {for (var hour = 1; hour <= 24; hour++) '$hour': 'yes'}
        }
      }
    };
    final result = await parser.parseFetchedPage(jsonEncode(fact),
        originalHtml:
            '<html><body><script>DisconSchedule.fact=null;</script>$notice</body></html>',
        observedAt: now + 1,
        emergencyService: service,
        persistSchedules: (_) async =>
            throw StateError('Database unavailable'));
    expect(result.schedules.length, 12);
    expect(jsonDecode(parser.extractJsonFromHtml(result.html!)), fact);
    expect(result.html, isNot(contains('fact=null')));
    expect(result.html, isNot(contains('<body>')));
    expect((await service.read()).active, true);
    for (final reason in [
      'Older DTEK snapshot rejected',
      'Conflicting DTEK snapshot version'
    ]) {
      final rejected = await parser.parseFetchedPage(jsonEncode(fact),
          originalHtml: notice,
          observedAt: now + 2,
          emergencyService: service,
          persistSchedules: (_) async => throw FormatException(reason));
      expect(rejected.schedules, isEmpty);
      expect(rejected.html, contains('lumen-emergency'));
      expect(rejected.html, isNot(contains('DisconSchedule.fact')));
      expect(rejected.emergency!.active, true);
    }
  });

  test('acknowledge updates notified_at and suppresses duplicate notifications',
      () async {
    final active = await service.observe(EmergencyObservation(true, now));
    var shownCount = 0;
    final notifications = EmergencyNotificationService(
        statusService: service,
        enabled: () async => true,
        show: (_) async => shownCount++);

    // Acknowledge the active status as seen in UI:
    await service.acknowledge(active);

    // Verify in DB that notified_at is updated:
    final row = (await db.query('emergency_status',
            where: 'region = ?', whereArgs: ['krem']))
        .single;
    expect(row['notified_at'], active.changedAt);

    // deliverNotification should now return false and show 0 notifications:
    await notifications.notifyStatus(active);
    expect(shownCount, 0);

    // Now status transitions to false (cancellation):
    final cancelled = await service
        .observe(EmergencyObservation(false, now + 1000, confirmed: true));
    expect(cancelled.changedAt, now + 1000);

    // Cancelled status is unacknowledged, so notifyStatus will deliver it:
    await notifications.notifyStatus(cancelled);
    expect(shownCount, 1);

    // Acknowledging the cancellation suppresses any subsequent delivery:
    await service.acknowledge(cancelled);
    await notifications.notifyStatus(cancelled);
    expect(shownCount, 1);
  });

  test(
      'parsing stores observations and delivery is a separate completed-fetch effect',
      () async {
    const htmlWithEmergency =
        "<div id='modal-attention'><p>Введені екстрені відключення</p></div>";
    var shown = <bool>[];
    final notifications = EmergencyNotificationService(
        statusService: service,
        enabled: () async => true,
        show: (active) async => shown.add(active));

    // Parsing never waits for a system display, in either execution policy.
    final foregroundParser = ParserService();
    await foregroundParser.parseFetchedPage('null',
        originalHtml: htmlWithEmergency,
        observedAt: now,
        emergencyService: service);

    expect(shown, isEmpty);
    final stored = await service.read();
    expect(stored.active, true);

    // A background cancellation is stored before a separate delivery attempt.
    const htmlCancelled =
        "<div id='modal-attention'><p>Екстрені відключення скасовано. Графіки діють.</p></div>";
    final backgroundParser = ParserService.background();
    await backgroundParser.parseFetchedPage('null',
        originalHtml: htmlCancelled,
        observedAt: now + 500,
        emergencyService: service);

    expect(shown, isEmpty);
    await notifications.notifyLatest();
    expect(shown, [false]);
  });

  test('visible UI acknowledgment preserves an in-flight OS claim', () async {
    final active = await service.observe(EmergencyObservation(true, now));
    // Simulate active in-flight claim by deliverNotification:
    final claimUntil = DateTime.now().millisecondsSinceEpoch + 30000;
    await db.update(
        'emergency_status',
        {
          'claim_version': active.changedAt,
          'claim_until': claimUntil,
        },
        where: 'region = ?',
        whereArgs: ['krem']);

    // A rendered banner is a valid receipt even if an OS display owns a lease.
    expect(await service.acknowledge(active), true);

    final row = (await db.query('emergency_status',
            where: 'region = ?', whereArgs: ['krem']))
        .single;
    expect(row['notified_at'], active.changedAt);
    expect(row['claim_version'], active.changedAt);
    expect(row['claim_until'], claimUntil);
  });

  test('failed in-flight OS display cannot erase a receipt for the same banner',
      () async {
    final active = await service.observe(EmergencyObservation(true, now));
    final started = Completer<void>();
    final release = Completer<void>();
    final delivery = service.deliverNotification(active, () async {
      started.complete();
      await release.future;
      throw StateError('OS display failed');
    });
    // Register the error assertion before releasing the asynchronous display.
    final failed = expectLater(delivery, throwsStateError);
    await started.future;
    final acknowledged = await service.acknowledge(active);
    release.complete();
    await failed;
    expect(acknowledged, true);
    final row = (await db.query('emergency_status')).single;
    expect(row['notified_at'], active.changedAt);
    expect(row['claim_version'], 0);
    expect(row['claim_until'], 0);
    var shown = 0;
    expect(
        await service.deliverNotification(active, () async => shown++), false);
    expect(shown, 0);
  });

  test('a UI receipt after claiming skips an OS display that has not started',
      () async {
    final active = await service.observe(EmergencyObservation(true, now));
    final readStarted = Completer<void>();
    final continueRead = Completer<void>();
    var opens = 0;
    final deliveryService = EmergencyStatusService.forTesting(() async {
      if (++opens == 2) {
        readStarted.complete();
        await continueRead.future;
      }
      return db;
    });
    var shown = 0;
    final delivery =
        deliveryService.deliverNotification(active, () async => shown++);
    await readStarted.future;
    expect((await db.query('emergency_status')).single['claim_version'],
        active.changedAt);
    final acknowledged = await service.acknowledge(active);
    continueRead.complete();
    expect(await delivery, false);
    expect(acknowledged, true);
    expect(shown, 0);
    final row = (await db.query('emergency_status')).single;
    expect(row['notified_at'], active.changedAt);
    expect(row['claim_until'], 0);
  });

  test('desktop source failure retries only fresh unacknowledged cached events',
      () async {
    final active = await service.observe(EmergencyObservation(true, now));
    var displays = 0;
    var configLoads = 0;
    final notifier = EmergencyNotificationService(
      statusService: service,
      enabled: () async => true,
      show: (_) async {
        if (++displays == 1) throw StateError('First OS display failed');
      },
    );
    await notifier.notifyLatest();
    expect((await db.query('emergency_status')).single['notified_at'], 0);
    final desktop = DesktopSyncService.forTesting(
      fetch: () async => throw const SocketException('Fixture offline'),
      loadConfig: () async {
        configLoads++;
        return null;
      },
      notifyEmergency: notifier.notifyLatest,
    );
    try {
      await desktop.syncNow();
      expect(displays, 2);
      expect((await db.query('emergency_status')).single['notified_at'],
          active.changedAt);
      await desktop.syncNow();
      expect(displays, 2, reason: 'Already delivered cache must not repeat');
      expect(configLoads, 0, reason: 'Failed fetch cannot publish');
    } finally {
      desktop.dispose();
    }

    final oldTime = now - const Duration(minutes: 31).inMilliseconds;
    await db.update('emergency_status', {
      'payload': jsonEncode(EmergencyStatus(
              active: true,
              changedAt: oldTime,
              observedAt: oldTime,
              seenAt: oldTime)
          .toJson()),
      'notified_at': 0,
    });
    final staleNotifier = EmergencyNotificationService(
      statusService: EmergencyStatusService.forTesting(() async => db),
      enabled: () async => true,
      show: (_) async => displays++,
    );
    final staleDesktop = DesktopSyncService.forTesting(
      fetch: () async => const ParserFetchResult({}, null),
      loadConfig: () async {
        configLoads++;
        return null;
      },
      notifyEmergency: staleNotifier.notifyLatest,
    );
    try {
      await staleDesktop.syncNow();
      expect(displays, 2,
          reason: 'An expired cached event must not be delivered');
      expect(configLoads, 0, reason: 'Empty fetch cannot publish');
    } finally {
      staleDesktop.dispose();
    }
  });

  test('an obsolete displayed status cannot acknowledge the current transition',
      () async {
    final old = await service.observe(EmergencyObservation(true, now));
    final current = await service
        .observe(EmergencyObservation(false, now + 1, confirmed: true));
    expect(await service.acknowledge(old), false);
    expect((await db.query('emergency_status')).single['notified_at'], 0);
    final shown = <bool>[];
    await EmergencyNotificationService(
      statusService: service,
      enabled: () async => true,
      show: (active) async => shown.add(active),
    ).notifyLatest();
    expect(shown, [current.active]);
  });

  test('old display completion preserves a newer UI acknowledgment', () async {
    final old = await service.observe(EmergencyObservation(true, now));
    final started = Completer<void>();
    final release = Completer<void>();
    final delivery = service.deliverNotification(old, () async {
      started.complete();
      await release.future;
    });
    await started.future;
    final current = await service
        .observe(EmergencyObservation(true, now + 1, isPossible: true));
    expect(await service.acknowledge(current), true);
    release.complete();
    expect(await delivery, true);
    expect((await db.query('emergency_status')).single['notified_at'],
        current.changedAt);
    var shown = 0;
    expect(
        await service.deliverNotification(current, () async => shown++), false);
    expect(shown, 0);
  });

  test('failed delivery stays retryable until a real display succeeds',
      () async {
    await service.observe(EmergencyObservation(true, now));
    var attempts = 0;
    final notifications = EmergencyNotificationService(
      statusService: service,
      enabled: () async => true,
      show: (_) async {
        if (++attempts == 1) throw StateError('OS display failed');
      },
    );
    await expectLater(
        notifications.notifyLatest(rethrowOnError: true), throwsStateError);
    // Cache reads, including hidden-window ticks, must not acknowledge delivery.
    await service.read();
    final failed = (await db.query('emergency_status')).single;
    expect(failed['notified_at'], 0);
    expect(failed['claim_until'], 0);
    await notifications.notifyLatest();
    expect(attempts, 2);
    expect((await db.query('emergency_status')).single['notified_at'], now);
  });

  test('a slow notification cannot consume the schedule parsing deadline',
      () async {
    final today = ScheduleClock.day(ScheduleClock.now());
    final stamp = today.millisecondsSinceEpoch ~/ 1000;
    final fact = {
      'today': stamp,
      'update': '${today.day}.${today.month}.${today.year} 00:00',
      'data': {
        '$stamp': {
          for (final group in ParserService.allGroups)
            group: {for (var hour = 1; hour <= 24; hour++) '$hour': 'yes'}
        }
      }
    };
    var persisted = false;
    var current = true;
    final release = Completer<void>();
    final started = Completer<void>();
    final notifications = EmergencyNotificationService(
      statusService: service,
      enabled: () async => true,
      show: (_) async {
        started.complete();
        await release.future;
      },
    );
    final result = await ParserService.background().parseFetchedPage(
      jsonEncode(fact),
      originalHtml:
          "<div id='modal-attention'>Введені екстрені відключення</div>",
      emergencyService: service,
      observedAt: now,
      isCurrent: () => current,
      persistSchedules: (_) async => persisted = true,
    );
    expect(persisted, true);
    expect(result.schedules.length, 12);
    expect(result.html, contains('DisconSchedule.fact'));
    final delivery = notifications.notifyLatest();
    await started.future;
    current = false;
    expect(result.schedules.length, 12);
    release.complete();
    await delivery;
    expect((await db.query('emergency_status')).single['notified_at'], now);
  });

  test(
      'completed background observation remains deliverable with a changes listener',
      () async {
    const htmlWithEmergency =
        "<div id='modal-attention'><p>Введені екстрені відключення</p></div>";
    var shown = <bool>[];
    final notifications = EmergencyNotificationService(
        statusService: service,
        enabled: () async => true,
        show: (active) async => shown.add(active));

    // Simulate HomeNotifier stream listener updating UI state:
    final receivedUpdates = <EmergencyStatus>[];
    final firstUpdate = Completer<EmergencyStatus>();
    final sub = service.changes.listen((status) {
      receivedUpdates.add(status);
      if (!firstUpdate.isCompleted) firstUpdate.complete(status);
    });

    final backgroundParser = ParserService.background();
    await backgroundParser.parseFetchedPage('null',
        originalHtml: htmlWithEmergency,
        observedAt: now,
        emergencyService: service);

    await firstUpdate.future;
    await sub.cancel();
    expect(receivedUpdates, isNotEmpty);
    expect(shown, isEmpty);
    await notifications.notifyLatest();
    expect(shown, [true]);
  });
}

/// Counts actual SQLite transactions while retaining real migration/query behavior.
class _TrackingDatabase extends Fake implements Database {
  final Database delegate;
  var transactions = 0;
  var failNextTransaction = false;
  _TrackingDatabase(this.delegate);

  @override
  Future<T> transaction<T>(Future<T> Function(Transaction) action,
      {bool? exclusive}) {
    transactions++;
    if (failNextTransaction) {
      failNextTransaction = false;
      return Future.error(StateError('Database temporarily unavailable'));
    }
    return delegate.transaction(action, exclusive: exclusive);
  }

  @override
  Future<void> execute(String sql, [List<Object?>? arguments]) =>
      delegate.execute(sql, arguments);

  @override
  Future<List<Map<String, Object?>>> query(String table,
          {bool? distinct,
          List<String>? columns,
          String? where,
          List<Object?>? whereArgs,
          String? groupBy,
          String? having,
          String? orderBy,
          int? limit,
          int? offset}) =>
      delegate.query(table,
          distinct: distinct,
          columns: columns,
          where: where,
          whereArgs: whereArgs,
          groupBy: groupBy,
          having: having,
          orderBy: orderBy,
          limit: limit,
          offset: offset);
}
