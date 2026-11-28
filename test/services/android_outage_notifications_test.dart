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
}
