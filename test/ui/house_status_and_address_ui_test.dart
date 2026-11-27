import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumen/models/address_models.dart';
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

      // Step 1: City
      await tester.tap(find.text('м. Київ'));
      await tester.pumpAndSettle();

      // Step 2: Street
      await tester.tap(find.text('вул. Хрещатик'));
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
      expect(result!.address.city, 'м. Київ');
      expect(result!.address.street, 'вул. Хрещатик');
      expect(result!.address.house, '10А');
      expect(result!.address.label, 'Дім');
      expect(result!.address.groups, ['GPV2.1']);
      expect(result!.initialStatus?.kind, HouseOutageKind.emergencyRepair);
    });
  });
}
