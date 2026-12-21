import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumen/models/address_models.dart';
import 'package:lumen/models/dtek_region.dart';
import 'package:lumen/services/dtek_address_service.dart';
import 'package:lumen/ui/dialogs/add_address_dialog.dart';
import 'package:lumen/ui/dialogs/house_notice_dialog.dart';
import 'package:lumen/ui/widgets/home/house_status_card.dart';

void main() {
  const sampleAddress = SavedAddress(
    id: 'addr_home',
    city: 'м. Київ',
    street: 'вул. Хрещатик',
    house: '10А',
    label: 'Дім',
    groups: ['GPV2.1'],
    preferredGroup: 'GPV2.1',
  );

  group('HouseStatusCard Widget Tests', () {
    testWidgets('shows slim prompt when no address is selected', (tester) async {
      var tapped = false;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: HouseStatusCard(
            address: null,
            status: null,
            currentGroup: 'GPV2.1',
            onTapDetails: () {},
            onManageAddresses: () => tapped = true,
          ),
        ),
      ));

      expect(find.text('Додати свою адресу'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('house_status_add_address_prompt')));
      expect(tapped, isTrue);
    });

    testWidgets('shows powerOn with regional emergency contrast note', (tester) async {
      const status = HouseOutageStatus(
        city: 'м. Київ',
        street: 'вул. Хрещатик',
        house: '10А',
        kind: HouseOutageKind.powerOn,
        groups: ['GPV2.1'],
        updateTimestamp: '22:19 27.11.2026',
        fullDtekMessage: 'Якщо в даний момент у вас відсутнє світло...',
      );

      await tester.pumpWidget(MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: HouseStatusCard(
            address: sampleAddress,
            status: status,
            currentGroup: 'GPV2.1',
            isRegionalEmergencyActive: true,
            isRegionalEmergencyPossible: false,
            onTapDetails: () {},
            onManageAddresses: () {},
          ),
        ),
      ));

      expect(find.text('За даними ДТЕК світло у будинку є'), findsOneWidget);
      expect(
        find.textContaining('В області діють екстрені відключення, але для вашого будинку'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('shows local emergency repair without regional emergency and fits narrow 320dp screen', (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const status = HouseOutageStatus(
        city: 'м. Київ',
        street: 'вул. Хрещатик',
        house: '10А',
        kind: HouseOutageKind.emergencyRepair,
        rawType: '2',
        subType: 'Аварійні ремонтні роботи',
        startDate: '19:00 27.11.2026',
        endDate: '22:57 27.11.2026',
        groups: ['GPV2.1'],
        updateTimestamp: '22:19 27.11.2026',
        fullDtekMessage: 'За вашою адресою в даний момент відсутня електроенергія',
      );

      await tester.pumpWidget(MaterialApp(
        theme: ThemeData.dark(),
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.5)),
          child: Scaffold(
            body: HouseStatusCard(
              address: sampleAddress,
              status: status,
              currentGroup: 'GPV2.1',
              isRegionalEmergencyActive: false,
              onTapDetails: () {},
              onManageAddresses: () {},
            ),
          ),
        ),
      ));

      expect(find.text('Аварійні ремонтні роботи'), findsOneWidget);
      expect(find.textContaining('до 22:57'), findsOneWidget);
      expect(
        find.textContaining('Локальне аварійне відключення'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('renders multi-group chips and invokes onSelectGroup', (tester) async {
      String? pickedGroup;
      const multiAddr = SavedAddress(
        id: 'addr_multi',
        city: 'м. Київ',
        street: 'вул. Шевченка',
        house: '12',
        groups: ['GPV6.1', 'GPV1.2', 'GPV4.2'],
        preferredGroup: 'GPV6.1',
      );

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: HouseStatusCard(
            address: multiAddr,
            status: const HouseOutageStatus(
              city: 'м. Київ',
              street: 'вул. Шевченка',
              house: '12',
              kind: HouseOutageKind.powerOn,
              groups: ['GPV6.1', 'GPV1.2', 'GPV4.2'],
            ),
            currentGroup: 'GPV6.1',
            onTapDetails: () {},
            onManageAddresses: () {},
            onSelectGroup: (g) => pickedGroup = g,
          ),
        ),
      ));

      await tester.tap(find.text('Група 4.2'));
      expect(pickedGroup, 'GPV4.2');
    });

    testWidgets('invokes onLongPress on active card', (tester) async {
      var longPressed = false;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: HouseStatusCard(
            address: sampleAddress,
            status: const HouseOutageStatus(
              city: 'м. Київ',
              street: 'вул. Хрещатик',
              house: '10А',
              kind: HouseOutageKind.powerOn,
              groups: ['GPV2.1'],
            ),
            currentGroup: 'GPV2.1',
            onTapDetails: () {},
            onManageAddresses: () {},
            onLongPress: () => longPressed = true,
          ),
        ),
      ));

      await tester.longPress(find.byKey(const ValueKey('house_status_active_card')));
      expect(longPressed, isTrue);
    });
  });

  group('HouseNoticeDialog Widget Tests', () {
    testWidgets('keeps action buttons on a single compact row on narrow phone screens', (tester) async {
      tester.view.physicalSize = const Size(360, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const status = HouseOutageStatus(
        city: 'м. Київ',
        street: 'вул. Хрещатик',
        house: '10А',
        kind: HouseOutageKind.powerOn,
        groups: ['GPV2.1'],
        updateTimestamp: '00:47 28.11.2026',
        fullDtekMessage: 'Якщо в даний момент у вас відсутнє світло...',
      );

      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: ElevatedButton(
              onPressed: () => HouseNoticeDialog.show(
                context,
                address: sampleAddress,
                status: status,
                onRefresh: () {},
                onManageAddresses: () {},
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ));

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      final copyPos = tester.getCenter(find.byTooltip('Копіювати'));
      final refreshPos = tester.getCenter(find.byTooltip('Оновити'));
      final addressesPos = tester.getCenter(find.text('Адреси'));
      final closePos = tester.getCenter(find.text('Закрити'));

      expect((copyPos.dy - refreshPos.dy).abs(), lessThan(4));
      expect((copyPos.dy - addressesPos.dy).abs(), lessThan(4));
      expect((copyPos.dy - closePos.dy).abs(), lessThan(4));
      expect(tester.takeException(), isNull);
    });

    testWidgets('displays verbatim DTEK house notice and regional notice together', (tester) async {
      const status = HouseOutageStatus(
        city: 'м. Київ',
        street: 'вул. Хрещатик',
        house: '10А',
        kind: HouseOutageKind.emergencyRepair,
        rawType: '2',
        subType: 'Аварійні ремонтні роботи',
        startDate: '19:00 27.11.2026',
        endDate: '22:57 27.11.2026',
        groups: ['GPV2.1'],
        updateTimestamp: '22:19 27.11.2026',
        fullDtekMessage: 'За вашою адресою в даний момент відсутня електроенергія\nПричина: Аварійні ремонтні роботи',
      );

      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: ElevatedButton(
              onPressed: () => HouseNoticeDialog.show(
                context,
                address: sampleAddress,
                status: status,
                isRegionalEmergencyActive: true,
                regionalEmergencyNoticeText: 'В області діють екстрені відключення.',
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ));

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      expect(find.text('Повідомлення сайту ДТЕК для вашого будинку'), findsOneWidget);
      expect(find.textContaining('Причина: Аварійні ремонтні роботи'), findsWidgets);
      expect(find.text('В області діють екстрені відключення.'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });

  group('AddAddressDialog Wizard Tests', () {
    testWidgets('completes City -> Street -> House -> Confirm flow and returns SavedAddress', (tester) async {
      final mockService = DtekAddressService.forTesting(
        webViewExecutor: ({city, street, includeStreets = false}) async {
          if (city == null) {
            return const DtekWebViewAddressResponse(
              streets: {
                'м. Київ': ['вул. Хрещатик', 'вул. Шевченка'],
                'м. Бровари': ['вул. Київська'],
              },
            );
          }
          return const DtekWebViewAddressResponse(
            homeNumJson: {
              'result': true,
              'updateTimestamp': '22:19 27.11.2026',
              'data': {
                '10А': {
                  'sub_type': 'Аварійні ремонтні роботи',
                  'start_date': '19:00 27.11.2026',
                  'end_date': '22:57 27.11.2026',
                  'type': '2',
                  'sub_type_reason': ['GPV2.1'],
                },
              },
            },
          );
        },
      );

      AddedAddressResult? result;
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: ElevatedButton(
              onPressed: () async {
                result = await AddAddressDialog.show(
                  context,
                  addressService: mockService,
                );
              },
              child: const Text('Add'),
            ),
          ),
        ),
      ));

      await tester.tap(find.text('Add'));
      await tester.pumpAndSettle();

      // Step 1: City — duplicate KREM 'м. Київ' must not appear under Oblast.
      expect(find.text('м. Київ'), findsOneWidget);
      await tester.tap(find.text('м. Бровари'));
      await tester.pumpAndSettle();

      // Step 2: Street
      await tester.tap(find.text('вул. Київська'));
      await tester.pumpAndSettle();

      // Step 3: House
      await tester.tap(find.text('Буд. 10А'));
      await tester.pumpAndSettle();

      // Step 4: Confirm with preset label
      await tester.tap(find.text('Дім'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Зберегти адресу'));
      await tester.pumpAndSettle();

      expect(result, isNotNull);
      expect(result!.address.city, 'м. Бровари');
      expect(result!.address.street, 'вул. Київська');
      expect(result!.address.house, '10А');
      expect(result!.address.label, 'Дім');
      expect(result!.address.groups, ['GPV2.1']);
      expect(result!.initialStatus?.kind, HouseOutageKind.emergencyRepair);
    });

    DtekAddressService buildCatalogService({
      Map<String, List<String>>? streets,
      Map<String, dynamic>? homeNumData,
      VoidCallback? onCatalogFetch,
    }) {
      return DtekAddressService.forTesting(
        webViewExecutor: ({city, street, includeStreets = false}) async {
          if (city == null) {
            onCatalogFetch?.call();
            return DtekWebViewAddressResponse(
              streets: streets ??
                  const {
                    'м. Біла Церква': [
                      'вул. Ярослава Мудрого',
                      'вул. Леваневського',
                    ],
                    'м. Бровари': ['вул. Київська'],
                    'м. Ірпінь': ['вул. Соборна'],
                    'с. Мале': [''],
                  },
            );
          }
          return DtekWebViewAddressResponse(
            homeNumJson: {
              'result': true,
              'updateTimestamp': '22:19 27.11.2026',
              'data': homeNumData ??
                  const {
                    '10': {
                      'sub_type': '',
                      'start_date': '',
                      'end_date': '',
                      'type': '',
                      'sub_type_reason': ['GPV2.1'],
                    },
                  },
            },
          );
        },
      );
    }

    testWidgets('skips city picker when initialCity matches catalog and allows Back and Change link', (tester) async {
      var catalogFetches = 0;
      final mockService = buildCatalogService(
        onCatalogFetch: () => catalogFetches++,
      );

      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: ElevatedButton(
              onPressed: () => AddAddressDialog.show(
                context,
                addressService: mockService,
                initialCity: 'м. біла церква',
                recentCities: const ['м. Біла Церква'],
                recentCitiesLabel: 'Ваше місто',
              ),
              child: const Text('Add'),
            ),
          ),
        ),
      ));

      await tester.tap(find.text('Add'));
      await tester.pumpAndSettle();

      // Opens directly on the street picker with breadcrumb and active Back button.
      expect(find.text('Оберіть вулицю'), findsOneWidget);
      expect(find.text('м. Біла Церква'), findsOneWidget);
      expect(find.text('Змінити'), findsOneWidget);
      expect(find.text('вул. Ярослава Мудрого'), findsOneWidget);

      // Back button returns to full city list with a neutral shortcut chip (no selected checkmark).
      await tester.tap(find.byTooltip('Назад'));
      await tester.pumpAndSettle();
      expect(find.text('Оберіть населений пункт'), findsOneWidget);
      expect(find.text('Ваше місто'), findsOneWidget);
      expect(find.text('Усі населені пункти'), findsOneWidget);
      expect(find.widgetWithText(ActionChip, 'м. Біла Церква'), findsOneWidget);
      expect(find.byIcon(Icons.check_rounded), findsNothing);
      final chip = tester.widget<ActionChip>(
        find.widgetWithText(ActionChip, 'м. Біла Церква'),
      );
      expect(chip.backgroundColor, isNull);
      expect(chip.side, isNull);

      // Manual refresh on city step must NOT auto-jump back into streets.
      await tester.tap(find.byTooltip('Оновити довідник ДТЕК'));
      await tester.pumpAndSettle();
      expect(catalogFetches, 2);
      expect(find.text('Оберіть населений пункт'), findsOneWidget);

      // Picking city again and clicking inline "Змінити" link also returns to city step.
      await tester.tap(find.widgetWithText(ActionChip, 'м. Біла Церква'));
      await tester.pumpAndSettle();
      expect(find.text('Оберіть вулицю'), findsOneWidget);
      await tester.tap(find.text('Змінити'));
      await tester.pumpAndSettle();
      expect(find.text('Оберіть населений пункт'), findsOneWidget);
    });

    testWidgets('shows pinned recent city chips on multi-city start and hides them while searching', (tester) async {
      final mockService = buildCatalogService();

      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: ElevatedButton(
              onPressed: () => AddAddressDialog.show(
                context,
                addressService: mockService,
                initialCity: null,
                recentCities: const ['м. Бровари', 'м. Біла Церква', 'м. Неіснуюче'],
                recentCitiesLabel: 'Ваші міста',
              ),
              child: const Text('Add'),
            ),
          ),
        ),
      ));

      await tester.tap(find.text('Add'));
      await tester.pumpAndSettle();

      expect(find.text('Оберіть населений пункт'), findsOneWidget);
      expect(find.text('Ваші міста'), findsOneWidget);
      expect(find.widgetWithText(ActionChip, 'м. Бровари'), findsOneWidget);
      expect(find.widgetWithText(ActionChip, 'м. Біла Церква'), findsOneWidget);
      expect(find.widgetWithText(ActionChip, 'м. Неіснуюче'), findsNothing);

      // Searching hides pinned chips and section divider header so results have full vertical space.
      await tester.enterText(find.byType(TextField), 'Ірпінь');
      await tester.pumpAndSettle();
      expect(find.text('Ваші міста'), findsNothing);
      expect(find.text('Усі населені пункти'), findsNothing);
      expect(find.text('м. Ірпінь'), findsOneWidget);

      // Clearing search restores chips, and tapping a chip opens its street step.
      await tester.tap(find.byIcon(Icons.clear_rounded));
      await tester.pumpAndSettle();
      expect(find.text('Ваші міста'), findsOneWidget);
      expect(find.text('Усі населені пункти'), findsOneWidget);
      await tester.tap(find.widgetWithText(ActionChip, 'м. Бровари'));
      await tester.pumpAndSettle();
      expect(find.text('Оберіть вулицю'), findsOneWidget);
      expect(find.text('вул. Київська'), findsOneWidget);

      // Returning back to city list keeps all shortcut chips neutral with no lingering selection mark.
      await tester.tap(find.byTooltip('Назад'));
      await tester.pumpAndSettle();
      expect(find.text('Оберіть населений пункт'), findsOneWidget);
      expect(find.byIcon(Icons.check_rounded), findsNothing);
    });

    testWidgets('falls back to city picker when initialCity is missing from catalog', (tester) async {
      final mockService = buildCatalogService();

      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: ElevatedButton(
              onPressed: () => AddAddressDialog.show(
                context,
                addressService: mockService,
                initialCity: 'м. Стара Назва',
                recentCities: const ['м. Стара Назва'],
              ),
              child: const Text('Add'),
            ),
          ),
        ),
      ));

      await tester.tap(find.text('Add'));
      await tester.pumpAndSettle();

      expect(find.text('Оберіть населений пункт'), findsOneWidget);
      expect(find.byType(ActionChip), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('skips straight to house step for single-placeholder village and Back returns to city step', (tester) async {
      final mockService = buildCatalogService();

      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: ElevatedButton(
              onPressed: () => AddAddressDialog.show(
                context,
                addressService: mockService,
                initialCity: 'с. Мале',
                recentCities: const ['с. Мале'],
              ),
              child: const Text('Add'),
            ),
          ),
        ),
      ));

      await tester.tap(find.text('Add'));
      await tester.pumpAndSettle();

      expect(find.text('Оберіть будинок'), findsOneWidget);
      expect(find.text('с. Мале'), findsOneWidget);
      expect(find.text('Змінити'), findsOneWidget);
      await tester.tap(find.byTooltip('Назад'));
      await tester.pumpAndSettle();
      expect(find.text('Оберіть населений пункт'), findsOneWidget);
    });

    testWidgets('auto-selected street header fits narrow 320dp screen with 1.5x text scale', (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final mockService = buildCatalogService(
        streets: const {
          'с. Петропавлівська Борщагівка': ['вул. Соборна'],
        },
      );

      await tester.pumpWidget(MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.5)),
          child: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () => AddAddressDialog.show(
                  context,
                  addressService: mockService,
                  initialCity: 'с. Петропавлівська Борщагівка',
                  recentCities: const ['с. Петропавлівська Борщагівка'],
                ),
                child: const Text('Add'),
              ),
            ),
          ),
        ),
      ));

      await tester.tap(find.text('Add'));
      await tester.pumpAndSettle();

      expect(find.text('Оберіть вулицю'), findsOneWidget);
      expect(find.text('Змінити'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'ranks major cities first, puts TG outcasts at bottom, and orders matches by tier',
      (tester) async {
        final mockService = buildCatalogService(
          streets: const {
            'Фурсівська ТГ': ['Без вулиці'],
            'Броварська ТГ': ['Без вулиці'],
            'с. Абрамівка': ['вул. Садова'],
            'м. Бровари': ['вул. Київська'],
            'м. Біла Церква': ['вул. Ярослава Мудрого'],
          },
        );

        await tester.pumpWidget(MaterialApp(
          home: Scaffold(body: AddAddressDialog(addressService: mockService)),
        ));
        await tester.pumpAndSettle();

        expect(find.text('Великі міста'), findsOneWidget);
        expect(find.text('Інші населені пункти'), findsOneWidget);
        expect(find.text('Громади та службові записи'), findsOneWidget);

        final bcTop = tester.getRect(find.text('м. Біла Церква')).top;
        final brTop = tester.getRect(find.text('м. Бровари')).top;
        final villageTop = tester.getRect(find.text('с. Абрамівка')).top;
        final tgTop = tester.getRect(find.text('Броварська ТГ')).top;
        expect(bcTop, lessThan(brTop));
        expect(brTop, lessThan(villageTop));
        expect(villageTop, lessThan(tgTop));

        // While searching, headers hide and city appears ahead of matching TG.
        await tester.enterText(find.byType(TextField), 'Бровар');
        await tester.pumpAndSettle();
        expect(find.text('Великі міста'), findsNothing);
        expect(find.text('Громади та службові записи'), findsNothing);
        expect(
          tester.getRect(find.text('м. Бровари')).top,
          lessThan(tester.getRect(find.text('Броварська ТГ')).top),
        );
      },
    );

    testWidgets(
      'skips Без вулиці step, hides placeholder label, and omits Буд. prefix for technical codes',
      (tester) async {
        final mockService = buildCatalogService(
          streets: const {
            'Калинівська ТГ': ['Без вулиці'],
          },
          homeNumData: const {
            '0112': {
              'sub_type': 'Стабілізаційне відключення (Згідно графіку погодинних відключень)',
              'start_date': '20:39 21.12.2026',
              'end_date': '00:00 22.12.2026',
              'type': '2',
              'sub_type_reason': ['GPV1.1'],
            },
            ':0082': {
              'sub_type': '',
              'start_date': '',
              'end_date': '',
              'type': '',
              'sub_type_reason': ['GPV1.2'],
            },
            '28/Б': {
              'sub_type': '',
              'start_date': '',
              'end_date': '',
              'type': '',
              'sub_type_reason': ['GPV2.1'],
            },
          },
        );

        AddedAddressResult? result;
        await tester.pumpWidget(MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () async {
                  result = await AddAddressDialog.show(
                    context,
                    addressService: mockService,
                  );
                },
                child: const Text('Add'),
              ),
            ),
          ),
        ));

        await tester.tap(find.text('Add'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Калинівська ТГ'));
        await tester.pumpAndSettle();

        // Skips street step directly to house picker and hides "Без вулиці".
        expect(find.text('Оберіть будинок'), findsOneWidget);
        expect(find.textContaining('Без вулиці'), findsNothing);
        expect(find.text('Змінити'), findsOneWidget);

        // Technical codes omit "Буд. " prefix; regular house keeps it.
        expect(find.text('0112'), findsOneWidget);
        expect(find.text('Буд. 0112'), findsNothing);
        expect(find.text(':0082'), findsOneWidget);
        expect(find.text('Буд. :0082'), findsNothing);
        expect(find.text('Буд. 28/Б'), findsOneWidget);

        // Pick technical code and confirm: no "Без вулиці" and no "буд. " prefix.
        await tester.tap(find.text('0112'));
        await tester.pumpAndSettle();
        expect(find.text('Підтвердження адреси'), findsOneWidget);
        expect(find.textContaining('Без вулиці'), findsNothing);
        expect(find.textContaining('буд. 0112'), findsNothing);
        expect(find.text('Калинівська ТГ, 0112'), findsOneWidget);

        await tester.tap(find.text('Зберегти адресу'));
        await tester.pumpAndSettle();
        expect(result, isNotNull);
        expect(result!.address.city, 'Калинівська ТГ');
        expect(result!.address.street, 'Без вулиці');
        expect(result!.address.house, '0112');
        expect(result!.address.fullAddress, 'Калинівська ТГ, 0112');
      },
    );

    testWidgets(
      'shows honest empty state when DTEK returns zero houses for a placeholder settlement',
      (tester) async {
        var houseFetches = 0;
        final mockService = DtekAddressService.forTesting(
          webViewExecutor: ({city, street, includeStreets = false}) async {
            if (city == null) {
              return const DtekWebViewAddressResponse(
                streets: {
                  'Фурсівська ТГ': ['Без вулиці'],
                },
              );
            }
            houseFetches++;
            return const DtekWebViewAddressResponse(
              homeNumJson: {'result': true, 'data': <dynamic>[]},
            );
          },
        );

        await tester.pumpWidget(MaterialApp(
          home: Scaffold(body: AddAddressDialog(addressService: mockService)),
        ));
        await tester.pumpAndSettle();

        await tester.tap(find.text('Фурсівська ТГ'));
        await tester.pumpAndSettle();

        expect(houseFetches, 1);
        expect(find.text('Оберіть будинок'), findsOneWidget);
        expect(find.textContaining('не надає будинків'), findsOneWidget);
        expect(find.text('Будинок не знайдено'), findsNothing);

        await tester.tap(find.text('Оновити'));
        await tester.pumpAndSettle();
        expect(houseFetches, 2);

        await tester.tap(find.text('Змінити населений пункт'));
        await tester.pumpAndSettle();
        expect(find.text('Оберіть населений пункт'), findsOneWidget);
      },
    );

    testWidgets(
      'mixed TG keeps street step with real street above Без вулиці',
      (tester) async {
        final mockService = buildCatalogService(
          streets: const {
            'Ірпінська ТГ': ['Без вулиці', 'Індустріальна'],
          },
        );

        await tester.pumpWidget(MaterialApp(
          home: Scaffold(body: AddAddressDialog(addressService: mockService)),
        ));
        await tester.pumpAndSettle();

        await tester.tap(find.text('Ірпінська ТГ'));
        await tester.pumpAndSettle();

        expect(find.text('Оберіть вулицю'), findsOneWidget);
        expect(
          tester.getRect(find.text('Індустріальна')).top,
          lessThan(tester.getRect(find.text('Без вулиці')).top),
        );
      },
    );

    testWidgets(
      'hides duplicate KREM м. Київ entry and recent chip while keeping pinned KEM м. Київ and other matches',
      (tester) async {
        final mockService = buildCatalogService(
          streets: const {
            'м. Київ': ['вул. Берковецька', 'вул. Стеценка'],
            'с. Київське': ['вул. Миру'],
            'м. Бровари': ['вул. Київська'],
          },
        );

        await tester.pumpWidget(MaterialApp(
          home: Scaffold(
            body: AddAddressDialog(
              addressService: mockService,
              initialCity: 'м. Київ',
              initialRegion: DtekRegion.krem,
              recentCities: const ['м. Київ', 'м. Бровари'],
            ),
          ),
        ));
        await tester.pumpAndSettle();

        // Must stay on city picker rather than auto-jumping into KREM's 20-street Kyiv entry.
        expect(find.text('Оберіть населений пункт'), findsOneWidget);
        expect(find.byKey(const ValueKey('add_address_pinned_kyiv')), findsOneWidget);
        expect(find.widgetWithText(ActionChip, 'м. Київ'), findsNothing);
        expect(find.widgetWithText(ActionChip, 'м. Бровари'), findsOneWidget);

        // Searching "київ" shows ONLY pinned KEM м. Київ (not a duplicate under Oblast),
        // while keeping genuine settlements containing "київ" (e.g. с. Київське).
        await tester.enterText(find.byType(TextField), 'київ');
        await tester.pumpAndSettle();
        expect(find.text('м. Київ'), findsOneWidget);
        expect(find.text('с. Київське'), findsOneWidget);
        expect(find.text('Київська область'), findsOneWidget);

        // Searching "kyiv" matches ONLY pinned Kyiv and hides the dangling Oblast divider.
        await tester.enterText(find.byType(TextField), 'kyiv');
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('add_address_pinned_kyiv')), findsOneWidget);
        expect(find.text('Київська область'), findsNothing);

        // Searching "київське" matches с. Київське without falsely pinning м. Київ.
        await tester.enterText(find.byType(TextField), 'київське');
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('add_address_pinned_kyiv')), findsNothing);
        expect(find.text('с. Київське'), findsOneWidget);
      },
    );

    testWidgets(
      'keeps street step when settlement has multiple distinct placeholder streets',
      (tester) async {
        final fetchedStreets = <String>[];
        final mockService = DtekAddressService.forTesting(
          webViewExecutor: ({city, street, includeStreets = false}) async {
            if (city == null) {
              return const DtekWebViewAddressResponse(
                streets: {
                  'с. Подвійне': ['Без вулиці', 'вул. Невизначена'],
                },
              );
            }
            fetchedStreets.add(street ?? '');
            return DtekWebViewAddressResponse(
              homeNumJson: {
                'result': true,
                'data': street == 'вул. Невизначена'
                    ? {
                        '7': {
                          'sub_type': '',
                          'start_date': '',
                          'end_date': '',
                          'type': '',
                          'sub_type_reason': ['GPV3.1'],
                        },
                      }
                    : <dynamic>[],
              },
            );
          },
        );

        await tester.pumpWidget(MaterialApp(
          home: Scaffold(body: AddAddressDialog(addressService: mockService)),
        ));
        await tester.pumpAndSettle();

        await tester.tap(find.text('с. Подвійне'));
        await tester.pumpAndSettle();

        // Must NOT auto-skip to first placeholder; user must be able to pick 2nd placeholder.
        expect(find.text('Оберіть вулицю'), findsOneWidget);
        expect(find.text('Без вулиці'), findsOneWidget);
        expect(find.text('вул. Невизначена'), findsOneWidget);

        await tester.tap(find.text('вул. Невизначена'));
        await tester.pumpAndSettle();
        expect(fetchedStreets, ['вул. Невизначена']);
        expect(find.text('Буд. 7'), findsOneWidget);
      },
    );

    testWidgets(
      'singularizes Ваші міста label to Ваше місто when only one chip remains after filtering м. Київ',
      (tester) async {
        final mockService = buildCatalogService(
          streets: const {
            'м. Київ': ['вул. Берковецька'],
            'м. Бровари': ['вул. Київська'],
          },
        );

        await tester.pumpWidget(MaterialApp(
          home: Scaffold(
            body: AddAddressDialog(
              addressService: mockService,
              recentCities: const ['м. Київ', 'м. Бровари'],
              recentCitiesLabel: 'Ваші міста',
            ),
          ),
        ));
        await tester.pumpAndSettle();

        expect(find.text('Ваше місто'), findsOneWidget);
        expect(find.text('Ваші міста'), findsNothing);
        expect(find.widgetWithText(ActionChip, 'м. Бровари'), findsOneWidget);
      },
    );

    testWidgets(
      'fits with open keyboard viewInsets and landscape height without RenderFlex overflow',
      (tester) async {
        final mockService = DtekAddressService.forTesting(
          webViewExecutor: ({city, street, includeStreets = false}) async {
            if (city == null) {
              return const DtekWebViewAddressResponse(
                streets: {
                  'Фурсівська ТГ': ['Без вулиці'],
                  'м. Бровари': ['вул. Київська'],
                  'с. Петропавлівська Борщагівка': ['вул. Соборна'],
                },
              );
            }
            return const DtekWebViewAddressResponse(
              homeNumJson: {'result': true, 'data': <dynamic>[]},
            );
          },
        );

        // Simulate a 360x640 phone with a 280dp soft keyboard open.
        await tester.pumpWidget(MediaQuery(
          data: const MediaQueryData(
            size: Size(360, 640),
            viewInsets: EdgeInsets.only(bottom: 280),
            textScaler: TextScaler.linear(1.25),
          ),
          child: MaterialApp(
            home: Scaffold(
              body: AddAddressDialog(
                addressService: mockService,
                recentCities: const [
                  'м. Бровари',
                  'с. Петропавлівська Борщагівка',
                ],
              ),
            ),
          ),
        ));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        // Navigate into the empty-houses state with keyboard still open.
        await tester.enterText(find.byType(TextField), 'Фурсів');
        await tester.pumpAndSettle();
        await tester.tap(find.text('Фурсівська ТГ'));
        await tester.pumpAndSettle();
        expect(find.textContaining('не надає будинків'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      'system Back steps back via PopScope, house search normalizes Latin homoglyphs, and error Back works',
      (tester) async {
        var shouldFailHouses = true;
        final mockService = DtekAddressService.forTesting(
          webViewExecutor: ({city, street, includeStreets = false}) async {
            if (city == null) {
              return const DtekWebViewAddressResponse(
                streets: {
                  'м. Бровари': ['вул. Київська'],
                },
              );
            }
            if (shouldFailHouses) {
              throw Exception('Network error');
            }
            return const DtekWebViewAddressResponse(
              homeNumJson: {
                'result': true,
                'data': {
                  '10А': {
                    'sub_type': '',
                    'start_date': '',
                    'end_date': '',
                    'type': '',
                    'sub_type_reason': ['GPV2.1'],
                  },
                  '12': {
                    'sub_type': '',
                    'start_date': '',
                    'end_date': '',
                    'type': '',
                    'sub_type_reason': ['GPV2.1'],
                  },
                },
              },
            );
          },
        );

        await tester.pumpWidget(MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () => AddAddressDialog.show(
                  context,
                  addressService: mockService,
                ),
                child: const Text('Open'),
              ),
            ),
          ),
        ));

        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();

        await tester.tap(find.text('м. Бровари'));
        await tester.pumpAndSettle();
        expect(find.text('Оберіть вулицю'), findsOneWidget);

        // System Back (maybePop) from street step goes back to city step instead of closing dialog.
        await Navigator.of(tester.element(find.text('Оберіть вулицю'))).maybePop();
        await tester.pumpAndSettle();
        expect(find.text('Оберіть населений пункт'), findsOneWidget);

        // Trigger house fetch failure and verify secondary "Назад" button returns to street step.
        await tester.tap(find.text('м. Бровари'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('вул. Київська'));
        await tester.pumpAndSettle();
        expect(find.textContaining('Не вдалося отримати перелік будинків'), findsOneWidget);
        await tester.tap(find.widgetWithText(TextButton, 'Назад'));
        await tester.pumpAndSettle();
        expect(find.text('Оберіть вулицю'), findsOneWidget);

        // Now succeed and verify Latin "10A" finds Cyrillic "Буд. 10А".
        shouldFailHouses = false;
        await tester.tap(find.text('вул. Київська'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), '10A');
        await tester.pumpAndSettle();
        expect(find.text('Буд. 10А'), findsOneWidget);
        expect(find.text('Буд. 12'), findsNothing);
      },
    );

    testWidgets(
      'ignores stale house response when a newer retry finishes first and does not hijack active city search',
      (tester) async {
        final catalogCompleter = Completer<DtekWebViewAddressResponse>();
        final firstHouseCompleter = Completer<DtekWebViewAddressResponse>();
        final secondHouseCompleter = Completer<DtekWebViewAddressResponse>();
        var houseCall = 0;

        final mockService = DtekAddressService.forTesting(
          webViewExecutor: ({city, street, includeStreets = false}) {
            if (city == null) return catalogCompleter.future;
            houseCall++;
            return houseCall == 1
                ? firstHouseCompleter.future
                : secondHouseCompleter.future;
          },
        );

        await tester.pumpWidget(MaterialApp(
          home: Scaffold(
            body: AddAddressDialog(
              addressService: mockService,
              initialCity: 'м. Бровари',
            ),
          ),
        ));
        await tester.pump();

        // User starts searching before catalog completes: autoSelectInitialCity must NOT hijack.
        await tester.enterText(find.byType(TextField), 'Ірпінь');
        await tester.pump();

        catalogCompleter.complete(const DtekWebViewAddressResponse(
          streets: {
            'м. Бровари': ['вул. Київська'],
            'м. Ірпінь': ['вул. Соборна', 'вул. Миру'],
          },
        ));
        await tester.pumpAndSettle();

        expect(find.text('Оберіть населений пункт'), findsOneWidget);
        expect(find.text('м. Ірпінь'), findsOneWidget);

        // Pick street 1 (slow), back out, pick street 2 (fast); stale 1st error must be ignored.
        await tester.tap(find.text('м. Ірпінь'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('вул. Соборна'));
        await tester.pump();
        expect(houseCall, 1);

        await tester.tap(find.byTooltip('Назад'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('вул. Миру'));
        await tester.pump();
        expect(houseCall, 2);

        secondHouseCompleter.complete(const DtekWebViewAddressResponse(
          homeNumJson: {
            'result': true,
            'data': {
              '99': {
                'sub_type': '',
                'start_date': '',
                'end_date': '',
                'type': '',
                'sub_type_reason': ['GPV4.1'],
              },
            },
          },
        ));
        await tester.pumpAndSettle();
        expect(find.text('Буд. 99'), findsOneWidget);

        // Now complete the older, stale 1st request with an error — must be ignored.
        firstHouseCompleter.completeError(Exception('Stale timeout'));
        await tester.pumpAndSettle();
        expect(find.text('Буд. 99'), findsOneWidget);
        expect(find.textContaining('Не вдалося отримати'), findsNothing);
      },
    );

    testWidgets(
      'preserves scroll offset and search query per step when navigating Back and resets child steps on new selection',
      (tester) async {
        final streets = <String, List<String>>{
          for (var i = 1; i <= 40; i++)
            'с. Село ${i.toString().padLeft(2, '0')}': [
              for (var s = 1; s <= 30; s++)
                'вул. Вулиця ${s.toString().padLeft(2, '0')}',
            ],
        };
        final houses = <String, dynamic>{
          for (var h = 1; h <= 30; h++)
            '$h': {
              'sub_type': '',
              'start_date': '',
              'end_date': '',
              'type': '',
              'sub_type_reason': ['GPV2.1'],
            },
        };
        final mockService = buildCatalogService(
          streets: streets,
          homeNumData: houses,
        );

        await tester.pumpWidget(MaterialApp(
          home: Scaffold(body: AddAddressDialog(addressService: mockService)),
        ));
        await tester.pumpAndSettle();

        // 1. Scroll down City list (without search) to ~middle, pick city, go Back.
        final cityListFinder = find.byKey(const ValueKey('add_address_city_list'));
        await tester.scrollUntilVisible(
          find.text('с. Село 20'),
          200,
          scrollable: find.descendant(
            of: cityListFinder,
            matching: find.byType(Scrollable),
          ),
        );
        await tester.pumpAndSettle();
        final cityScrollBefore =
            tester.widget<ListView>(cityListFinder).controller!.offset;
        expect(cityScrollBefore, greaterThan(200));

        await tester.tap(find.text('с. Село 20'));
        await tester.pumpAndSettle();
        expect(find.text('Оберіть вулицю'), findsOneWidget);

        await tester.tap(find.byTooltip('Назад'));
        await tester.pumpAndSettle();
        expect(find.text('Оберіть населений пункт'), findsOneWidget);
        expect(find.text('с. Село 20'), findsOneWidget);
        expect(
          tester.widget<ListView>(cityListFinder).controller!.offset,
          closeTo(cityScrollBefore, 0.5),
        );

        // 2. Type search query on City step, scroll inside filtered results, pick city.
        await tester.enterText(find.byType(TextField), 'Село');
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          find.text('с. Село 15'),
          200,
          scrollable: find.descendant(
            of: cityListFinder,
            matching: find.byType(Scrollable),
          ),
        );
        await tester.pumpAndSettle();
        final filteredCityScroll =
            tester.widget<ListView>(cityListFinder).controller!.offset;
        expect(filteredCityScroll, greaterThan(100));

        await tester.tap(find.text('с. Село 15'));
        await tester.pumpAndSettle();
        expect(find.text('Оберіть вулицю'), findsOneWidget);
        // Entering Street step starts with empty search query.
        expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, '');

        // 3. Search & scroll on Street step -> pick street -> scroll on House step -> pick house.
        await tester.enterText(find.byType(TextField), 'Вулиця');
        await tester.pumpAndSettle();
        final streetListFinder =
            find.byKey(const ValueKey('add_address_street_list'));
        await tester.scrollUntilVisible(
          find.text('вул. Вулиця 18'),
          200,
          scrollable: find.descendant(
            of: streetListFinder,
            matching: find.byType(Scrollable),
          ),
        );
        await tester.pumpAndSettle();
        final streetScroll =
            tester.widget<ListView>(streetListFinder).controller!.offset;
        expect(streetScroll, greaterThan(100));

        await tester.tap(find.text('вул. Вулиця 18'));
        await tester.pumpAndSettle();
        expect(find.text('Оберіть будинок'), findsOneWidget);

        final houseListFinder =
            find.byKey(const ValueKey('add_address_house_list'));
        await tester.scrollUntilVisible(
          find.text('Буд. 22'),
          200,
          scrollable: find.descendant(
            of: houseListFinder,
            matching: find.byType(Scrollable),
          ),
        );
        await tester.pumpAndSettle();
        final houseScroll =
            tester.widget<ListView>(houseListFinder).controller!.offset;
        expect(houseScroll, greaterThan(100));

        await tester.tap(find.text('Буд. 22'));
        await tester.pumpAndSettle();
        expect(find.text('Підтвердження адреси'), findsOneWidget);

        // 4. Step Back all the way: Confirm -> House -> Street -> City; every step restores state.
        await tester.tap(find.byTooltip('Назад'));
        await tester.pumpAndSettle();
        expect(find.text('Оберіть будинок'), findsOneWidget);
        expect(find.text('Буд. 22'), findsOneWidget);
        expect(
          tester.widget<ListView>(houseListFinder).controller!.offset,
          closeTo(houseScroll, 0.5),
        );

        await tester.tap(find.byTooltip('Назад'));
        await tester.pumpAndSettle();
        expect(find.text('Оберіть вулицю'), findsOneWidget);
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller!.text,
          'Вулиця',
        );
        expect(find.text('вул. Вулиця 18'), findsOneWidget);
        expect(
          tester.widget<ListView>(streetListFinder).controller!.offset,
          closeTo(streetScroll, 0.5),
        );

        await tester.tap(find.byTooltip('Назад'));
        await tester.pumpAndSettle();
        expect(find.text('Оберіть населений пункт'), findsOneWidget);
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller!.text,
          'Село',
        );
        expect(find.text('с. Село 15'), findsOneWidget);
        expect(
          tester.widget<ListView>(cityListFinder).controller!.offset,
          closeTo(filteredCityScroll, 0.5),
        );

        // 5. Picking a different nearby city resets Street query & scroll to top.
        await tester.tap(find.text('с. Село 16'));
        await tester.pumpAndSettle();
        expect(find.text('Оберіть вулицю'), findsOneWidget);
        expect(
          tester.widget<TextField>(find.byType(TextField)).controller!.text,
          '',
        );
        expect(
          tester.widget<ListView>(streetListFinder).controller!.offset,
          0.0,
        );
      },
    );
  });
}
