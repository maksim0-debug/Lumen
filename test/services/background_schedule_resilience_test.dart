import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumen/services/android_fetch_diagnostics.dart';
import 'package:lumen/models/dtek_region.dart';
import 'package:lumen/models/schedule_status.dart';
import 'package:lumen/services/background_service.dart';
import 'package:lumen/services/notification_service.dart';
import 'package:lumen/services/schedule_change_notification_service.dart';
import 'package:lumen/services/widget_service.dart';
import 'package:lumen/models/emergency_status.dart';
import 'package:lumen/services/emergency_notification_service.dart';
import 'package:lumen/services/emergency_status_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Changes implements ScheduleChangeNotificationService {
  final Object? failure;
  _Changes(this.failure);
  @override
  Future<void> observeSchedules(Map<String, FullSchedule> schedules,
      {bool deliver = true}) async {
    if (failure != null) throw failure!;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Notifications implements NotificationService {
  final Object? initFailure;
  final String? failingGroup;
  final attempts = <String>[];
  final cancellations = <bool>[];
  bool? permissionRequest;
  bool? strictErrors;
  _Notifications({this.initFailure, this.failingGroup});

  @override
  Future<void> init({bool requestPermissions = true}) async {
    permissionRequest = requestPermissions;
    if (initFailure != null) throw initFailure!;
  }

  @override
  Future<void> scheduleNotificationsForToday(FullSchedule schedule,
      {String? groupName,
      bool cancelExisting = true,
      bool rethrowOnError = false}) async {
    strictErrors = rethrowOnError;
    attempts.add(groupName!);
    cancellations.add(cancelExisting);
    if (groupName == failingGroup) throw StateError('Reminder failed');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Widgets implements WidgetService {
  final Object? failure;
  Map<String, FullSchedule>? received;
  int updates = 0;
  _Widgets({this.failure});
  @override
  Future<void> updateWidget(
    Map<String, FullSchedule> schedules, {
    Set<String> prioritizedGroups = const {},
    List<String> alerts = const [],
  }) async {
    updates++;
    received = schedules;
    if (failure != null) throw failure!;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeEmergencyStatusService extends Fake
    implements EmergencyStatusService {
  final EmergencyStatus status;
  _FakeEmergencyStatusService(this.status);
  @override
  Future<EmergencyStatus> read({DtekRegion region = DtekRegion.krem}) async =>
      status;
}

class _FakeEmergencyNotificationService extends Fake
    implements EmergencyNotificationService {
  final List<EmergencyStatus> notified = [];
  final Object? failure;
  _FakeEmergencyNotificationService({this.failure});
  @override
  Future<void> notifyStatus(EmergencyStatus status,
      {bool rethrowOnError = false}) async {
    notified.add(status);
    if (failure != null) throw failure!;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final schedules = {
    for (final group in ['GPV2.1', 'GPV1.1'])
      group: FullSchedule(
          today: DailySchedule.fromEncodedString('111111${'0' * 18}'),
          tomorrow: DailySchedule.empty(),
          lastUpdatedSource: '09.10.2026 14:00'),
  };
  setUp(() => SharedPreferences.setMockInitialValues({
        'notification_groups': ['GPV2.1', 'GPV1.1'],
      }));

  test('pending reminder failure cannot block fetching and applying new graphs',
      () async {
    final calls = <String>[];
    Map<String, FullSchedule>? applied;
    final complete = await refreshBackgroundSchedules(
      applyPending: () async {
        calls.add('pending');
        throw StateError('Exact alarms denied');
      },
      fetchSchedules: () async {
        calls.add('fetch');
        return schedules;
      },
      applySchedules: (value) async {
        calls.add('apply');
        applied = value;
      },
    );
    expect(calls, ['pending', 'fetch', 'apply']);
    expect(applied, same(schedules));
    expect(complete, true,
        reason: 'Local work must not retry the network refresh');
  });

  test('busy pending work permits source recovery without a network retry',
      () async {
    Map<String, FullSchedule>? applied;
    expect(
        await refreshBackgroundSchedules(
          applyPending: () async => false,
          fetchSchedules: () async => schedules,
          applySchedules: (value) async => applied = value,
        ),
        true);
    expect(applied, same(schedules));
  });

  test('completed local work and new graphs finish without retry', () async {
    Map<String, FullSchedule>? applied;
    expect(
        await refreshBackgroundSchedules(
          applyPending: () async => true,
          fetchSchedules: () async => schedules,
          applySchedules: (value) async => applied = value,
        ),
        true);
    expect(applied, same(schedules));
  });

  test('empty source requests retry without applying an empty graph', () async {
    var applied = false;
    expect(
        await refreshBackgroundSchedules(
          applyPending: () async => true,
          fetchSchedules: () async => {},
          applySchedules: (_) async => applied = true,
        ),
        false);
    expect(applied, false);
  });

  test('source failure remains visible after a pending effects failure',
      () async {
    final failure = StateError('Source unavailable');
    var applied = false;
    await expectLater(
        refreshBackgroundSchedules(
          applyPending: () async => throw StateError('Exact alarms denied'),
          fetchSchedules: () async => throw failure,
          applySchedules: (_) async => applied = true,
        ),
        throwsA(same(failure)));
    expect(applied, false);
  });

  test('new graph effects failure does not repeat a successful source fetch',
      () async {
    expect(
        await refreshBackgroundSchedules(
          applyPending: () async => true,
          fetchSchedules: () async => schedules,
          applySchedules: (_) async => throw StateError('Widget failed'),
        ),
        true);
  });

  test(
      'real effect pipeline refreshes widgets after repeated reminder initialization failure',
      () async {
    final notifications =
        _Notifications(initFailure: StateError('Exact alarms denied'));
    final widgets = _Widgets();
    var fetches = 0;
    var effects = 0;
    Future<void> apply(Map<String, FullSchedule> value) async {
      effects++;
      await applyBackgroundSchedules(value,
          changes: _Changes(null),
          notifications: notifications,
          widgets: widgets);
    }

    expect(
        await refreshBackgroundSchedules(
          applyPending: () async {
            await apply(schedules);
            return true;
          },
          fetchSchedules: () async {
            fetches++;
            return schedules;
          },
          applySchedules: apply,
        ),
        true);
    expect(fetches, 1);
    expect(effects, 2);
    expect(widgets.received, same(schedules));
    expect(widgets.updates, 2);
    expect(notifications.permissionRequest, false);
  });

  test(
      'notification failure still refreshes reminders and widget, then fails for retry',
      () async {
    final failure = StateError('Display failed');
    final notifications = _Notifications();
    final widgets = _Widgets();
    await expectLater(
        applyBackgroundSchedules(schedules,
            changes: _Changes(failure),
            notifications: notifications,
            widgets: widgets),
        throwsA(same(failure)));
    expect(notifications.attempts, ['GPV2.1', 'GPV1.1']);
    expect(notifications.cancellations, [true, false]);
    expect(notifications.permissionRequest, false);
    expect(notifications.strictErrors, true);
    expect(widgets.received, same(schedules));
  });

  test('Diagnostics retain the failed effect and original retry exception',
      () async {
    final records = <Map<String, dynamic>>[];
    final diagnostics = AndroidFetchDiagnostics(
        enabled: true,
        modeLoader: () async => AndroidDiagnosticMode.verbose,
        snapshot: (_) async => {},
        sink: (message, _) async => records.add(jsonDecode(message)));
    final failure = StateError('private display failure');
    final notifications = _Notifications();
    final widgets = _Widgets();
    await expectLater(
        diagnostics.run(
            source: 'periodic_poll',
            execution: 'workmanager',
            action: () => applyBackgroundSchedules(schedules,
                changes: _Changes(failure),
                notifications: notifications,
                widgets: widgets)),
        throwsA(same(failure)));
    expect(
        records.singleWhere(
            (r) => r['stage'] == 'background_effect_error')['effect'],
        'change notifications');
    expect(
        records
            .where((r) => r['stage'] == 'background_effect_returned')
            .map((r) => r['effect']),
        containsAll(['widget refresh', 'reminder initialization']));
    expect(records.map((r) => r['operationId']).toSet(), hasLength(1));
    expect(jsonEncode(records), isNot(contains('private display failure')));
    expect(widgets.received, same(schedules));
    expect(notifications.attempts, ['GPV2.1', 'GPV1.1']);
  });

  test('reminder initialization failure cannot block widget refresh', () async {
    final failure = StateError('Plugin initialization failed');
    final notifications = _Notifications(initFailure: failure);
    final widgets = _Widgets();
    await expectLater(
        applyBackgroundSchedules(schedules,
            changes: _Changes(null),
            notifications: notifications,
            widgets: widgets),
        throwsA(same(failure)));
    expect(widgets.received, same(schedules));
  });

  test(
      'failed reminder group cannot block another group or clear its alarms again',
      () async {
    final notifications = _Notifications(failingGroup: 'GPV2.1');
    final widgets = _Widgets();
    await expectLater(
        applyBackgroundSchedules(schedules,
            changes: _Changes(null),
            notifications: notifications,
            widgets: widgets),
        throwsStateError);
    expect(notifications.attempts, ['GPV2.1', 'GPV1.1']);
    expect(notifications.cancellations, [true, false]);
    expect(widgets.received, same(schedules));
  });

  test('widget failure is reported after reminders have been refreshed',
      () async {
    final failure = StateError('Widget failed');
    final notifications = _Notifications();
    await expectLater(
        applyBackgroundSchedules(schedules,
            changes: _Changes(null),
            notifications: notifications,
            widgets: _Widgets(failure: failure)),
        throwsA(same(failure)));
    expect(notifications.attempts, ['GPV2.1', 'GPV1.1']);
  });

  test('applyBackgroundSchedules delivers fresh emergency status', () async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final status = EmergencyStatus(
      active: true,
      observedAt: now - 100,
      changedAt: now - 100,
      seenAt: now - 100,
    );
    final fakeStatus = _FakeEmergencyStatusService(status);
    final fakeNotifications = _FakeEmergencyNotificationService();
    await applyBackgroundSchedules(
      schedules,
      changes: _Changes(null),
      notifications: _Notifications(),
      widgets: _Widgets(),
      emergencyStatus: fakeStatus,
      emergencyNotifications: fakeNotifications,
    );
    expect(fakeNotifications.notified, [status]);
  });

  test('applyBackgroundSchedules ignores stale emergency status', () async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final staleStatus = EmergencyStatus(
      active: true,
      observedAt: now - 35 * 60 * 1000,
      changedAt: now - 35 * 60 * 1000,
      seenAt: now - 35 * 60 * 1000,
    );
    final fakeStatus = _FakeEmergencyStatusService(staleStatus);
    final fakeNotifications = _FakeEmergencyNotificationService();
    await applyBackgroundSchedules(
      schedules,
      changes: _Changes(null),
      notifications: _Notifications(),
      widgets: _Widgets(),
      emergencyStatus: fakeStatus,
      emergencyNotifications: fakeNotifications,
    );
    expect(fakeNotifications.notified, isEmpty);
  });

  test('emergency delivery failure preserves widgets and reminder processing',
      () async {
    final now = DateTime.now().millisecondsSinceEpoch;
    final status = EmergencyStatus(
        active: true, observedAt: now, changedAt: now, seenAt: now);
    final failure = StateError('OS notification failed');
    final reminders = _Notifications();
    final widgets = _Widgets();
    await expectLater(
        applyBackgroundSchedules(
          schedules,
          changes: _Changes(null),
          notifications: reminders,
          widgets: widgets,
          emergencyStatus: _FakeEmergencyStatusService(status),
          emergencyNotifications:
              _FakeEmergencyNotificationService(failure: failure),
        ),
        throwsA(same(failure)));
    expect(widgets.received, same(schedules));
    expect(reminders.attempts, ['GPV2.1', 'GPV1.1']);
  });
}
