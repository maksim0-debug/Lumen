import 'dart:io';
import '../helpers/idle_app_update_notifier.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumen/services/achievement_service.dart';
import 'package:lumen/models/address_models.dart';
import 'package:lumen/models/app_update_info.dart';
import 'package:lumen/models/dtek_region.dart';
import 'package:lumen/services/history_service.dart';
import 'package:lumen/ui/home_screen.dart';
import 'package:lumen/ui/state/home_notifier.dart';
import 'package:lumen/ui/state/app_update_notifier.dart';
import 'package:lumen/ui/widgets/home/countdown_card.dart';
import 'package:lumen/ui/widgets/home/data_source_toggle.dart';
import 'package:lumen/ui/widgets/home/emergency_alert_banner.dart';
import 'package:lumen/ui/widgets/home/house_status_card.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _TestPathProvider extends Fake
    with MockPlatformInterfaceMixin
    implements PathProviderPlatform {
  final String path;
  _TestPathProvider(this.path);

  @override
  Future<String?> getApplicationDocumentsPath() async => path;
}

class _LayoutHomeNotifier extends HomeNotifier {
  final bool monitoring;
  final bool emergency;
  final SavedAddress? activeAddress;
  final HouseOutageStatus? houseStatus;
  final bool alwaysShowHouseCard;
  _LayoutHomeNotifier({
    required this.monitoring,
    required this.emergency,
    this.activeAddress,
    this.houseStatus,
    this.alwaysShowHouseCard = false,
  });

  @override
  HomeState build() {
    super.build();
    return HomeState(
      isLoading: false,
      statusMessage: 'Оновлено ДТЕК: 08.10 20:42',
      powerMonitorEnabled: monitoring,
      isEmergencyActive: emergency,
      isEmergencyPossible: true,
      emergencyNoticeText: 'Повний текст повідомлення ДТЕК.',
      activeAddress: activeAddress,
      addressStatuses: activeAddress != null && houseStatus != null
          ? {activeAddress!.id: houseStatus!}
          : const {},
      alwaysShowHouseStatusCard: alwaysShowHouseCard,
    );
  }

  @override
  Future<void> loadPreferencesAndData({bool refreshSchedules = true}) async {}

  @override
  Future<void> initPowerMonitor() async {}

  @override
  Future<void> changeGroup(String? newGroup, {DtekRegion? region}) async {
    if (newGroup != null) {
      state = state.copyWith(
        currentRegion: region ?? state.currentRegion,
        currentGroup: newGroup,
      );
    }
  }
}

class _AvailableUpdateNotifier extends IdleAppUpdateNotifier {
  @override
  AppUpdateState build() => const AppUpdateState(
        status: AppUpdateStatus.available,
        updateInfo: AppUpdateInfo(
          currentVersion: '1.2.1',
          latestVersion: '1.3.0',
          releaseTitle: 'Lumen v1.3.0',
          releaseNotes: 'Release notes',
          releaseUrl:
              'https://github.com/maksim0-debug/Lumen/releases/tag/v1.3.0',
          hasUpdate: true,
        ),
      );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tempDir;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    tempDir = await Directory.systemTemp.createTemp('lumen_emergency_layout_');
    PathProviderPlatform.instance = _TestPathProvider(tempDir.path);
    await AchievementService().loadAllStates();
    // Complete the unrelated session achievement outside widget fake time so
    // repeated HomeScreen mounts do not leave an asynchronous SQLite timer.
    for (var session = 0; session < 5; session++) {
      await AchievementService().trackAppSession();
    }
  });

  tearDownAll(() async {
    await HistoryService().close();
    await tempDir.delete(recursive: true);
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('tray_manager'), (_) async => null);
  });

  Future<void> pumpHome(WidgetTester tester,
      {required TargetPlatform platform,
      required Size size,
      required bool monitoring,
      bool includeAppBar = false,
      bool availableUpdate = true,
      double textScale = 1,
      bool emergency = true,
      Brightness brightness = Brightness.dark}) async {
    tester.view.physicalSize = const Size(1000, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final container = ProviderContainer(overrides: [
      homeNotifierProvider.overrideWith(() =>
          _LayoutHomeNotifier(monitoring: monitoring, emergency: emergency)),
      appUpdateProvider.overrideWith(includeAppBar && availableUpdate
          ? _AvailableUpdateNotifier.new
          : IdleAppUpdateNotifier.new),
    ]);
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: ThemeData(brightness: brightness, platform: platform),
        home: const HomeScreen(),
      ),
    ));
    await tester.pump();
    // Keep body layout coverage isolated from the toolbar. Dedicated cases
    // below exercise the full toolbar with an available update.
    final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
    final body = scaffold.body!;
    tester.view.physicalSize = size;
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: ThemeData(brightness: brightness, platform: platform),
        home: Builder(
            builder: (context) => MediaQuery(
                  data: MediaQuery.of(context)
                      .copyWith(textScaler: TextScaler.linear(textScale)),
                  child:
                      includeAppBar ? const HomeScreen() : Scaffold(body: body),
                )),
      ),
    ));
    await tester.pump();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final width in [320.0, 375.0, 430.0]) {
    for (final availableUpdate in [false, true]) {
      for (final textScale in [1.0, 1.5, 2.0]) {
        for (final brightness in Brightness.values) {
          testWidgets(
              'home group arrow stays close at width $width update=$availableUpdate scale=$textScale $brightness',
              (tester) async {
            await pumpHome(tester,
                platform: TargetPlatform.android,
                size: Size(width, 812),
                monitoring: false,
                emergency: false,
                includeAppBar: true,
                availableUpdate: availableUpdate,
                textScale: textScale,
                brightness: brightness);
            final selector =
                find.byKey(const ValueKey('home_manual_queue_selector'));
            final label =
                find.descendant(of: selector, matching: find.byType(Text));
            final arrow = find.descendant(
                of: selector, matching: find.byIcon(Icons.arrow_drop_down));
            final labelRect = tester.getRect(label);
            final arrowRect = tester.getRect(arrow);
            expect(arrowRect.left - labelRect.right, closeTo(4, 0.1));
            expect(labelRect.width, greaterThan(0));
            expect(labelRect.left, greaterThanOrEqualTo(0));
            final refreshRect =
                tester.getRect(find.byTooltip('Оновити (R / F5)'));
            expect(arrowRect.right, lessThanOrEqualTo(refreshRect.left));
            for (final icon in [
              Icons.refresh,
              Icons.analytics_outlined,
              Icons.settings,
              if (availableUpdate) Icons.system_update_rounded
            ]) {
              final rect = tester.getRect(find.byIcon(icon));
              expect(rect.left, greaterThanOrEqualTo(0));
              expect(rect.right, lessThanOrEqualTo(width));
            }
            expect(find.text('NEW'),
                availableUpdate ? findsOneWidget : findsNothing);
            expect(tester.takeException(), isNull);
          });
        }
      }
    }
  }

  testWidgets('compact group selector opens and updates the selected group',
      (tester) async {
    await pumpHome(tester,
        platform: TargetPlatform.android,
        size: const Size(375, 812),
        monitoring: false,
        emergency: false,
        includeAppBar: true);
    final selector = find.byKey(const ValueKey('home_manual_queue_selector'));
    await tester.tap(selector);
    await tester.pumpAndSettle();
    final group = find.byKey(const ValueKey('queue_chip_krem_GPV3.1'));
    await tester.ensureVisible(group);
    await tester.tap(group);
    await tester.pumpAndSettle();
    expect(find.descendant(of: selector, matching: find.text('Група 3.1')),
        findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final width in [320.0, 375.0]) {
    testWidgets('home toolbar fits with an available update at width $width',
        (tester) async {
      await pumpHome(tester,
          platform: TargetPlatform.android,
          size: Size(width, 812),
          monitoring: false,
          textScale: 1.5,
          includeAppBar: true);
      expect(tester.takeException(), isNull);
      expect(find.byKey(const ValueKey('home_manual_queue_selector')),
          findsOneWidget);
      expect(find.byTooltip('Доступне оновлення Lumen v1.3.0'), findsOneWidget);
    });
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    for (final size in [
      const Size(320, 640),
      const Size(375, 812),
      const Size(430, 932),
      const Size(900, 430),
    ]) {
      for (final monitoring in [false, true]) {
        for (final brightness in Brightness.values) {
          testWidgets(
              'mobile notice follows update time: $platform $size monitoring=$monitoring $brightness',
              (tester) async {
            await pumpHome(tester,
                platform: platform,
                size: size,
                monitoring: monitoring,
                brightness: brightness);
            final banner = find.byType(EmergencyAlertBanner);
            expect(banner, findsOneWidget);
            final toggle =
                tester.widget<DataSourceToggle>(find.byType(DataSourceToggle));
            expect(toggle.leadingNotice, isNull);
            final updateRect =
                tester.getRect(find.text('Оновлено ДТЕК: 08.10 20:42'));
            final bannerRect = tester.getRect(banner);
            expect(bannerRect.top, greaterThanOrEqualTo(updateRect.bottom));
            expect(
                bannerRect.bottom,
                lessThanOrEqualTo(
                    tester.getTopLeft(find.byType(CountdownCard)).dy));
            expect(bannerRect.center.dx, closeTo(size.width / 2, 1));
            expect(bannerRect.left, greaterThanOrEqualTo(0));
            expect(bannerRect.right, lessThanOrEqualTo(size.width));
            expect(tester.takeException(), isNull);

            await tester.tap(banner);
            await tester.pumpAndSettle();
            expect(find.byType(AlertDialog), findsOneWidget);
            expect(
                tester.widget<SelectableText>(find.byType(SelectableText)).data,
                'Повний текст повідомлення ДТЕК.');
            await tester.tap(find.text('Закрити'));
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
          });
        }
      }
    }
  }

  for (final platform in [
    TargetPlatform.windows,
    TargetPlatform.linux,
    TargetPlatform.macOS,
  ]) {
    for (final width in [420.0, 886.0]) {
      for (final monitoring in [false, true]) {
        testWidgets(
            'desktop notice stays in toggle: $platform width=$width monitoring=$monitoring',
            (tester) async {
          await pumpHome(tester,
              platform: platform,
              size: Size(width, 800),
              monitoring: monitoring);
          expect(find.byType(EmergencyAlertBanner), findsOneWidget);
          expect(
              find.descendant(
                  of: find.byType(DataSourceToggle),
                  matching: find.byType(EmergencyAlertBanner)),
              findsOneWidget);
          expect(
              tester.getBottomLeft(find.byType(EmergencyAlertBanner)).dy,
              lessThanOrEqualTo(tester
                  .getTopLeft(find.text('Оновлено ДТЕК: 08.10 20:42'))
                  .dy));
          expect(tester.takeException(), isNull);
        });
      }
    }
  }

  testWidgets('inactive mobile notice leaves no banner', (tester) async {
    await pumpHome(tester,
        platform: TargetPlatform.android,
        size: const Size(375, 812),
        monitoring: true,
        emergency: false);
    expect(find.byType(EmergencyAlertBanner), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'HomeScreen hides normal house status card by default and shows it during emergency or when alwaysShow is enabled',
      (tester) async {
    const kyivAddress = SavedAddress(
      id: 'addr_kyiv_home',
      city: 'м. Київ',
      street: 'вул. Хрещатик',
      house: '10А',
      label: 'Дім',
      groups: ['GPV2.1'],
      preferredGroup: 'GPV2.1',
    );
    const powerOnStatus = HouseOutageStatus(
      city: 'м. Київ',
      street: 'вул. Хрещатик',
      house: '10А',
      kind: HouseOutageKind.powerOn,
      groups: ['GPV2.1'],
    );
    const emergencyStatus = HouseOutageStatus(
      city: 'м. Київ',
      street: 'вул. Хрещатик',
      house: '10А',
      kind: HouseOutageKind.emergencyRepair,
      subType: 'Аварійні ремонтні роботи',
      groups: ['GPV2.1'],
    );

    Future<void> pumpWithHouse({
      required HouseOutageStatus status,
      required bool alwaysShow,
    }) async {
      final container = ProviderContainer(overrides: [
        homeNotifierProvider.overrideWith(() => _LayoutHomeNotifier(
              monitoring: false,
              emergency: false,
              activeAddress: kyivAddress,
              houseStatus: status,
              alwaysShowHouseCard: alwaysShow,
            )),
        appUpdateProvider.overrideWith(IdleAppUpdateNotifier.new),
      ]);
      addTearDown(container.dispose);
      await tester.pumpWidget(UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: ThemeData.dark(),
          home: const HomeScreen(),
        ),
      ));
      await tester.pump();
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }

    // Default (alwaysShow: false) + powerOn -> hidden
    await pumpWithHouse(status: powerOnStatus, alwaysShow: false);
    expect(find.byType(HouseStatusCard), findsNothing);

    // Default (alwaysShow: false) + emergencyRepair -> visible
    await pumpWithHouse(status: emergencyStatus, alwaysShow: false);
    expect(find.byType(HouseStatusCard), findsOneWidget);
    expect(find.text('Аварійні ремонтні роботи'), findsOneWidget);

    // alwaysShow: true + powerOn -> visible
    await pumpWithHouse(status: powerOnStatus, alwaysShow: true);
    expect(find.byType(HouseStatusCard), findsOneWidget);
    expect(find.text('За даними ДТЕК світло у будинку є'), findsOneWidget);
  });
}
