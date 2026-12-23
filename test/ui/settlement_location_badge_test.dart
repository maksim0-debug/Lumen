import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumen/models/address_models.dart';
import 'package:lumen/models/dtek_region.dart';
import 'package:lumen/services/achievement_service.dart';
import 'package:lumen/services/history_service.dart';
import 'package:lumen/ui/home_screen.dart';
import 'package:lumen/ui/state/app_update_notifier.dart';
import 'package:lumen/ui/state/home_notifier.dart';
import 'package:lumen/ui/widgets/home/house_status_card.dart';
import 'package:lumen/utils/app_formatters.dart';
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

  group('AppFormatters settlement & location badge formatting', () {
    test('strips standard Ukrainian settlement prefixes and parentheticals', () {
      expect(AppFormatters.formatSettlementName('м. Біла Церква'), 'Біла Церква');
      expect(AppFormatters.formatSettlementName('м.Біла Церква'), 'Біла Церква');
      expect(AppFormatters.formatSettlementName('м. Бровари'), 'Бровари');
      expect(AppFormatters.formatSettlementName('с-ще Коцюбинське'), 'Коцюбинське');
      expect(AppFormatters.formatSettlementName('смт Козин'), 'Козин');
      expect(AppFormatters.formatSettlementName('смт. Ворзель'), 'Ворзель');
      expect(AppFormatters.formatSettlementName('с.Білогородка'), 'Білогородка');
      expect(AppFormatters.formatSettlementName('сел. Нове'), 'Нове');
      expect(AppFormatters.formatSettlementName('хут. Степовий'), 'Степовий');
      expect(AppFormatters.formatSettlementName('ст. Баришівка'), 'Баришівка');
      expect(
        AppFormatters.formatSettlementName('с. Калинівка (Броварський р-н)'),
        'Калинівка',
      );
    });

    test('preserves names starting with letters matching prefix abbreviations', () {
      expect(AppFormatters.formatSettlementName('Сквира'), 'Сквира');
      expect(AppFormatters.formatSettlementName('Славутич'), 'Славутич');
      expect(AppFormatters.formatSettlementName('Старі Петрівці'), 'Старі Петрівці');
      expect(AppFormatters.formatSettlementName('Миронівка'), 'Миронівка');
    });

    test('truncates long settlement names cleanly with ellipsis and trims stray punctuation', () {
      // Exact 16-char boundary stays intact.
      expect(
        AppFormatters.formatSettlementName('Велика Каратуль!', maxLength: 16),
        'Велика Каратуль!',
      );
      // 21 chars -> truncated to 16 runes including ellipsis.
      expect(
        AppFormatters.formatSettlementName('с. Софіївська Борщагівка'),
        'Софіївська Борщ…',
      );
      // Trailing space right before cutoff is trimmed cleanly.
      expect(
        AppFormatters.formatSettlementName('с. Петропавлівська Борщагівка'),
        'Петропавлівська…',
      );
      // Compact limit (14 chars) for dense cards.
      expect(
        AppFormatters.formatSettlementName(
          'с. Софіївська Борщагівка',
          maxLength: AppFormatters.compactSettlementBadgeMaxLength,
        ),
        'Софіївська Бо…',
      );
      // Stray dash/space trimmed before ellipsis.
      expect(
        AppFormatters.formatSettlementName('с. Нова - Буда', maxLength: 7),
        'Нова…',
      );
    });

    test('handles empty, prefix-only, and extreme maxLength boundary inputs', () {
      expect(AppFormatters.formatSettlementName(null), '');
      expect(AppFormatters.formatSettlementName(''), '');
      expect(AppFormatters.formatSettlementName('   '), '');
      expect(AppFormatters.formatSettlementName('м.'), '');
      expect(AppFormatters.formatSettlementName('с-ще'), '');
      expect(AppFormatters.formatSettlementName('м. Бровари', maxLength: 0), '');
      expect(AppFormatters.formatSettlementName('м. Бровари', maxLength: 1), '…');
      expect(
        AppFormatters.formatSettlementName('с. Софіївська Борщагівка', maxLength: null),
        'Софіївська Борщагівка',
      );
    });

    test('formatLocationBadge resolves Kyiv, Oblast settlements, and safe fallbacks', () {
      expect(
        AppFormatters.formatLocationBadge(region: DtekRegion.kem, city: 'м. Київ'),
        'Київ',
      );
      expect(
        AppFormatters.formatLocationBadge(region: DtekRegion.kem, city: ''),
        'Київ',
      );
      expect(
        AppFormatters.formatLocationBadge(
          region: DtekRegion.krem,
          city: 'м. Біла Церква',
        ),
        'Біла Церква',
      );
      expect(
        AppFormatters.formatLocationBadge(region: DtekRegion.krem, city: ''),
        'Обл.',
      );
      // Never mislead a KREM schedule as Kyiv city.
      expect(
        AppFormatters.formatLocationBadge(region: DtekRegion.krem, city: 'м. Київ'),
        'Обл.',
      );
    });

    test('formatGroupBadge supports custom settlement locationLabel', () {
      expect(
        AppFormatters.formatGroupBadge(
          'GPV2.1',
          region: DtekRegion.krem,
          locationLabel: 'Біла Церква',
          short: true,
        ),
        'Біла Церква · 2.1',
      );
      expect(
        AppFormatters.formatGroupBadge(
          'GPV2.1',
          region: DtekRegion.krem,
          locationLabel: 'Біла Церква',
        ),
        'Біла Церква · Група 2.1',
      );
      expect(
        AppFormatters.formatGroupBadge(
          'GPV2.1',
          region: DtekRegion.krem,
          locationLabel: '',
          short: true,
        ),
        'Обл. · 2.1',
      );
    });
  });

  group('SavedAddress.locationBadgeLabel', () {
    test('returns cleaned settlement for Oblast addresses with custom label or street', () {
      const labeled = SavedAddress(
        id: 'a1',
        region: DtekRegion.krem,
        city: 'м. Біла Церква',
        street: 'вул. Ярослава Мудрого',
        house: '10',
        label: 'Дім',
        groups: ['GPV2.1'],
        preferredGroup: 'GPV2.1',
      );
      expect(
        labeled.locationBadgeLabel(
          fallbackToRegionBadge: false,
          avoidDuplicateIn: labeled.displayTitle,
        ),
        'Біла Церква',
      );
      expect(
        labeled.locationBadgeLabel(
          fallbackToRegionBadge: true,
          avoidDuplicateIn: labeled.shortAddress,
        ),
        'Біла Церква',
      );
    });

    test('suppresses duplicate settlement for streetless village or matching custom label', () {
      const streetless = SavedAddress(
        id: 'a2',
        region: DtekRegion.krem,
        city: 'с. Петрівське',
        street: '',
        house: '5',
        groups: ['GPV2.1'],
        preferredGroup: 'GPV2.1',
      );
      expect(streetless.displayTitle, 'с. Петрівське, 5');
      expect(
        streetless.locationBadgeLabel(
          fallbackToRegionBadge: true,
          avoidDuplicateIn: streetless.displayTitle,
        ),
        'Обл.',
      );
      expect(
        streetless.locationBadgeLabel(
          fallbackToRegionBadge: false,
          avoidDuplicateIn: streetless.displayTitle,
        ),
        isNull,
      );

      const cityNamedLabel = SavedAddress(
        id: 'a3',
        region: DtekRegion.krem,
        city: 'м. Біла Церква',
        street: 'вул. Шевченка',
        house: '1',
        label: 'Біла Церква',
        groups: ['GPV2.1'],
        preferredGroup: 'GPV2.1',
      );
      expect(
        cityNamedLabel.locationBadgeLabel(
          fallbackToRegionBadge: true,
          avoidDuplicateIn: cityNamedLabel.displayTitle,
        ),
        'Обл.',
      );
      expect(
        cityNamedLabel.locationBadgeLabel(
          fallbackToRegionBadge: false,
          avoidDuplicateIn: cityNamedLabel.displayTitle,
        ),
        isNull,
      );
    });
  });

  group('HouseStatusCard settlement badge UI', () {
    testWidgets('shows Oblast settlement instead of Обл. when showRegionBadge is true', (tester) async {
      const addr = SavedAddress(
        id: 'bc_1',
        region: DtekRegion.krem,
        city: 'м. Біла Церква',
        street: 'вул. Ярослава Мудрого',
        house: '10',
        label: 'Дім',
        groups: ['GPV2.1'],
        preferredGroup: 'GPV2.1',
      );
      const status = HouseOutageStatus(
        region: DtekRegion.krem,
        city: 'м. Біла Церква',
        street: 'вул. Ярослава Мудрого',
        house: '10',
        kind: HouseOutageKind.powerOn,
        groups: ['GPV2.1'],
        updateTimestamp: '15:04 23.12.2026',
      );

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: HouseStatusCard(
            address: addr,
            status: status,
            currentGroup: 'GPV2.1',
            showRegionBadge: true,
            onTapDetails: () {},
            onManageAddresses: () {},
          ),
        ),
      ));

      expect(
        find.textContaining('вул. Ярослава Мудрого, 10 · Біла Церква · Група 2.1 · ДТЕК 15:04'),
        findsOneWidget,
      );
      expect(find.textContaining('Обл.'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('truncates long Oblast settlement and falls back to Обл. when streetless', (tester) async {
      const longAddr = SavedAddress(
        id: 'sb_1',
        region: DtekRegion.krem,
        city: 'с. Софіївська Борщагівка',
        street: 'вул. Миру',
        house: '5',
        groups: ['GPV2.1'],
        preferredGroup: 'GPV2.1',
      );
      const streetlessAddr = SavedAddress(
        id: 'pet_1',
        region: DtekRegion.krem,
        city: 'с. Петрівське',
        street: '',
        house: '5',
        groups: ['GPV2.1'],
        preferredGroup: 'GPV2.1',
      );

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              HouseStatusCard(
                address: longAddr,
                status: const HouseOutageStatus(
                  region: DtekRegion.krem,
                  city: 'с. Софіївська Борщагівка',
                  street: 'вул. Миру',
                  house: '5',
                  kind: HouseOutageKind.powerOn,
                  groups: ['GPV2.1'],
                ),
                currentGroup: 'GPV2.1',
                showRegionBadge: true,
                onTapDetails: () {},
                onManageAddresses: () {},
              ),
              HouseStatusCard(
                address: streetlessAddr,
                status: const HouseOutageStatus(
                  region: DtekRegion.krem,
                  city: 'с. Петрівське',
                  street: '',
                  house: '5',
                  kind: HouseOutageKind.powerOn,
                  groups: ['GPV2.1'],
                ),
                currentGroup: 'GPV2.1',
                showRegionBadge: true,
                onTapDetails: () {},
                onManageAddresses: () {},
              ),
            ],
          ),
        ),
      ));

      expect(find.textContaining('Софіївська Бо… · Група 2.1'), findsOneWidget);
      expect(find.textContaining('с. Петрівське, 5 · Обл. · Група 2.1'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('HomeScreen AppBar settlement subtitle', () {
    late Directory tempDir;

    setUpAll(() async {
      SharedPreferences.setMockInitialValues({});
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;
      tempDir = await Directory.systemTemp.createTemp('lumen_settlement_badge_');
      PathProviderPlatform.instance = _TestPathProvider(tempDir.path);
      await AchievementService().loadAllStates();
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

    Future<void> pumpHomeWithState(
      WidgetTester tester,
      HomeState state, {
      Size size = const Size(900, 700),
      double textScale = 1.0,
      TargetPlatform platform = TargetPlatform.android,
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final container = ProviderContainer(overrides: [
        homeNotifierProvider.overrideWith(() => _StubHomeNotifier(state)),
        appUpdateProvider.overrideWith(IdleAppUpdateNotifier.new),
      ]);
      addTearDown(container.dispose);

      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            theme: ThemeData(brightness: Brightness.dark, platform: platform),
            home: MediaQuery(
              data: MediaQueryData(
                size: size,
                textScaler: TextScaler.linear(textScale),
              ),
              child: const HomeScreen(),
            ),
          ),
        ),
      );
      await tester.pump();
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
      });
    }

    testWidgets('shows Oblast settlement name in AppBar instead of Обл.', (tester) async {
      const oblastAddr = SavedAddress(
        id: 'addr_bc',
        region: DtekRegion.krem,
        city: 'м. Біла Церква',
        street: 'вул. Ярослава Мудрого',
        house: '10',
        label: 'Дім',
        groups: ['GPV2.1'],
        preferredGroup: 'GPV2.1',
      );
      const kyivAddr = SavedAddress(
        id: 'addr_kyiv',
        region: DtekRegion.kem,
        city: 'м. Київ',
        street: 'вул. Хрещатик',
        house: '1',
        groups: ['GPV18.1'],
        preferredGroup: 'GPV18.1',
      );

      await pumpHomeWithState(
        tester,
        const HomeState(
          isLoading: false,
          currentRegion: DtekRegion.krem,
          currentGroup: 'GPV2.1',
          activeAddress: oblastAddr,
          savedAddresses: [oblastAddr, kyivAddr],
        ),
      );

      expect(
        find.byKey(const ValueKey('home_active_address_location_badge')),
        findsOneWidget,
      );
      expect(find.text('Біла Церква'), findsOneWidget);
      expect(find.text(' · 2.1'), findsOneWidget);
      expect(find.textContaining('Обл.'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('truncates long settlement and keeps queue suffix intact on narrow 320dp screen', (tester) async {
      const longAddr = SavedAddress(
        id: 'addr_sb',
        region: DtekRegion.krem,
        city: 'с. Софіївська Борщагівка',
        street: 'вул. Миру',
        house: '5',
        label: 'Дім',
        groups: ['GPV2.1'],
        preferredGroup: 'GPV2.1',
      );

      await pumpHomeWithState(
        tester,
        const HomeState(
          isLoading: false,
          currentRegion: DtekRegion.krem,
          currentGroup: 'GPV2.1',
          activeAddress: longAddr,
          savedAddresses: [longAddr],
        ),
        size: const Size(320, 640),
        textScale: 1.5,
      );

      expect(find.text('Софіївська Борщ…'), findsOneWidget);
      expect(find.text(' · 2.1'), findsOneWidget);
      final tooltip = tester.widget<Tooltip>(find.byType(Tooltip).first);
      expect(tooltip.message, longAddr.fullAddress);
      expect(tester.takeException(), isNull);
    });

    testWidgets('shows settlement with без черги when active address has no group', (tester) async {
      const noGroupAddr = SavedAddress(
        id: 'addr_ng',
        region: DtekRegion.krem,
        city: 'м. Ірпінь',
        street: 'вул. Соборна',
        house: '1',
        label: 'Робота',
        groups: [],
        preferredGroup: '',
      );

      await pumpHomeWithState(
        tester,
        const HomeState(
          isLoading: false,
          currentRegion: DtekRegion.krem,
          currentGroup: '',
          activeAddress: noGroupAddr,
          savedAddresses: [noGroupAddr],
        ),
      );

      expect(find.text('Ірпінь'), findsOneWidget);
      expect(find.text(' · без черги'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('falls back to Обл. in manual queue mode without an active address', (tester) async {
      const kyivAddr = SavedAddress(
        id: 'addr_kyiv',
        region: DtekRegion.kem,
        city: 'м. Київ',
        street: 'вул. Хрещатик',
        house: '1',
        groups: ['GPV18.1'],
        preferredGroup: 'GPV18.1',
      );

      await pumpHomeWithState(
        tester,
        const HomeState(
          isLoading: false,
          currentRegion: DtekRegion.krem,
          currentGroup: 'GPV2.1',
          activeAddress: null,
          savedAddresses: [kyivAddr],
        ),
      );

      expect(find.text('Обл. · 2.1'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}
