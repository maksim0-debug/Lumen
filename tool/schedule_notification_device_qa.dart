// This executable is a device test harness for the production FCM entry points.
// ignore_for_file: invalid_use_of_visible_for_testing_member

import 'dart:convert';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:lumen/models/schedule_change_event.dart';
import 'package:lumen/models/schedule_status.dart';
import 'package:lumen/services/dtek_snapshot.dart';
import 'package:lumen/services/android_outage_notifications.dart';
import 'package:lumen/services/schedule_reminder_plan.dart';
import 'package:lumen/services/fcm_service.dart';
import 'package:lumen/services/history_service.dart';
import 'package:lumen/services/notification_service.dart';
import 'package:lumen/services/parser_service.dart';
import 'package:lumen/services/schedule_change_notification_service.dart';
import 'package:lumen/services/schedule_change_notification_store.dart';
import 'package:lumen/services/schedule_clock.dart';

/// Run in a separate Android application ID; never touches the user's Lumen DB.
void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const MaterialApp(home: _DeviceQa()));
}

class _DeviceQa extends StatefulWidget {
  const _DeviceQa();
  @override
  State<_DeviceQa> createState() => _DeviceQaState();
}

class _DeviceQaState extends State<_DeviceQa> {
  final results = <String>[];
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => runScenarios());
  }

  void require(bool condition, String message) {
    if (!condition) throw StateError(message);
  }

  Future<void> runScenarios() async {
    final plugin = FlutterLocalNotificationsPlugin();
    final db = await HistoryService().database;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('selected_group', 'GPV2.1');
    await prefs.setStringList('notification_groups', ['GPV2.1']);
    await prefs.setBool('notify_schedule_change', true);
    await prefs.setBool('notify_tomorrow_schedule', true);
    await prefs.setBool('fcm_initialized', true);
    await prefs.setStringList('fcm_subscribed_topics',
        ['group_gpv2_1_v2', 'group_gpv2_1_v2_tomorrow']);
    await NotificationService().init(requestPermissions: false);
    final now = ScheduleClock.now();
    final midnight = ScheduleClock.day(now);
    final date = DtekSnapshot.notificationDate('today', now: now);
    final tomorrowDate = DtekSnapshot.notificationDate('tomorrow', now: now);
    const a = '111111000000000000000000';
    const b = '111111110000000000000000';
    const c = '011111000000000000000000';
    final store = ScheduleChangeNotificationStore(database: () async => db);
    // Android 16 may inject its own aggregate group header into activeNotifications.
    // Count every app card (including unexpected legacy cards), excluding only that header.
    Future<List<ActiveNotification>> appCards() async =>
        (await plugin.getActiveNotifications()).where((card) =>
            !(card.id == 0 && card.title == null &&
              (card.tag?.contains('|g:Aggregate_') ?? false))).toList();

    var scenario = 0;
    var displays = 0;
    var failDisplay = false;
    final service = ScheduleChangeNotificationService(
        store: store,
        now: () => now,
        show: (claim) async {
          if (failDisplay) {
            throw StateError('Injected platform display failure');
          }
          await ScheduleChangeNotificationService.showScheduleCard(claim);
          displays++;
        });
    ScheduleChangeEvent event(String hash, int revision,
            {bool tomorrow = false}) =>
        ScheduleChangeEvent(
            group: 'GPV2.1',
            targetDate: tomorrow ? tomorrowDate : date,
            sourceVersion: midnight.millisecondsSinceEpoch +
                (scenario * 10 + revision) * 1000,
            hash: hash,
            dayType: tomorrow ? 'tomorrow' : 'today');
    Map<String, dynamic> push(ScheduleChangeEvent e) => {
          'type': 'schedule_updated',
          'schemaVersion': '2',
          'group': e.group,
          'targetDate': e.targetDate,
          'sourceVersion': '${e.sourceVersion}',
          'scheduleHash': e.hash,
          'dayType': e.dayType,
          'eventId': e.id,
        };
    // Android enqueues notify/cancel work in system_server. Wait for the
    // observable shade result before checking contents or starting another case.
    Future<List<ActiveNotification>> shade(int expected) async {
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      List<ActiveNotification> cards;
      do {
        await Future<void>.delayed(const Duration(milliseconds: 200));
        cards = await appCards();
        if (cards.length == expected) return cards;
      } while (DateTime.now().isBefore(deadline));
      throw StateError('Expected $expected cards, saw ${cards.map((c) => (c.id, c.tag, c.title)).toList()}');
    }

    Future<void> reset() async {
      scenario++;
      await plugin.cancelAll();
      await shade(0);
      await db.delete('schedule_notification_state');
      displays = 0;
      failDisplay = false;
    }

    Future<void> report(String name) async {
      results.add('PASS: $name');
      debugPrint('LUMEN_NOTIFICATION_QA: PASS $name');
      if (mounted) setState(() {});
    }

    try {
      // A full 12-group DTEK-shaped payload goes through the production validator.
      final fact = {
        'today': midnight.millisecondsSinceEpoch ~/ 1000,
        'update':
            '${midnight.day.toString().padLeft(2, '0')}.${midnight.month.toString().padLeft(2, '0')}.${midnight.year} 00:00:01',
        'data': {
          '${midnight.millisecondsSinceEpoch ~/ 1000}': {
            for (final group in ParserService.allGroups)
              group: {
                for (var i = 0; i < 24; i++)
                  '${i + 1}': a[i] == '1' ? 'no' : 'yes',
              },
          }
        }
      };
      final snapshot = DtekSnapshot.parse(
          jsonEncode(fact), ParserService.allGroups,
          now: now);
      require(snapshot.schedules['GPV2.1']!.today.totalOutageMinutes == 360,
          'Source validation');
      await reset();
      await service.observeSchedules(snapshot.schedules);
      final changedFact = {
        ...fact,
        'update':
            (fact['update'] as String).replaceFirst('00:00:01', '00:00:02'),
        'data': {
          '${midnight.millisecondsSinceEpoch ~/ 1000}': {
            for (final group in ParserService.allGroups)
              group: {
                for (var i = 0; i < 24; i++)
                  '${i + 1}': c[i] == '1' ? 'no' : 'yes',
              },
          }
        }
      };
      final changed = DtekSnapshot.parse(
          jsonEncode(changedFact), ParserService.allGroups,
          now: now);
      await service.observeSchedules(changed.schedules);
      require(
          displays == 1, 'Polling must notify immediately with FCM configured');
      await handleFcmBackgroundMessage(RemoteMessage(data: push(event(c, 2))),
          scheduleChanges: service,
          initializeFirebase: () async {},
          refreshSchedules: () async {});
      require(displays == 1, 'Late background FCM repeated local fallback');
      final active = await shade(1);
      require(active.length == 1, 'Android shade contains a duplicate');
      require(active.single.title == 'Графік змінено!',
          'Single-group title mismatch');
      require(active.single.body == 'Світла стало БІЛЬШЕ на 1 год. 🎉',
          'Delta mismatch');
      await report(
          '6 → 5 immediate local polling + late FCM: one Android notification');

      await reset();
      await store.observe(event(a, 1),
          nowMs: now.millisecondsSinceEpoch, handled: true);
      await FcmService().handleForegroundMessage(
          RemoteMessage(data: push(event(b, 2))),
          scheduleChanges: service);
      await service.handlePush(push(event(a, 3)));
      await service.handlePush(push(event(a, 3)));
      require(displays == 2, '6 → 8 → 6 lost a change or repeated a delivery');
      require((await shade(1)).length == 1,
          'Revisions must share a visible card');
      await report('6 → 8 → 6: two deliveries and one current Android card');

      await reset();
      await store.observe(event('1${'0' * 23}', 1),
          nowMs: now.millisecondsSinceEpoch, handled: true);
      await service.handlePush(push(event('01${'0' * 22}', 2)));
      require(
          (await shade(1)).single.body ==
              'Змінився час відключень на сьогодні ⚡',
          'Equal-duration shift missed');
      await report('Equal outage duration, shifted hours: change displayed');

      await reset();
      await service.acknowledge(event(b, 2));
      await service.handlePush(push(event(b, 2)));
      require(displays == 0 && (await shade(0)).isEmpty,
          'Viewed graph repeated');
      await report('Viewed schedule + late push: no Android notification');

      await reset();
      await Future.wait(
          List.generate(20, (_) => service.handlePush(push(event(b, 2)))));
      require(
          displays == 1 && (await shade(1)).length == 1,
          'Concurrent duplicate display');
      await report(
          '20 concurrent deliveries: one SQLite winner and one Android notification');

      await reset();
      await service.handlePush(push(event(b, 2)));
      await service.handlePush(push(event(c, 2, tomorrow: true)));
      final publications = await shade(2);
      require(displays == 2 && publications.length == 2,
          'Today/tomorrow collision');
      require(
          publications
              .map((notification) => notification.body)
              .toSet()
              .containsAll({
            'Заплановано відключень: 8 год. ⚡',
            'Заплановано відключень: 5 год. ⚡',
          }),
          'Initial publication hours contain a trailing decimal zero');
      await report(
          'Today and tomorrow remain independent with formatted hours');

      await reset();
      await store.observe(event(a, 1),
          nowMs: now.millisecondsSinceEpoch, handled: true);
      failDisplay = true;
      var refreshes = 0;
      await handleFcmBackgroundMessage(RemoteMessage(data: push(event(b, 2))),
          scheduleChanges: service,
          initializeFirebase: () async {}, refreshSchedules: () async {
        refreshes++;
      });
      require(
          refreshes == 1 &&
              displays == 0 &&
              (await shade(0)).isEmpty,
          'Failed background display did not queue recovery');
      final pending = (await db.query('schedule_notification_state')).single;
      require(pending['pending_since'] != null && pending['claim_key'] == null,
          'Failure consumed the event or retained its lease');
      failDisplay = false;
      await service.handlePush(push(event(b, 2)));
      await service.handlePush(push(event(b, 2)));
      require(
          displays == 1 && (await shade(1)).length == 1,
          'Recovered delivery missing or duplicated');
      await report(
          'Failed background display queues recovery and retries once');

      await reset();
      await store.observe(event(a, 1),
          nowMs: now.millisecondsSinceEpoch, handled: true);
      await store.observe(event(a, 0, tomorrow: true),
          nowMs: now.millisecondsSinceEpoch, handled: true);
      final sourceDate =
          '${now.day.toString().padLeft(2, '0')}.${now.month.toString().padLeft(2, '0')}.${now.year}';
      await service.observeSchedules({
        'GPV2.1': FullSchedule(
          today: DailySchedule.fromEncodedString(b),
          tomorrow: DailySchedule.fromEncodedString(c),
          lastUpdatedSource:
              '$sourceDate 00:${((scenario * 10 + 1) ~/ 60).toString().padLeft(2, '0')}:${((scenario * 10 + 1) % 60).toString().padLeft(2, '0')}',
        ),
      });
      require(
          displays == 1 && (await shade(1)).length == 1,
          'Conflicting today blocked tomorrow');
      require(
          (await db.query('schedule_notification_state',
                      where: 'target_date = ?', whereArgs: [date]))
                  .single['schedule_hash'] ==
              a,
          'Conflict overwrote the accepted source version');
      await report('Conflicting today is rejected without blocking tomorrow');
      await reset();
      await service.handlePush(push(event(b, 2)));
      await prefs.setInt(AndroidOutageNotifications.graceKey, 0);
      await AndroidOutageNotifications.syncPolicy(prefs);
      final start = ScheduleClock.now();
      final edge = start.add(const Duration(seconds: 17));
      final thresholds = [
        for (final (id, seconds) in [(215001, 3), (215004, 10)])
          ScheduleReminder(id, '', '', start.add(Duration(seconds: seconds)),
              edge, 'Планове відключення', 'Поріг $seconds')
      ];
      await AndroidOutageNotifications.plan(2, start, '', thresholds);
      Future<void> waitFor(
          bool Function(List<ActiveNotification>) condition) async {
        final deadline = DateTime.now().add(const Duration(seconds: 15));
        while (DateTime.now().isBefore(deadline)) {
          if (condition(await appCards())) return;
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
        throw StateError(
            'Unexpected cards: ${(await appCards()).map((c) => c.body).toList()}');
      }

      await waitFor((cards) =>
          cards.length == 2 && cards.any((c) => c.body == 'Поріг 3'));
      await waitFor((cards) =>
          cards.length == 2 && cards.any((c) => c.body == 'Поріг 10'));
      await waitFor((cards) =>
          cards.length == 1 &&
          cards.single.tag ==
              AndroidOutageNotifications.scheduleTag(event(b, 2)));
      await report(
          'Native thresholds replace one card, then expire independently of the publication');
      await prefs.setInt(AndroidOutageNotifications.graceKey, 60);
      await AndroidOutageNotifications.syncPolicy(prefs);
      final second = ScheduleClock.now();
      final secondEdge = second.add(const Duration(seconds: 8));
      final grant = ScheduleReminder(
          215002,
          '',
          '',
          second.add(const Duration(seconds: 3)),
          secondEdge,
          'Планове відключення',
          'Година після події');
      await AndroidOutageNotifications.plan(2, second, '', [grant]);
      await waitFor((cards) => cards.any((c) => c.body == grant.cardBody));
      await Future<void>.delayed(secondEdge.difference(ScheduleClock.now()) +
          const Duration(seconds: 1));
      require(
          (await appCards())
              .any((c) => c.body == grant.cardBody),
          'Card disappeared at event despite one-hour grace');
      await prefs.setInt(AndroidOutageNotifications.graceKey, 0);
      await AndroidOutageNotifications.syncPolicy(prefs);
      await waitFor((cards) =>
          cards.length == 1 &&
          cards.single.tag ==
              AndroidOutageNotifications.scheduleTag(event(b, 2)));
      await report(
          'Grace survives the event and a new setting shortens an already-visible card');

      final third = ScheduleClock.now();
      final cancelled = ScheduleReminder(
          215004,
          '',
          '',
          third.add(const Duration(seconds: 4)),
          third.add(const Duration(seconds: 20)),
          'Скасовано',
          'Obsolete alarm');
      await AndroidOutageNotifications.plan(2, third, '', [cancelled]);
      await AndroidOutageNotifications.plan(2, third, '', []);
      await Future<void>.delayed(const Duration(seconds: 5));
      require((await appCards()).length == 1,
          'Withdrawn alarm fired');
      await report(
          'Withdrawing a plan cancels its alarm without clearing the schedule card');
      await AndroidOutageNotifications.clearPlans();
      if (const bool.fromEnvironment('LUMEN_QA_HEADLESS')) {
        final armed = ScheduleClock.now();
        final fire = armed.add(const Duration(seconds: 24));
        final expiry = armed.add(const Duration(seconds: 44));
        await AndroidOutageNotifications.plan(2, armed, '', [
          ScheduleReminder(215002, '', '', fire, expiry, 'Headless QA', 'Process-death delivery')
        ]);
      }
      debugPrint('LUMEN_NOTIFICATION_QA: COMPLETE ${results.length} passed');
    } catch (error, stack) {
      results.add('FAIL: $error');
      debugPrint('LUMEN_NOTIFICATION_QA: FAIL $error\n$stack');
      if (mounted) setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      appBar: AppBar(title: const Text('Lumen notification QA')),
      body: ListView(
          children:
              results.map((value) => ListTile(title: Text(value))).toList()));
}
