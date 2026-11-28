import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumen/models/address_models.dart';
import 'package:lumen/services/achievement_service.dart';
import 'package:lumen/services/app_info_service.dart';
import 'package:lumen/services/history_service.dart';
import 'package:lumen/services/power_monitor_service.dart';
import 'package:lumen/services/preferences_helper.dart';
import 'package:lumen/ui/home_screen.dart';
import 'package:lumen/ui/settings_page.dart';
import 'package:lumen/ui/state/app_update_notifier.dart';
import 'package:lumen/ui/state/home_notifier.dart';
import 'package:lumen/ui/widgets/home/house_status_card.dart';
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;
  final originalPathProvider = PathProviderPlatform.instance;

  const kyivAddress = SavedAddress(
    id: 'addr_kyiv',
    city: 'м. Київ',
    street: 'вул. Хрещатик',
    house: '10А',
    label: 'Дім',
    groups: ['GPV2.1'],
    preferredGroup: 'GPV2.1',
  );

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    tempDir =
        await Directory.systemTemp.createTemp('lumen_house_card_visibility_');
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
        version: '1.4.0',
        buildNumber: '15',
        buildSignature: '',
      ),
    );
  });

  tearDown(() {
    AppInfoService.setMockPackageInfo(null);
    PowerMonitorService().stopPolling();
  });

  Future<void> pumpHomeWithState(
    WidgetTester tester,
    HomeState homeState,
  ) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final container = ProviderContainer(overrides: [
      homeNotifierProvider.overrideWith(() => _StubHomeNotifier(homeState)),
      appUpdateProvider.overrideWith(IdleAppUpdateNotifier.new),
    ]);
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(home: HomeScreen()),
      ),
    );
    await tester.pump();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  group('HomeScreen HouseStatusCard visibility', () {
    testWidgets('hides powerOn card by default when alwaysShow is false',
        (tester) async {
      await pumpHomeWithState(
        tester,
        HomeState(
          isLoading: false,
          activeAddress: kyivAddress,
          alwaysShowHouseStatusCard: false,
          addressStatuses: {
            kyivAddress.id: const HouseOutageStatus(
              city: 'м. Київ',
              street: 'вул. Хрещатик',
              house: '10А',
              kind: HouseOutageKind.powerOn,
              groups: ['GPV2.1'],
            ),
          },
        ),
      );

      expect(find.byType(HouseStatusCard), findsNothing);
      expect(find.text('За даними ДТЕК світло у будинку є'), findsNothing);
    });

    testWidgets('shows card on emergencyRepair even when alwaysShow is false',
        (tester) async {
      await pumpHomeWithState(
        tester,
        HomeState(
          isLoading: false,
          activeAddress: kyivAddress,
          alwaysShowHouseStatusCard: false,
          addressStatuses: {
            kyivAddress.id: const HouseOutageStatus(
              city: 'м. Київ',
              street: 'вул. Хрещатик',
              house: '10А',
              kind: HouseOutageKind.emergencyRepair,
              subType: 'Аварійні ремонтні роботи',
              groups: ['GPV2.1'],
            ),
          },
        ),
      );

      expect(find.byType(HouseStatusCard), findsOneWidget);
      expect(find.text('Аварійні ремонтні роботи'), findsOneWidget);
    });

    testWidgets('shows powerOn card when alwaysShowHouseStatusCard is true',
        (tester) async {
      await pumpHomeWithState(
        tester,
        HomeState(
          isLoading: false,
          activeAddress: kyivAddress,
          alwaysShowHouseStatusCard: true,
          addressStatuses: {
            kyivAddress.id: const HouseOutageStatus(
              city: 'м. Київ',
              street: 'вул. Хрещатик',
              house: '10А',
              kind: HouseOutageKind.powerOn,
              groups: ['GPV2.1'],
            ),
          },
        ),
      );

      expect(find.byType(HouseStatusCard), findsOneWidget);
      expect(find.text('За даними ДТЕК світло у будинку є'), findsOneWidget);
    });
  });

  group('SettingsPage always-show house status switch', () {
    testWidgets(
        'defaults to false, warns on enable, persists on confirm, and cancels safely',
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

      final alwaysShowTile = find.byKey(
        const ValueKey('always_show_house_status_card_switch'),
      );
      expect(alwaysShowTile, findsOneWidget);
      expect(tester.widget<SwitchListTile>(alwaysShowTile).value, isFalse);

      // Tapping ON shows the warning dialog about unreliable DTEK data.
      await tester.tap(alwaysShowTile);
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsOneWidget);
      expect(find.textContaining('ДТЕК'), findsWidgets);

      // Canceling keeps it OFF and does not persist true.
      await tester.tap(find.text('Скасувати'));
      await tester.pumpAndSettle();

      expect(tester.widget<SwitchListTile>(alwaysShowTile).value, isFalse);
      var prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getBool(PreferencesHelper.alwaysShowHouseStatusCardKey),
        isNot(true),
      );

      // Tapping ON again and confirming persists true.
      await tester.tap(alwaysShowTile);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Увімкнути все одно'));
      await tester.pumpAndSettle();

      expect(tester.widget<SwitchListTile>(alwaysShowTile).value, isTrue);
      prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getBool(PreferencesHelper.alwaysShowHouseStatusCardKey),
        isTrue,
      );

      // Tapping OFF disables immediately without a dialog.
      await tester.tap(alwaysShowTile);
      await tester.pumpAndSettle();

      expect(find.byType(AlertDialog), findsNothing);
      expect(tester.widget<SwitchListTile>(alwaysShowTile).value, isFalse);
      prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getBool(PreferencesHelper.alwaysShowHouseStatusCardKey),
        isFalse,
      );

      // Enabling complete hiding disables the always-show switch.
      final hideTile = find.byKey(
        const ValueKey('hide_house_status_card_switch'),
      );
      await tester.tap(hideTile);
      await tester.pumpAndSettle();

      expect(tester.widget<SwitchListTile>(alwaysShowTile).onChanged, isNull);
    });
  });
}
