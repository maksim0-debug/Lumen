import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:lumen/data/kyiv_oblast_raions_data.dart';
import 'package:lumen/models/address_models.dart';
import 'package:lumen/models/dtek_region.dart';
import 'package:lumen/models/emergency_status.dart';
import 'package:lumen/models/kyiv_oblast_raion.dart';
import 'package:lumen/services/address_storage_service.dart';
import 'package:lumen/services/api/local_api_service.dart';
import 'package:lumen/services/emergency_notification_service.dart';
import 'package:lumen/services/emergency_relevance_evaluator.dart';
import 'package:lumen/services/emergency_status_parser.dart';
import 'package:lumen/services/emergency_status_service.dart';
import 'package:lumen/services/kyiv_oblast_raion_directory.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

SavedAddress _addr({
  String id = 'a1',
  DtekRegion region = DtekRegion.krem,
  required String city,
  String street = 'вул. Центральна',
  String house = '1',
  bool notifyOutages = true,
  KyivOblastRaion? raionOverride,
}) =>
    SavedAddress(
      id: id,
      region: region,
      city: city,
      street: street,
      house: house,
      groups: const ['GPV2.1'],
      preferredGroup: 'GPV2.1',
      notifyOutages: notifyOutages,
      raionOverride: raionOverride,
    );

void main() {
  sqfliteFfiInit();

  const bilaTserkvaAccidentNotice =
      'Шановні клієнти!\n\n'
      'За наказом НЕК Укренерго 23.12 діють стабілізаційні відключення електроенергії.\n\n'
      'Через аварію в мережі знеструмлено частково м. Біла Церква та Білоцерківський район. Тут графіки не діють.';

  const buchaConfirmedNotice =
      'Введені екстрені відключення у Бучанському районі.';

  const globalEmergencyNotice =
      'За наказом НЕК Укренерго введені екстрені відключення електроенергії. Графіки відключень при цьому не діють.';

  const unscopedPartialNotice =
      'Введені екстрені відключення частково у Київській області.';

  group('Tier A — BDD Scenarios: District-Scoped Emergency Banner Relevance', () {
    test(
        'Given accident only in Bila Tserkva Raion, When viewing Fursy or Bila Tserkva, Then banner confirms outage in user raion',
        () {
      const status = EmergencyStatus(
        region: DtekRegion.krem,
        active: true,
        isPossible: true,
        noticeText: bilaTserkvaAccidentNotice,
        scope: EmergencyScope.raions,
        affectedRaions: {KyivOblastRaion.bilaTserkva},
        observedAt: 1000,
        changedAt: 1000,
        seenAt: 1000,
      );

      for (final city in ['м. Біла Церква', 'с. Фурси', 'м. Сквира', 'м. Тетіїв']) {
        final presentation = EmergencyRelevanceEvaluator.evaluateForBanner(
          status: status,
          isStale: false,
          activeAddress: _addr(city: city),
        );
        expect(presentation.isVisible, isTrue, reason: city);
        expect(
          presentation.kind,
          EmergencyBannerDisplayKind.partialUserRaion,
          reason: city,
        );
        expect(presentation.title, 'Екстрені відключення у вашому районі');
        expect(
          presentation.subtitle,
          'Частково у Білоцерківському р-ні · графіки не діють',
        );
        expect(presentation.matchedRaion, KyivOblastRaion.bilaTserkva);
        expect(
          presentation.dialogContextNote,
          'Білоцерківський район ($city)',
        );
      }
    });

    test(
        'Given accident only in Bila Tserkva Raion, When viewing Bucha/Irpin/Brovary/Obukhiv/Fastiv/Boryspil/Vyshhorod, Then banner is completely hidden',
        () {
      const status = EmergencyStatus(
        region: DtekRegion.krem,
        active: true,
        isPossible: true,
        noticeText: bilaTserkvaAccidentNotice,
        scope: EmergencyScope.raions,
        affectedRaions: {KyivOblastRaion.bilaTserkva},
      );

      for (final city in [
        'м. Буча',
        'м. Ірпінь',
        'м. Бровари',
        'м. Бориспіль',
        'м. Обухів',
        'м. Фастів',
        'м. Вишгород',
        'с. Софіївська Борщагівка',
      ]) {
        final presentation = EmergencyRelevanceEvaluator.evaluateForBanner(
          status: status,
          isStale: false,
          activeAddress: _addr(city: city),
        );
        expect(presentation.isVisible, isFalse, reason: city);
        expect(presentation.kind, EmergencyBannerDisplayKind.hidden);
      }
    });

    test(
        'Given full district emergency in Bucha Raion, When viewing Bucha, Then banner uses confirmed non-partial district subtitle',
        () {
      const status = EmergencyStatus(
        region: DtekRegion.krem,
        active: true,
        isPossible: true,
        noticeText: buchaConfirmedNotice,
        scope: EmergencyScope.raions,
        affectedRaions: {KyivOblastRaion.bucha},
      );

      final presentation = EmergencyRelevanceEvaluator.evaluateForBanner(
        status: status,
        isStale: false,
        activeAddress: _addr(city: 'м. Буча'),
      );
      expect(presentation.isVisible, isTrue);
      expect(presentation.kind, EmergencyBannerDisplayKind.confirmedUserRaion);
      expect(presentation.title, 'Екстрені відключення у вашому районі');
      expect(presentation.subtitle, 'Бучанський р-н · графіки не діють');
    });

    test(
        'Given queue-only user (no activeAddress) or unknown settlement, When local outage occurs, Then fail-open fallback banner shows affected raion hint',
        () {
      const status = EmergencyStatus(
        region: DtekRegion.krem,
        active: true,
        isPossible: true,
        noticeText: bilaTserkvaAccidentNotice,
        scope: EmergencyScope.raions,
        affectedRaions: {KyivOblastRaion.bilaTserkva},
      );

      for (final activeAddress in [null, _addr(city: 'с. Нове Неіснуюче Село')]) {
        final presentation = EmergencyRelevanceEvaluator.evaluateForBanner(
          status: status,
          isStale: false,
          activeAddress: activeAddress,
        );
        expect(presentation.isVisible, isTrue);
        expect(presentation.kind, EmergencyBannerDisplayKind.fallbackPossible);
        expect(presentation.title, 'Можливі екстрені відключення');
        expect(
          presentation.subtitle,
          'Білоцерківський р-н · можливі відхилення',
        );
      }
    });

    test(
        'Given homonymous village (с. Калинівка), Then hides for unrelated raion, falls back on ambiguous overlap, and respects raionOverride',
        () {
      final kalynivkaRaions =
          KyivOblastRaionDirectory.resolveRaionsForCity('с. Калинівка');
      expect(kalynivkaRaions.length, greaterThan(1));
      expect(kalynivkaRaions.contains(KyivOblastRaion.boryspil), isFalse);
      expect(kalynivkaRaions.contains(KyivOblastRaion.bucha), isTrue);
      expect(kalynivkaRaions.contains(KyivOblastRaion.obukhiv), isTrue);

      // 1. Outage in Boryspil (disjoint from all с. Калинівка villages) -> HIDDEN!
      const boryspilStatus = EmergencyStatus(
        region: DtekRegion.krem,
        active: true,
        isPossible: true,
        noticeText: 'Введені екстрені відключення у Бориспільському районі.',
        scope: EmergencyScope.raions,
        affectedRaions: {KyivOblastRaion.boryspil},
      );
      expect(
        EmergencyRelevanceEvaluator.evaluateForBanner(
          status: boryspilStatus,
          isStale: false,
          activeAddress: _addr(city: 'с. Калинівка'),
        ).isVisible,
        isFalse,
      );

      // 2. Outage in Bucha without override -> ambiguous fallback with prompt to clarify raion.
      const buchaStatus = EmergencyStatus(
        region: DtekRegion.krem,
        active: true,
        isPossible: true,
        noticeText: buchaConfirmedNotice,
        scope: EmergencyScope.raions,
        affectedRaions: {KyivOblastRaion.bucha},
      );
      final ambiguous = EmergencyRelevanceEvaluator.evaluateForBanner(
        status: buchaStatus,
        isStale: false,
        activeAddress: _addr(city: 'с. Калинівка'),
      );
      expect(ambiguous.isVisible, isTrue);
      expect(ambiguous.kind, EmergencyBannerDisplayKind.fallbackPossible);
      expect(ambiguous.isAmbiguousAddressMatch, isTrue);
      expect(ambiguous.subtitle, contains('уточніть район'));

      // 3. With explicit raionOverride = Obukhiv -> Bucha outage is HIDDEN!
      final overridden = EmergencyRelevanceEvaluator.evaluateForBanner(
        status: buchaStatus,
        isStale: false,
        activeAddress: _addr(
          city: 'с. Калинівка',
          raionOverride: KyivOblastRaion.obukhiv,
        ),
      );
      expect(overridden.isVisible, isFalse);

      // 4. With explicit raionOverride = Bucha -> Bucha outage is CONFIRMED!
      final confirmedOverride = EmergencyRelevanceEvaluator.evaluateForBanner(
        status: buchaStatus,
        isStale: false,
        activeAddress: _addr(
          city: 'с. Калинівка',
          raionOverride: KyivOblastRaion.bucha,
        ),
      );
      expect(confirmedOverride.isVisible, isTrue);
      expect(
        confirmedOverride.kind,
        EmergencyBannerDisplayKind.confirmedUserRaion,
      );
    });

    test(
        'Given legacy cached EmergencyStatus with null scope/affectedRaions, Then evaluator derives scope lazily from noticeText',
        () {
      const legacyCached = EmergencyStatus(
        region: DtekRegion.krem,
        active: true,
        isPossible: true,
        noticeText: bilaTserkvaAccidentNotice,
      );

      expect(
        EmergencyRelevanceEvaluator.evaluateForBanner(
          status: legacyCached,
          isStale: false,
          activeAddress: _addr(city: 'м. Буча'),
        ).isVisible,
        isFalse,
      );
      expect(
        EmergencyRelevanceEvaluator.evaluateForBanner(
          status: legacyCached,
          isStale: false,
          activeAddress: _addr(city: 'с. Фурси'),
        ).kind,
        EmergencyBannerDisplayKind.partialUserRaion,
      );
    });

    test(
        'Given global oblast emergency or Kyiv city (KEM), Then banner is always shown for all addresses',
        () {
      const globalStatus = EmergencyStatus(
        region: DtekRegion.krem,
        active: true,
        isPossible: false,
        noticeText: globalEmergencyNotice,
        scope: EmergencyScope.global,
      );
      for (final addr in [_addr(city: 'м. Буча'), _addr(city: 'с. Фурси'), null]) {
        final p = EmergencyRelevanceEvaluator.evaluateForBanner(
          status: globalStatus,
          isStale: false,
          activeAddress: addr,
        );
        expect(p.isVisible, isTrue);
        expect(p.kind, EmergencyBannerDisplayKind.global);
        expect(p.title, 'Зараз діють екстрені відключення');
      }

      const kemStatus = EmergencyStatus(
        region: DtekRegion.kem,
        active: true,
        isPossible: true,
        noticeText: 'Аварійні відключення у Дарницькому районі.',
      );
      final kemPresentation = EmergencyRelevanceEvaluator.evaluateForBanner(
        status: kemStatus,
        isStale: false,
        activeAddress: _addr(region: DtekRegion.kem, city: 'м. Київ'),
      );
      expect(kemPresentation.isVisible, isTrue);
      expect(kemPresentation.kind, EmergencyBannerDisplayKind.fallbackPossible);
    });
  });

  group('Tier B — Property-Based & Invariant Tests', () {
    test(
        'Every official KATOTTG settlement in kyivOblastRaionSeeds resolves back to its own raion across messy DTEK formatting',
        () {
      final rng = Random(42);
      const villagePrefixes = ['с. ', 'с.', 'хут. ', ''];
      var checked = 0;

      for (final entry in kyivOblastRaionSeeds.entries) {
        final expectedRaion = entry.key;
        final seed = entry.value;

        for (final city in seed.cities) {
          final resolved =
              KyivOblastRaionDirectory.resolveRaionsForCity('м. $city');
          expect(resolved, contains(expectedRaion), reason: 'city: $city');
          checked++;
        }
        for (final town in seed.towns) {
          final resolved =
              KyivOblastRaionDirectory.resolveRaionsForCity('с-ще $town');
          expect(resolved, contains(expectedRaion), reason: 'town: $town');
          checked++;
        }
        for (final village in seed.villages) {
          final prefix =
              villagePrefixes[rng.nextInt(villagePrefixes.length)];
          var variant = '$prefix$village';
          if (rng.nextBool()) variant = variant.replaceAll('і', 'i');
          if (rng.nextBool()) variant = variant.replaceAll("'", '’');
          if (rng.nextBool()) variant = variant.toUpperCase();
          final resolved =
              KyivOblastRaionDirectory.resolveRaionsForCity(variant);
          expect(
            resolved,
            contains(expectedRaion),
            reason: 'village variant "$variant" (base: "$village")',
          );
          checked++;
        }
        for (final hromada in seed.hromadas) {
          final resolved = KyivOblastRaionDirectory.resolveRaionsForCity(
            '$hromada ТГ',
          );
          expect(resolved, contains(expectedRaion), reason: 'TG: $hromada');
          checked++;
        }
      }

      expect(checked, greaterThan(1100));
    });

    test(
        'Disjoint Suppression Invariant: for every pair (R1 != R2), R1-scoped outage hides banner in R2 and shows in R1',
        () {
      const representativeCity = {
        KyivOblastRaion.bilaTserkva: 'м. Біла Церква',
        KyivOblastRaion.boryspil: 'м. Бориспіль',
        KyivOblastRaion.brovary: 'м. Бровари',
        KyivOblastRaion.bucha: 'м. Буча',
        KyivOblastRaion.vyshhorod: 'м. Вишгород',
        KyivOblastRaion.obukhiv: 'м. Обухів',
        KyivOblastRaion.fastiv: 'м. Фастів',
      };

      for (final affected in KyivOblastRaion.values) {
        final html =
            '<div id="modal-attention"><p>Введені екстрені відключення у ${affected.fullName.replaceFirst('ий район', 'ому районі')}.</p></div>';
        final obs = EmergencyStatusParser.parseObservation(html, 1000)!;
        expect(obs.scope, EmergencyScope.raions, reason: affected.id);
        expect(obs.affectedRaions, {affected}, reason: affected.id);

        final status = EmergencyStatus(
          region: DtekRegion.krem,
          active: obs.active,
          isPossible: obs.isPossible,
          noticeText: obs.noticeText,
          scope: obs.scope,
          affectedRaions: obs.affectedRaions,
        );

        for (final viewed in KyivOblastRaion.values) {
          final presentation = EmergencyRelevanceEvaluator.evaluateForBanner(
            status: status,
            isStale: false,
            activeAddress: _addr(city: representativeCity[viewed]!),
          );
          if (viewed == affected) {
            expect(presentation.isVisible, isTrue,
                reason: '${affected.id} -> ${viewed.id}');
            expect(presentation.matchedRaion, affected);
          } else {
            expect(presentation.isVisible, isFalse,
                reason: '${affected.id} -> ${viewed.id}');
          }
        }
      }
    });

    test('Fail-Open Invariant: unscoped partial notice never hides for any address', () {
      const status = EmergencyStatus(
        region: DtekRegion.krem,
        active: true,
        isPossible: true,
        noticeText: unscopedPartialNotice,
        scope: EmergencyScope.oblastPartial,
      );
      for (final city in ['м. Буча', 'м. Біла Церква', 'с. Калинівка', '???', '']) {
        final p = EmergencyRelevanceEvaluator.evaluateForBanner(
          status: status,
          isStale: false,
          activeAddress: city.isEmpty ? null : _addr(city: city),
        );
        expect(p.isVisible, isTrue, reason: city);
        expect(p.kind, EmergencyBannerDisplayKind.fallbackPossible);
      }
    });
  });

  group('Tier C — Integration Tests: Notifications, Persistence & Local API', () {
    Future<Database> openMemoryDb() => databaseFactoryFfi.openDatabase(
          inMemoryDatabasePath,
          options: OpenDatabaseOptions(version: 1, singleInstance: false),
        );

    test(
        'EmergencyNotificationService suppresses push for unaffected raion, notifies affected raion, handles expansion without duplicate spam, and notifies raion-specific cancellation on shift',
        () async {
      final db = await openMemoryDb();
      addTearDown(() => db.close());

      final statusService = EmergencyStatusService.forTesting(() async => db);
      final buchaDecisions = <EmergencyNotificationDecision>[];
      final bilaDecisions = <EmergencyNotificationDecision>[];

      final buchaNotifier = EmergencyNotificationService(
        statusService: statusService,
        enabled: () async => true,
        loadAddresses: () async => [_addr(id: 'b1', city: 'м. Буча')],
        showDecision: (d) async => buchaDecisions.add(d),
      );

      final now = DateTime.now().millisecondsSinceEpoch;

      // 1. Outage starts in Bila Tserkva only -> Bucha user gets NO notification.
      await buchaNotifier.handlePush({
        'group': 'EMERGENCY',
        'type': 'emergency_alert',
        'isEmergency': 'true',
        'isPossible': 'true',
        'scope': 'raions',
        'affectedRaions': 'bila_tserkva',
        'noticeText': bilaTserkvaAccidentNotice,
        'observedAt': '${now - 30000}',
        'expiresAt': '${now + 600000}',
      });
      expect(buchaDecisions, isEmpty);

      // 2. Outage expands to Bila Tserkva + Bucha -> changedAt bumps, Bucha user IS notified!
      await buchaNotifier.handlePush({
        'group': 'EMERGENCY',
        'type': 'emergency_alert',
        'isEmergency': 'true',
        'isPossible': 'true',
        'scope': 'raions',
        'affectedRaions': 'bila_tserkva,bucha',
        'noticeText':
            'Аварійні відключення у Білоцерківському та Бучанському районах.',
        'observedAt': '${now - 20000}',
        'expiresAt': '${now + 600000}',
      });
      expect(buchaDecisions.length, 1);
      expect(buchaDecisions.single.isActiveForUser, isTrue);
      expect(buchaDecisions.single.title, 'Екстрені відключення · Бучанський р-н');

      // 3. Separate DB for Bila Tserkva user: check expansion does NOT duplicate & shift notifies cancellation.
      final db2 = await openMemoryDb();
      addTearDown(() => db2.close());
      final statusService2 = EmergencyStatusService.forTesting(() async => db2);
      final bilaNotifier = EmergencyNotificationService(
        statusService: statusService2,
        enabled: () async => true,
        loadAddresses: () async => [_addr(id: 'bt1', city: 'с. Фурси')],
        showDecision: (d) async => bilaDecisions.add(d),
      );

      await bilaNotifier.handlePush({
        'group': 'EMERGENCY',
        'type': 'emergency_alert',
        'isEmergency': 'true',
        'isPossible': 'true',
        'scope': 'raions',
        'affectedRaions': 'bila_tserkva',
        'noticeText': bilaTserkvaAccidentNotice,
        'observedAt': '${now - 30000}',
        'expiresAt': '${now + 600000}',
      });
      expect(bilaDecisions.length, 1);
      expect(bilaDecisions.last.title, 'Екстрені відключення · Білоцерківський р-н');

      // Bucha joins while Bila Tserkva stays -> Bila Tserkva-only user NOT spammed again!
      await bilaNotifier.handlePush({
        'group': 'EMERGENCY',
        'type': 'emergency_alert',
        'isEmergency': 'true',
        'isPossible': 'true',
        'scope': 'raions',
        'affectedRaions': 'bila_tserkva,bucha',
        'noticeText':
            'Аварійні відключення у Білоцерківському та Бучанському районах.',
        'observedAt': '${now - 20000}',
        'expiresAt': '${now + 600000}',
      });
      expect(bilaDecisions.length, 1);

      // Outage shifts strictly to Bucha -> Bila Tserkva user gets cancellation!
      await bilaNotifier.handlePush({
        'group': 'EMERGENCY',
        'type': 'emergency_alert',
        'isEmergency': 'true',
        'isPossible': 'true',
        'scope': 'raions',
        'affectedRaions': 'bucha',
        'noticeText': buchaConfirmedNotice,
        'observedAt': '${now - 10000}',
        'expiresAt': '${now + 600000}',
      });
      expect(bilaDecisions.length, 2);
      expect(bilaDecisions.last.isActiveForUser, isFalse);
      expect(
        bilaDecisions.last.title,
        'Екстрені відключення скасовано (Білоцерківський р-н)',
      );
    });

    test(
        'AddressStorageService migrates legacy saved_addresses table and persists raionOverride',
        () async {
      final db = await openMemoryDb();
      addTearDown(() => db.close());

      // Create legacy table without raion_override column.
      await db.execute('''
        CREATE TABLE saved_addresses (
          id TEXT PRIMARY KEY,
          region TEXT NOT NULL DEFAULT 'krem',
          city TEXT NOT NULL,
          street TEXT NOT NULL DEFAULT '',
          house TEXT NOT NULL DEFAULT '',
          label TEXT NOT NULL DEFAULT '',
          groups_json TEXT NOT NULL DEFAULT '[]',
          preferred_group TEXT NOT NULL DEFAULT 'GPV2.1',
          is_favorite INTEGER NOT NULL DEFAULT 0,
          notify_outages INTEGER NOT NULL DEFAULT 1,
          sort_order INTEGER NOT NULL DEFAULT 0,
          created_at INTEGER NOT NULL DEFAULT 0
        )
      ''');

      final storage = AddressStorageService.forTesting(() async => db);
      final saved = await storage.saveAddress(
        _addr(
          id: 'kal1',
          city: 'с. Калинівка',
          raionOverride: KyivOblastRaion.fastiv,
        ),
      );
      expect(saved.raionOverride, KyivOblastRaion.fastiv);

      final loaded = await storage.getAddressById('kal1');
      expect(loaded?.raionOverride, KyivOblastRaion.fastiv);

      await storage.updateRaionOverride('kal1', KyivOblastRaion.obukhiv);
      expect(
        (await storage.getAddressById('kal1'))?.raionOverride,
        KyivOblastRaion.obukhiv,
      );

      await storage.updateRaionOverride('kal1', null);
      expect((await storage.getAddressById('kal1'))?.raionOverride, isNull);
    });

    test(
        'LocalApiService.buildEmergencyPayload exposes scope and affected_raions',
        () {
      const nowMs = 1760000000000;
      const status = EmergencyStatus(
        region: DtekRegion.krem,
        active: true,
        isPossible: true,
        noticeText: bilaTserkvaAccidentNotice,
        scope: EmergencyScope.raions,
        affectedRaions: {KyivOblastRaion.bilaTserkva},
        observedAt: nowMs - 10000,
        changedAt: nowMs - 10000,
        seenAt: nowMs - 10000,
      );
      final payload = LocalApiService.buildEmergencyPayload(
        status,
        nowMs: nowMs,
      );
      expect(payload['scope'], 'raions');
      expect(payload['affected_raions'], ['bila_tserkva']);
      expect(payload['is_active'], isTrue);
      expect(payload['is_possible'], isTrue);
    });
  });
}
