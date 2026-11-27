import 'package:flutter_test/flutter_test.dart';
import 'package:lumen/models/address_models.dart';
import 'package:lumen/services/address_outage_notification_service.dart';
import 'package:lumen/services/address_storage_service.dart';
import 'package:lumen/services/dtek_address_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Database db;
  late AddressStorageService storage;
  late int fakeNowMs;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    sqfliteFfiInit();
    db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
    fakeNowMs = DateTime(2026, 11, 27, 22, 20).millisecondsSinceEpoch;
    storage = AddressStorageService.forTesting(
      () async => db,
      now: () => fakeNowMs,
    );
  });

  tearDown(() async => db.close());

  group('AddressStorageService', () {
    test('saves, deduplicates physical address, pins favorite, and re-pins on delete', () async {
      final home = await storage.saveAddress(const SavedAddress(
        id: 'addr_1',
        city: 'м. Київ',
        street: 'вул. Хрещатик',
        house: '10А',
        label: 'Дім',
        groups: ['GPV2.1'],
        preferredGroup: 'GPV2.1',
      ));
      expect(home.isFavorite, isTrue);

      // Saving the same physical address updates in place without duplicating.
      final updatedHome = await storage.saveAddress(const SavedAddress(
        id: 'addr_duplicate',
        city: 'м. Київ',
        street: 'вул. Хрещатик',
        house: '10А',
        label: 'Мій дім',
        groups: ['GPV2.1'],
        preferredGroup: 'GPV2.1',
      ));
      expect(updatedHome.id, home.id);
      expect(updatedHome.label, 'Мій дім');
      expect((await storage.getAllAddresses()).length, 1);

      final work = await storage.saveAddress(const SavedAddress(
        id: 'addr_2',
        city: 'м. Київ',
        street: 'вул. Шевченка',
        house: '40',
        label: 'Робота',
        groups: ['GPV6.1', 'GPV1.2'],
        preferredGroup: 'GPV6.1',
      ));
      expect(work.isFavorite, isFalse);

      await storage.setFavorite(work.id);
      final ordered = await storage.getAllAddresses();
      expect(ordered.first.id, work.id);
      expect(ordered.first.isFavorite, isTrue);

      await storage.deleteAddress(work.id);
      final remaining = await storage.getAllAddresses();
      expect(remaining.length, 1);
      expect(remaining.single.id, home.id);
      expect(remaining.single.isFavorite, isTrue);
    });
  });

  group('AddressOutageNotificationService', () {
    test('alerts on local emergency start with restoration ETA, deduplicates, notifies on ETA change, and notifies on recovery', () async {
      final shown = <({int id, String title, String body})>[];
      var webViewCalls = 0;

      final dtek = DtekAddressService.forTesting(
        webViewExecutor: ({city, street, includeStreets = false}) async {
          webViewCalls++;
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
        now: () => DateTime(2026, 11, 27, 22, 20),
      );

      final service = AddressOutageNotificationService.forTesting(
        storage: storage,
        addressService: dtek,
        isGloballyEnabled: () async => true,
        now: () => DateTime(2026, 11, 27, 22, 20),
        show: ({required id, required title, required body}) async {
          shown.add((id: id, title: title, body: body));
        },
      );

      final addr1 = await storage.saveAddress(const SavedAddress(
        id: 'addr_10a',
        city: 'м. Київ',
        street: 'вул. Хрещатик',
        house: '10А',
        label: 'Дім',
        groups: ['GPV2.1'],
        preferredGroup: 'GPV2.1',
        notifyOutages: true,
      ));
      await storage.saveAddress(const SavedAddress(
        id: 'addr_12',
        city: 'м. Київ',
        street: 'вул. Хрещатик',
        house: '12',
        label: 'Сусіди',
        groups: ['GPV2.1'],
        preferredGroup: 'GPV2.1',
        notifyOutages: true,
      ));

      // 1. Both addresses on same street batch into ONE DTEK request.
      // House 10A has emergencyRepair -> alert; House 12 has powerOn -> quiet baseline.
      await service.checkAllMonitoredAddresses(forceRefresh: true);
      expect(webViewCalls, 1);
      expect(shown.length, 1);
      expect(shown.single.title, contains('Аварійні роботи'));
      expect(shown.single.title, contains('Дім'));
      expect(shown.single.body, contains('до 22:57'));

      // 2. Identical observation does NOT spam a duplicate notification.
      final sameStatus = (await storage.readOutageStatus(addr1.id))!;
      expect(await service.observeAndNotify(addr1, sameStatus), isFalse);
      expect(shown.length, 1);

      // 3. Restoration ETA shifts to 23:45 -> notifies user of updated restoration time.
      final shiftedEta = HouseOutageStatus(
        city: addr1.city,
        street: addr1.street,
        house: addr1.house,
        kind: HouseOutageKind.emergencyRepair,
        rawType: '2',
        subType: 'Аварійні ремонтні роботи',
        startDate: '19:00 27.11.2026',
        endDate: '23:45 27.11.2026',
        groups: const ['GPV2.1'],
        updateTimestamp: '22:40 27.11.2026',
        fetchedAt: fakeNowMs + 60000,
      );
      expect(await service.observeAndNotify(addr1, shiftedEta), isTrue);
      expect(shown.length, 2);
      expect(shown.last.title, contains('Оновлено час відновлення'));
      expect(shown.last.body, contains('до 23:45'));
      expect(shown.last.body, contains('22:57'));

      // 4. Outage finishes -> notifies recovery.
      final recovered = HouseOutageStatus(
        city: addr1.city,
        street: addr1.street,
        house: addr1.house,
        kind: HouseOutageKind.powerOn,
        groups: const ['GPV2.1'],
        updateTimestamp: '23:50 27.11.2026',
        fetchedAt: fakeNowMs + 120000,
      );
      expect(await service.observeAndNotify(addr1, recovered), isTrue);
      expect(shown.length, 3);
      expect(shown.last.title, contains('Аварійне відключення завершено'));

      // 5. Routine stabilization outage does NOT trigger emergency alert.
      final stab = HouseOutageStatus(
        city: addr1.city,
        street: addr1.street,
        house: addr1.house,
        kind: HouseOutageKind.stabilization,
        rawType: '2',
        subType: 'Стабілізаційне відключення (Згідно графіку погодинних відключень)',
        startDate: '01:00 28.11.2026',
        endDate: '05:00 28.11.2026',
        groups: const ['GPV2.1'],
        fetchedAt: fakeNowMs + 180000,
      );
      expect(await service.observeAndNotify(addr1, stab), isFalse);
      expect(shown.length, 3);
    });
  });
}
