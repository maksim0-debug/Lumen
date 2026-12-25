import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumen/services/android_outage_notifications.dart';
import 'package:lumen/services/app_info_service.dart';
import 'package:lumen/services/power_monitor_service.dart';
import 'package:lumen/services/schedule_change_notification_service.dart';
import 'package:lumen/ui/settings_page.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('lumen/outage_notifications');
  final policyPayloads = <Map<String, Object?>>[];

  setUp(() {
    policyPayloads.clear();
    SharedPreferences.setMockInitialValues({
      'is_dark_mode': true,
      'selected_group': 'GPV2.1',
      'notification_groups': ['GPV2.1'],
    });
    AppInfoService.setMockPackageInfo(
      PackageInfo(
        appName: 'Lumen',
        packageName: 'lumen',
        version: '1.8.0',
        buildNumber: '24',
        buildSignature: '',
      ),
    );
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel,
        (call) async {
      if (call.method == 'policy') {
        policyPayloads.add(Map<String, Object?>.from(call.arguments as Map));
      }
      return null;
    });
  });

  tearDown(() {
    AppInfoService.setMockPackageInfo(null);
    PowerMonitorService().stopPolling();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
  });

  testWidgets(
      'Android notification settings render clear labels and persist 12h retention',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 3000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    var notificationsChangedCalls = 0;
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: SettingsPage(
            showAndroidNotificationControls: true,
            onNotificationsChanged: () async {
              notificationsChangedCalls++;
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Замінювати попередні нагадування'), findsOneWidget);
    expect(
      find.text(
          'Кожне нове нагадування про ту саму подію оновлює попереднє у шторці'),
      findsOneWidget,
    );
    expect(find.text('Залишати після планового часу'), findsOneWidget);
    expect(find.text('Одразу'), findsOneWidget);
    expect(find.text('Прибирати одразу'), findsNothing);
    expect(
        find.text('Прибирати інформаційні сповіщення через'), findsOneWidget);
    expect(
      find.text('Про зміни графіка, завершення робіт і скасування екстрених'),
      findsOneWidget,
    );
    expect(find.text('12 год'), findsOneWidget);

    await tester.tap(find.text('12 год'));
    await tester.pumpAndSettle();

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getInt(AndroidOutageNotifications.hoursKey), 12);
    expect(notificationsChangedCalls, 1);
    expect(policyPayloads.last['hours'], 12);

    await tester.tap(find.text('Одразу'));
    await tester.pumpAndSettle();
    expect(prefs.getInt(AndroidOutageNotifications.graceKey), 0);
    expect(notificationsChangedCalls, 2);
    expect(policyPayloads.last['grace'], 0);

    await tester.tap(find.text('Замінювати попередні нагадування'));
    await tester.pumpAndSettle();
    expect(prefs.getBool(AndroidOutageNotifications.mergeKey), false);
    expect(notificationsChangedCalls, 3);
    expect(policyPayloads.last['merge'], false);

    // Past-only schedule change setting defaults to false and persists when enabled.
    expect(find.text('Зміни у минулих годинах'), findsOneWidget);
    expect(
      prefs.getBool(ScheduleChangeNotificationService.notifyPastChangesPrefKey),
      isNull,
    );
    await tester.tap(find.text('Зміни у минулих годинах'));
    await tester.pumpAndSettle();
    expect(
      prefs.getBool(ScheduleChangeNotificationService.notifyPastChangesPrefKey),
      true,
    );
  });
}
