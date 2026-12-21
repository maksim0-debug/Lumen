import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumen/models/dtek_region.dart';
import 'package:lumen/services/achievement_service.dart';
import 'package:lumen/services/app_info_service.dart';
import 'package:lumen/services/history_service.dart';
import 'package:lumen/services/power_monitor_service.dart';
import 'package:lumen/services/preferences_helper.dart';
import 'package:lumen/ui/home_screen.dart';
import 'package:lumen/ui/settings_page.dart';
import 'package:lumen/ui/state/app_update_notifier.dart';
import 'package:lumen/ui/state/home_notifier.dart';
import 'package:lumen/ui/widgets/home/emergency_alert_banner.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../helpers/idle_app_update_notifier.dart';

class _TestPathProvider extends Fake
    with MockPlatformInterfaceMixin
    implements PathProviderPlatform {
  final String path;
  _TestPathProvider(this.path);

  @override
  Future<String?> getApplicationDocumentsPath() async => path;
}

class _StubHomeNotifier extends HomeNotifier {
  final HomeState initialState;
  _StubHomeNotifier(this.initialState);

  @override
  HomeState build() {
    super.build();
    return initialState;
  }

  @override
  Future<void> loadPreferencesAndData({bool refreshSchedules = true}) async {}

  @override
  Future<void> initPowerMonitor() async {}
}

class _ReloadableStubHomeNotifier extends HomeNotifier {
  final HomeState initialState;
  _ReloadableStubHomeNotifier(this.initialState);

  @override
  HomeState build() {
    super.build();
    return initialState;
  }

  @override
  Future<void> refreshEmergencyStatus({DtekRegion? region}) async {}

  @override
  Future<void> loadSavedAddresses() async {}

  @override
  Future<void> updateNotificationsOnly() async {}

  @override
  Future<void> initPowerMonitor() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;
  final originalPathProvider = PathProviderPlatform.instance;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    tempDir =
        await Directory.systemTemp.createTemp('lumen_emergency_visibility_');
    PathProviderPlatform.instance = _TestPathProvider(tempDir.path);
    await AchievementService().loadAllStates();
    for (var session = 0; session < 5; session++) {
      await AchievementService().trackAppSession();
    }
  });

  tearDownAll(() async {
    await HistoryService().close();
    PathProviderPlatform.instance = originalPathProvider;
    await tempDir.delete(recursive: true);
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({
      'is_dark_mode': true,
      'selected_group': 'GPV2.1',
      'notification_groups': ['GPV2.1'],
    });
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('tray_manager'), (_) async => null);
    AppInfoService.setMockPackageInfo(
      PackageInfo(
        appName: 'Lumen',
        packageName: 'lumen',
        version: '1.7.1',
        buildNumber: '22',
        buildSignature: '',
      ),
    );
  });

  tearDown(() {
    AppInfoService.setMockPackageInfo(null);
    PowerMonitorService().stopPolling();
  });

  Future<ProviderContainer> pumpHomeWithState(
    WidgetTester tester,
    HomeState homeState, {
    TargetPlatform platform = TargetPlatform.android,
    Size size = const Size(420, 900),
    bool reloadable = false,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final container = ProviderContainer(overrides: [
      homeNotifierProvider.overrideWith(() => reloadable
          ? _ReloadableStubHomeNotifier(homeState)
          : _StubHomeNotifier(homeState)),
      appUpdateProvider.overrideWith(IdleAppUpdateNotifier.new),
    ]);
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: ThemeData.dark().copyWith(platform: platform),
          home: const HomeScreen(),
        ),
      ),
    );
    await tester.pump();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
    });
    return container;
  }

  group('HomeScreen EmergencyAlertBanner visibility', () {
    for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
      testWidgets(
          'shows banner when active and not hidden, hides when forced hidden ($platform)',
          (tester) async {
        final size = platform == TargetPlatform.windows
            ? const Size(900, 800)
            : const Size(420, 900);

        await pumpHomeWithState(
          tester,
          const HomeState(
            isLoading: false,
            isEmergencyActive: true,
            hideEmergencyAlertBanner: false,
          ),
          platform: platform,
          size: size,
        );
        expect(find.byType(EmergencyAlertBanner), findsOneWidget);

        await pumpHomeWithState(
          tester,
          const HomeState(
            isLoading: false,
            isEmergencyActive: true,
            hideEmergencyAlertBanner: true,
          ),
          platform: platform,
          size: size,
        );
        expect(find.byType(EmergencyAlertBanner), findsNothing);
      });
    }

    testWidgets(
        'long press prompts confirmation, cancel keeps visible, confirm hides and snackbar restores',
        (tester) async {
      final container = await pumpHomeWithState(
        tester,
        const HomeState(
          isLoading: false,
          isEmergencyActive: true,
          emergencyNoticeText: 'Екстрені відключення у м. Київ.',
          hideEmergencyAlertBanner: false,
        ),
      );

      expect(find.byType(EmergencyAlertBanner), findsOneWidget);

      // Long press -> dialog appears.
      await tester.longPress(find.byType(EmergencyAlertBanner));
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsOneWidget);
      expect(
        find.text('Приховати картку екстрених відключень?'),
        findsOneWidget,
      );

      // Cancel keeps banner visible and preference unset.
      await tester.tap(find.text('Скасувати'));
      await tester.pumpAndSettle();

      expect(find.byType(EmergencyAlertBanner), findsOneWidget);
      var prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getBool(PreferencesHelper.hideEmergencyAlertBannerKey),
        isNot(true),
      );

      // Long press again and confirm.
      await tester.longPress(find.byType(EmergencyAlertBanner));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Приховати'));
      await tester.pumpAndSettle();

      expect(find.byType(EmergencyAlertBanner), findsNothing);
      expect(container.read(homeNotifierProvider).isEmergencyActive, isTrue);
      expect(
        container.read(homeNotifierProvider).hideEmergencyAlertBanner,
        isTrue,
      );
      prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getBool(PreferencesHelper.hideEmergencyAlertBannerKey),
        isTrue,
      );

      // Snackbar action restores banner and persists false.
      expect(find.text('Картку екстрених відключень приховано'), findsOneWidget);
      await tester.tap(find.text('Повернути'));
      await tester.pumpAndSettle();

      expect(find.byType(EmergencyAlertBanner), findsOneWidget);
      expect(
        container.read(homeNotifierProvider).hideEmergencyAlertBanner,
        isFalse,
      );
      prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getBool(PreferencesHelper.hideEmergencyAlertBannerKey),
        isFalse,
      );
    });

    testWidgets(
        'loadPreferencesAndData restores hideEmergencyAlertBanner from SharedPreferences',
        (tester) async {
      SharedPreferences.setMockInitialValues({
        'is_dark_mode': true,
        'selected_group': 'GPV2.1',
        'notification_groups': ['GPV2.1'],
        PreferencesHelper.hideEmergencyAlertBannerKey: true,
      });

      final container = await pumpHomeWithState(
        tester,
        const HomeState(
          isLoading: false,
          isEmergencyActive: true,
          hideEmergencyAlertBanner: false,
        ),
        reloadable: true,
      );

      await container
          .read(homeNotifierProvider.notifier)
          .loadPreferencesAndData(refreshSchedules: false);
      await tester.pump();

      expect(
        container.read(homeNotifierProvider).hideEmergencyAlertBanner,
        isTrue,
      );
      expect(find.byType(EmergencyAlertBanner), findsNothing);
    });
  });

  group('SettingsPage hide emergency alert banner switch', () {
    testWidgets('defaults to false, persists toggling on and off',
        (tester) async {
      tester.view.physicalSize = const Size(1200, 3000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(home: SettingsPage()),
        ),
      );
      await tester.pump();
      await tester.pumpAndSettle();

      final hideEmergencyTile = find.byKey(
        const ValueKey('hide_emergency_alert_banner_switch'),
      );
      expect(hideEmergencyTile, findsOneWidget);
      expect(tester.widget<SwitchListTile>(hideEmergencyTile).value, isFalse);

      // Toggle ON -> persists true.
      await tester.tap(hideEmergencyTile);
      await tester.pumpAndSettle();

      expect(tester.widget<SwitchListTile>(hideEmergencyTile).value, isTrue);
      var prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getBool(PreferencesHelper.hideEmergencyAlertBannerKey),
        isTrue,
      );

      // Toggle OFF -> persists false.
      await tester.tap(hideEmergencyTile);
      await tester.pumpAndSettle();

      expect(tester.widget<SwitchListTile>(hideEmergencyTile).value, isFalse);
      prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getBool(PreferencesHelper.hideEmergencyAlertBannerKey),
        isFalse,
      );
    });

    testWidgets('loads initial true value from SharedPreferences',
        (tester) async {
      SharedPreferences.setMockInitialValues({
        'is_dark_mode': true,
        'selected_group': 'GPV2.1',
        'notification_groups': ['GPV2.1'],
        PreferencesHelper.hideEmergencyAlertBannerKey: true,
      });

      tester.view.physicalSize = const Size(1200, 3000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(home: SettingsPage()),
        ),
      );
      await tester.pump();
      await tester.pumpAndSettle();

      final hideEmergencyTile = find.byKey(
        const ValueKey('hide_emergency_alert_banner_switch'),
      );
      expect(hideEmergencyTile, findsOneWidget);
      expect(tester.widget<SwitchListTile>(hideEmergencyTile).value, isTrue);
    });
  });
}
