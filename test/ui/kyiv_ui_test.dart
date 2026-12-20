import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumen/models/address_models.dart';
import 'package:lumen/models/dtek_region.dart';
import 'package:lumen/models/schedule_status.dart';
import 'package:lumen/services/dtek_address_service.dart';
import 'package:lumen/ui/dialogs/add_address_dialog.dart';
import 'package:lumen/ui/dialogs/house_notice_dialog.dart';
import 'package:lumen/ui/dialogs/queue_picker_sheet.dart';
import 'package:lumen/ui/state/home_state.dart';
import 'package:lumen/ui/widgets/home/dtek_verification_banner.dart';
import 'package:lumen/ui/widgets/home/house_status_card.dart';

DtekAddressService _mockService({
  required Future<DtekWebViewAddressResponse> Function({
    String? city,
    String? street,
    bool includeStreets,
  }) handler,
}) {
  return DtekAddressService.forTesting(
    webViewExecutor: handler,
  );
}

void main() {
  group('AddAddressDialog Kyiv pinning & lazy loading', () {
    testWidgets(
      'shows pinned м. Київ immediately while KREM fails and does not fetch KEM until tapped',
      (tester) async {
        var kemCalls = 0;
        final krem = _mockService(handler: ({city, street, includeStreets = false}) async {
          throw Exception('KREM offline');
        });
        final kem = _mockService(handler: ({city, street, includeStreets = false}) async {
          kemCalls++;
          if (city == null) {
            return DtekWebViewAddressResponse(
              streets: {
                'м. Київ': [
                  for (var i = 1; i <= 100; i++) 'вул. Київська $i',
                ],
              },
            );
          }
          return const DtekWebViewAddressResponse(
            homeNumJson: {
              'result': true,
              'data': {
                '10': {
                  'sub_type': '',
                  'start_date': '',
                  'end_date': '',
                  'type': '',
                  'sub_type_reason': <String>[],
                },
              },
            },
          );
        });

        AddedAddressResult? result;
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () async {
                    result = await AddAddressDialog.show(
                      context,
                      addressServiceForRegion: (region) =>
                          region == DtekRegion.kem ? kem : krem,
                    );
                  },
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        );

        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();

        expect(find.byKey(const ValueKey('add_address_pinned_kyiv')), findsOneWidget);
        expect(find.text('м. Київ'), findsOneWidget);
        expect(find.text(DtekRegionConfig.kem.operatorName), findsOneWidget);
        expect(find.text('Київська область'), findsOneWidget);
        expect(kemCalls, 0);

        await tester.tap(find.byKey(const ValueKey('add_address_pinned_kyiv')));
        await tester.pumpAndSettle();

        expect(kemCalls, 1);
        final listView = find.byType(ListView);
        await tester.scrollUntilVisible(
          find.text('Показано перші 80 — введіть назву для пошуку'),
          300,
          scrollable: find.descendant(
            of: listView,
            matching: find.byType(Scrollable),
          ),
        );
        expect(
          find.text('Показано перші 80 — введіть назву для пошуку'),
          findsOneWidget,
        );

        // No match in Kyiv offers a 1-tap switch back to Oblast.
        await tester.enterText(find.byType(TextField), 'Софіївська');
        await tester.pumpAndSettle();
        expect(
          find.byKey(const ValueKey('add_address_switch_to_oblast')),
          findsOneWidget,
        );

        // Pick a valid Kyiv street and building without a DTEK queue -> no GPV2.1 fallback.
        await tester.enterText(find.byType(TextField), 'Київська 1');
        await tester.pumpAndSettle();
        await tester.tap(find.text('вул. Київська 1').first);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Буд. 10'));
        await tester.pumpAndSettle();

        expect(
          find.textContaining('лише для статусу будинку'),
          findsOneWidget,
        );
        expect(find.textContaining('Група 2.1'), findsNothing);

        await tester.tap(find.text('Зберегти адресу'));
        await tester.pumpAndSettle();

        expect(result, isNotNull);
        expect(result!.address.region, DtekRegion.kem);
        expect(result!.address.city, 'м. Київ');
        expect(result!.address.preferredGroup, isEmpty);
        expect(result!.address.groups, isEmpty);
      },
    );

    testWidgets(
      'matches pinned м. Київ on transliterated kyiv query ahead of KREM towns',
      (tester) async {
        final krem = _mockService(handler: ({city, street, includeStreets = false}) async {
          return const DtekWebViewAddressResponse(
            streets: {
              'с. Київське': ['вул. Миру'],
              'м. Бровари': ['вул. Київська'],
            },
          );
        });

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: AddAddressDialog(addressService: krem),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.enterText(find.byType(TextField), 'kyiv');
        await tester.pumpAndSettle();
        expect(find.byKey(const ValueKey('add_address_pinned_kyiv')), findsOneWidget);

        await tester.enterText(find.byType(TextField), 'київ');
        await tester.pumpAndSettle();
        final kyivRect = tester.getRect(find.byKey(const ValueKey('add_address_pinned_kyiv')));
        final villageRect = tester.getRect(find.text('с. Київське'));
        expect(kyivRect.top, lessThan(villageRect.top));
      },
    );
  });

  group('QueuePickerSheet', () {
    testWidgets('supports searching 60+ Kyiv queues and manual add', (tester) async {
      final kemGroups = [for (var i = 1; i <= 60; i++) 'GPV$i.1'];
      QueuePickerSelection? selected;

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  selected = await QueuePickerSheet.showSingle(
                    context,
                    initialRegion: DtekRegion.krem,
                    currentGroup: 'GPV2.1',
                    kemGroups: kemGroups,
                  );
                },
                child: const Text('Pick'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Pick'));
      await tester.pumpAndSettle();

      // Oblast tab starts with compact 12-chip grid.
      expect(find.byKey(const ValueKey('queue_chip_krem_GPV1.1')), findsOneWidget);
      expect(find.byKey(const ValueKey('queue_chip_krem_GPV6.2')), findsOneWidget);

      // Switch to Kyiv tab -> searchable virtualized list.
      await tester.tap(find.text('Київ'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byKey(const ValueKey('queue_picker_kem_search')), '60');
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('queue_item_kem_GPV60.1')), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('queue_item_kem_GPV60.1')));
      await tester.pumpAndSettle();

      expect(selected, isNotNull);
      expect(selected!.region, DtekRegion.kem);
      expect(selected!.bareGroup, 'GPV60.1');
      expect(selected!.qualifiedGroup, 'kem:GPV60.1');
    });

    testWidgets('multi-select returns qualified keys across both regions', (tester) async {
      List<String>? result;

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  result = await QueuePickerSheet.showMulti(
                    context,
                    initialRegion: DtekRegion.krem,
                    selectedQualified: const ['GPV2.1'],
                    kemGroups: const ['GPV18.1', 'GPV42.1'],
                  );
                },
                child: const Text('Multi'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Multi'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Київ'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('queue_item_kem_GPV18.1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('queue_picker_apply_button')));
      await tester.pumpAndSettle();

      expect(result, containsAll(['GPV2.1', 'kem:GPV18.1']));
    });

    testWidgets('shows standard 1.1..60.1 Kyiv grid immediately when live list is empty',
        (tester) async {
      QueuePickerSelection? selected;

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  selected = await QueuePickerSheet.showSingle(
                    context,
                    initialRegion: DtekRegion.krem,
                    kemGroups: const [],
                  );
                },
                child: const Text('OpenDefault'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('OpenDefault'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Київ'));
      await tester.pumpAndSettle();

      expect(find.byKey(const ValueKey('queue_item_kem_GPV1.1')), findsOneWidget);
      expect(find.text('1.1'), findsOneWidget);
      expect(find.text('Черги м. Києва ще не завантажено'), findsNothing);

      await tester.enterText(
          find.byKey(const ValueKey('queue_picker_kem_search')), '18.1');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('queue_item_kem_GPV18.1')));
      await tester.pumpAndSettle();

      expect(selected?.qualifiedGroup, 'kem:GPV18.1');
    });
  });

  group('HomeState, HouseStatusCard & Banners region awareness', () {
    test('HomeState hides region badge for Oblast-only and sorts dynamic KEM groups numerically', () {
      const oblastOnly = HomeState(
        currentRegion: DtekRegion.krem,
        currentGroup: 'GPV2.1',
      );
      expect(oblastOnly.showRegionBadge, isFalse);

      final dual = HomeState(
        currentRegion: DtekRegion.kem,
        currentGroup: 'GPV10.1',
        allSchedules: {
          'GPV2.1': FullSchedule(today: DailySchedule.empty(), tomorrow: DailySchedule.empty(), lastUpdatedSource: ''),
          'kem:GPV60.1': FullSchedule(today: DailySchedule.empty(), tomorrow: DailySchedule.empty(), lastUpdatedSource: ''),
          'kem:GPV2.1': FullSchedule(today: DailySchedule.empty(), tomorrow: DailySchedule.empty(), lastUpdatedSource: ''),
          'kem:GPV10.1': FullSchedule(today: DailySchedule.empty(), tomorrow: DailySchedule.empty(), lastUpdatedSource: ''),
        },
      );
      expect(dual.showRegionBadge, isTrue);
      expect(dual.qualifiedCurrentGroup, 'kem:GPV10.1');
      expect(
        dual.availableGroupsForRegion(DtekRegion.kem),
        ['GPV2.1', 'GPV10.1', 'GPV60.1'],
      );
    });

    testWidgets('HouseStatusCard and HouseNoticeDialog adapt copy for Kyiv city', (tester) async {
      const kemAddress = SavedAddress(
        id: 'kem_1',
        region: DtekRegion.kem,
        city: 'м. Київ',
        street: 'вул. Хрещатик',
        house: '1',
        groups: ['GPV18.1'],
        preferredGroup: 'GPV18.1',
      );
      const status = HouseOutageStatus(
        region: DtekRegion.kem,
        city: 'м. Київ',
        street: 'вул. Хрещатик',
        house: '1',
        kind: HouseOutageKind.powerOn,
        rawType: '',
        subType: '',
        startDate: '',
        endDate: '',
        groups: ['GPV18.1'],
        fullDtekMessage: 'Повідомлення',
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Column(
              children: [
                HouseStatusCard(
                  address: kemAddress,
                  status: status,
                  currentGroup: 'GPV18.1',
                  showRegionBadge: true,
                  isRegionalEmergencyActive: true,
                  onTapDetails: () {},
                  onManageAddresses: () {},
                ),
                DtekVerificationBanner(
                  region: DtekRegion.kem,
                  onVerify: () {},
                ),
                const Expanded(
                  child: HouseNoticeDialog(
                    address: kemAddress,
                    status: status,
                    isRegionalEmergencyActive: true,
                    regionalEmergencyNoticeText: 'Екстрені у Києві',
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      expect(find.textContaining('У Києві діють екстрені відключення'), findsOneWidget);
      expect(find.textContaining('Київ · Група 18.1'), findsOneWidget);
      expect(find.text('Потрібна перевірка безпеки ДТЕК (Київ)'), findsOneWidget);
      expect(find.text('Загальне повідомлення ДТЕК по м. Києву (екстрені)'), findsOneWidget);
    });
  });
}
