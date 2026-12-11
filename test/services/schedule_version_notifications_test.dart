import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:lumen/models/schedule_status.dart';
import 'package:lumen/services/notification_service.dart';
import 'package:lumen/services/schedule_change_notification_service.dart';
import 'package:lumen/services/schedule_notification_coordinator.dart';
import 'package:lumen/services/schedule_clock.dart';
import 'package:lumen/utils/app_formatters.dart';

class RecordingNotifications extends Fake implements NotificationService {
  final messages = <({String title, String body, String? group})>[];
  final scheduledGroups = <String?>[];

  @override
  Future<void> showImmediate(String title, String body,
      {String? groupName,
      int? notificationId,
      String? notificationTag,
      String? payload,
      bool onlyAlertOnce = false,
      bool rethrowOnError = false}) async {
    messages.add((title: title, body: body, group: groupName));
  }

  @override
  Future<void> scheduleNotificationsForToday(FullSchedule schedule,
      {String? groupName,
      bool cancelExisting = true,
      bool rethrowOnError = false}) async {
    scheduledGroups.add(groupName);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const a = '000000000000111100000000';
  const b = '000000000000000011110000';
  final morningNow = ScheduleClock.calendar(2026, 10, 9, 10);
  FullSchedule schedule(String code, {String? tomorrow}) => FullSchedule(
      today: DailySchedule.fromEncodedString(code),
      tomorrow: tomorrow == null
          ? DailySchedule.empty()
          : DailySchedule.fromEncodedString(tomorrow));

  for (final hide in [true, false]) {
    test('time shifts and A-B-A notify independently of hideUnchanged=$hide',
        () async {
      SharedPreferences.setMockInitialValues({
        'hide_unchanged_schedule_versions': hide,
        'notify_schedule_change': true,
      });
      final notifications = RecordingNotifications();
      final coordinator = ScheduleNotificationCoordinator(
          notifier: notifications, now: () => morningNow);
      Future<void> update(String code) => coordinator.handleScheduleUpdate(
          allSchedules: {'GPV2.1': schedule(code)}, currentGroup: 'GPV2.1');
      await update(a);
      expect(notifications.messages, isEmpty);
      await update(b);
      await update(a);
      await update(a);
      if (Platform.isWindows) {
        expect(notifications.messages, hasLength(2));
        expect(
            notifications.messages.map((m) => m.group), everyElement('GPV2.1'));
        expect(notifications.messages[0].title,
            'Сьогодні: змінено час відключень');
        expect(notifications.messages[0].body,
            'Перенесено: 12:00–16:00 → 16:00–20:00\nУсього без світла: 4 год (без змін)');
        expect(notifications.messages[1].body,
            'Перенесено: 16:00–20:00 → 12:00–16:00\nУсього без світла: 4 год (без змін)');
      } else {
        expect(notifications.messages, isEmpty);
      }
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('prev_hash_GPV2.1_today'), a);
    });
  }

  test('other-group changes do not notify unchanged selected group', () async {
    SharedPreferences.setMockInitialValues({
      'notify_schedule_change': true,
      'notification_groups': ['GPV1.1'],
    });
    final notifications = RecordingNotifications();
    final coordinator = ScheduleNotificationCoordinator(
        notifier: notifications, now: () => morningNow);
    await coordinator.handleScheduleUpdate(
      allSchedules: {'GPV2.1': schedule(a), 'GPV1.1': schedule(a)},
      currentGroup: 'GPV2.1',
    );
    await coordinator.handleScheduleUpdate(
      allSchedules: {'GPV2.1': schedule(a), 'GPV1.1': schedule(b)},
      currentGroup: 'GPV2.1',
    );
    if (Platform.isWindows) {
      expect(notifications.messages, hasLength(1));
      expect(notifications.messages.single.group, 'GPV1.1');
    }
  });

  for (final groups in [
    ['GPV1.1'],
    ['GPV1.1', 'GPV3.2'],
  ]) {
    test('viewed group cannot receive change alerts or reminders: $groups',
        () async {
      SharedPreferences.setMockInitialValues({
        'selected_group': 'GPV2.1',
        'notification_groups': groups,
        'notify_schedule_change': true,
      });
      final notifications = RecordingNotifications();
      final coordinator = ScheduleNotificationCoordinator(
          notifier: notifications,
          isPlatformSupported: true,
          now: () => morningNow);
      for (final code in [a, b]) {
        await coordinator.handleScheduleUpdate(
          allSchedules: {
            for (final group in ['GPV2.1', ...groups]) group: schedule(code),
          },
          currentGroup: 'GPV2.1',
        );
      }
      if (Platform.isWindows) {
        expect(notifications.messages.map((m) => m.group), groups);
      }
      expect(notifications.scheduledGroups, [...groups, ...groups]);
    });
  }

  test(
      'legacy reminder fallback uses saved preferences instead of viewed group',
      () async {
    SharedPreferences.setMockInitialValues({'selected_group': 'GPV1.1'});
    final notifications = RecordingNotifications();
    await ScheduleNotificationCoordinator(
            notifier: notifications, isPlatformSupported: true)
        .updateNotificationsOnly(
      allSchedules: {'GPV1.1': schedule(a), 'GPV2.1': schedule(b)},
      currentGroup: 'GPV2.1',
    );
    expect(notifications.scheduledGroups, ['GPV1.1']);
  });

  test(
      'notification setting remains authoritative when version filter is enabled',
      () async {
    SharedPreferences.setMockInitialValues({
      'hide_unchanged_schedule_versions': true,
      'notify_schedule_change': false,
      'prev_hash_GPV2.1_today': a,
      'prev_date_GPV2.1_today':
          AppFormatters.formatDateKey(ScheduleClock.now()),
    });
    final notifications = RecordingNotifications();
    await ScheduleNotificationCoordinator(notifier: notifications)
        .handleScheduleUpdate(
      allSchedules: {'GPV2.1': schedule(b)},
      currentGroup: 'GPV2.1',
    );
    expect(notifications.messages, isEmpty);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('prev_hash_GPV2.1_today'), b);
  });

  test(
      'Windows suppresses past-only changes by default and notifies when opted in',
      () async {
    final eveningNow = ScheduleClock.calendar(2026, 10, 9, 21);
    SharedPreferences.setMockInitialValues({
      'notify_schedule_change': true,
      'prev_hash_GPV2.1_today': a,
      'prev_date_GPV2.1_today': AppFormatters.formatDateKey(eveningNow),
    });
    final notifications = RecordingNotifications();
    final coordinator = ScheduleNotificationCoordinator(
        notifier: notifications, now: () => eveningNow);
    await coordinator.handleScheduleUpdate(
      allSchedules: {'GPV2.1': schedule(b)},
      currentGroup: 'GPV2.1',
    );
    expect(notifications.messages, isEmpty);

    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(
        ScheduleChangeNotificationService.notifyPastChangesPrefKey, true);
    await coordinator.handleScheduleUpdate(
      allSchedules: {'GPV2.1': schedule(a)},
      currentGroup: 'GPV2.1',
    );
    if (Platform.isWindows) {
      expect(notifications.messages, hasLength(1));
      expect(notifications.messages.single.title,
          'Сьогодні: зміни у минулих годинах');
    }
  });

  test('Windows notifies tomorrow publication and subsequent tomorrow diff',
      () async {
    SharedPreferences.setMockInitialValues({
      'notify_schedule_change': true,
      'notify_tomorrow_schedule': true,
    });
    final notifications = RecordingNotifications();
    final coordinator = ScheduleNotificationCoordinator(
        notifier: notifications, now: () => morningNow);

    // Baseline (today only) -> quiet
    await coordinator.handleScheduleUpdate(
      allSchedules: {'GPV2.1': schedule(a)},
      currentGroup: 'GPV2.1',
    );
    expect(notifications.messages, isEmpty);

    // Tomorrow published -> notifies with intervals
    await coordinator.handleScheduleUpdate(
      allSchedules: {'GPV2.1': schedule(a, tomorrow: a)},
      currentGroup: 'GPV2.1',
    );
    // Tomorrow updated -> notifies with exact diff
    await coordinator.handleScheduleUpdate(
      allSchedules: {'GPV2.1': schedule(a, tomorrow: b)},
      currentGroup: 'GPV2.1',
    );

    if (Platform.isWindows) {
      expect(notifications.messages, hasLength(2));
      expect(notifications.messages[0].title, 'Опубліковано графік на завтра');
      expect(notifications.messages[0].body, contains('12:00–16:00'));
      expect(notifications.messages[1].title, 'Завтра: змінено час відключень');
      expect(notifications.messages[1].body,
          contains('Перенесено: 12:00–16:00 → 16:00–20:00'));
    }
  });
}
