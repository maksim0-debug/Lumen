import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumen/services/android_outage_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('lumen/outage_notifications');
  final recordedCalls = <MethodCall>[];

  setUp(() {
    recordedCalls.clear();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel,
        (call) async {
      recordedCalls.add(call);
      return null;
    });
  });

  tearDown(() {
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
  });

  test('hoursChoices includes 1, 6, 12, and 24 hours with 24h fallback',
      () async {
    expect(AndroidOutageNotifications.hoursChoices, [1, 6, 12, 24]);

    for (final hours in [1, 6, 12, 24]) {
      SharedPreferences.setMockInitialValues({
        AndroidOutageNotifications.hoursKey: hours,
      });
      final prefs = await SharedPreferences.getInstance();
      expect(AndroidOutageNotifications.hours(prefs), hours);
    }

    for (final invalid in [0, -1, 3, 48]) {
      SharedPreferences.setMockInitialValues({
        AndroidOutageNotifications.hoursKey: invalid,
      });
      final prefs = await SharedPreferences.getInstance();
      expect(AndroidOutageNotifications.hours(prefs), 24);
    }
  });

  test('syncPolicy forwards 12h info retention, grace, and merge state',
      () async {
    SharedPreferences.setMockInitialValues({
      'selected_group': 'GPV2.1',
      'notification_groups': ['GPV2.1'],
      AndroidOutageNotifications.mergeKey: false,
      AndroidOutageNotifications.graceKey: 0,
      AndroidOutageNotifications.hoursKey: 12,
    });
    final prefs = await SharedPreferences.getInstance();

    await AndroidOutageNotifications.syncPolicy(prefs);

    expect(recordedCalls, hasLength(1));
    expect(recordedCalls.single.method, 'policy');
    final args = Map<String, Object?>.from(recordedCalls.single.arguments as Map);
    expect(args['merge'], false);
    expect(args['grace'], 0);
    expect(args['hours'], 12);
  });

  test('info forwards optional bigBody and subText for two-level Android cards',
      () async {
    await AndroidOutageNotifications.info(
      kind: 'schedule',
      id: 9000002,
      tag: 'schedule/GPV2.1/2026-10-09',
      title: 'Сьогодні: світла +2 год',
      body: '14:00–18:00 → 14:00–16:00',
      bigBody: 'Змінено: 14:00–18:00 → 14:00–16:00\nУсього без світла: 4 год (було 6 год)',
      subText: 'Оновлено о 14:15',
      version: 1791498120000,
      date: '2026-10-09',
      group: 2,
    );

    expect(recordedCalls, hasLength(1));
    expect(recordedCalls.single.method, 'info');
    final args =
        Map<String, Object?>.from(recordedCalls.single.arguments as Map);
    expect(args['title'], 'Сьогодні: світла +2 год');
    expect(args['body'], '14:00–18:00 → 14:00–16:00');
    expect(
      args['bigBody'],
      'Змінено: 14:00–18:00 → 14:00–16:00\nУсього без світла: 4 год (було 6 год)',
    );
    expect(args['subText'], 'Оновлено о 14:15');
  });
}
