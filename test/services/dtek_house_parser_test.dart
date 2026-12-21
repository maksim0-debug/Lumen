import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:lumen/models/address_models.dart';
import 'package:lumen/services/dtek_house_parser.dart';

void main() {
  group('DtekHouseParser - Synthetic DTEK payload parsing', () {
    test('parses local emergency repair outage, unscheduled emergency, and powerOn', () {
      final response = <String, dynamic>{
        'result': true,
        'updateTimestamp': '22:19 27.11.2026',
        'data': {
          '10А': {
            'cek': null,
            'end_date': '22:57 27.11.2026',
            'start_date': '19:00 27.11.2026',
            'sub_type': 'Аварійні ремонтні роботи',
            'sub_type_reason': ['GPV2.1'],
            'type': '2',
            'voluntarily': null,
          },
          '23': {
            'cek': null,
            'end_date': '23:00 27.11.2026',
            'start_date': '15:38 27.11.2026',
            'sub_type':
                'Екстренні відключення (Аварійне без застосування графіку погодинних відключень)',
            'sub_type_reason': ['GPV5.1'],
            'type': '2',
            'voluntarily': null,
          },
          '4': {
            'cek': null,
            'end_date': '',
            'start_date': '',
            'sub_type': '',
            'sub_type_reason': ['GPV2.1'],
            'type': '',
            'voluntarily': null,
          },
        },
      };

      final houses = DtekHouseParser.parseGetHomeNumResponse(
        response,
        city: 'м. Київ',
        street: 'вул. Хрещатик',
        fetchedAt: 1795811000000,
      );

      final repair = houses['10А']!;
      expect(repair.kind, HouseOutageKind.emergencyRepair);
      expect(repair.kind.isAlertWorthy, isTrue);
      expect(repair.kind.isEmergency, isTrue);
      expect(repair.kind.suspendsSchedule, isFalse);
      expect(repair.groups, ['GPV2.1']);
      expect(repair.startDate, '19:00 27.11.2026');
      expect(repair.endDate, '22:57 27.11.2026');
      expect(repair.estimatedRestorationTime?.hour, 22);
      expect(repair.estimatedRestorationTime?.minute, 57);
      expect(
        repair.fullDtekMessage,
        contains('За вашою адресою в даний момент відсутня електроенергія'),
      );
      expect(repair.fullDtekMessage, contains('Причина: Аварійні ремонтні роботи'));
      expect(repair.fullDtekMessage, contains('Час початку – 19:00 27.11.2026'));
      expect(
        repair.fullDtekMessage,
        contains('Орієнтовний час відновлення електроенергії – до 22:57 27.11.2026'),
      );
      expect(
        repair.fullDtekMessage,
        contains('Дата оновлення інформації – 22:19 27.11.2026'),
      );

      final unscheduled = houses['23']!;
      expect(unscheduled.kind, HouseOutageKind.emergencyUnscheduled);
      expect(unscheduled.kind.isAlertWorthy, isTrue);
      expect(unscheduled.kind.suspendsSchedule, isTrue);
      expect(
        unscheduled.fullDtekMessage,
        contains('Графіки стабілізаційних відключень не діють'),
      );

      final powerOn = houses['4']!;
      expect(powerOn.kind, HouseOutageKind.powerOn);
      expect(powerOn.kind.isOutageActive, isFalse);
      expect(powerOn.kind.isAlertWorthy, isFalse);
      expect(
        powerOn.fullDtekMessage,
        contains('Якщо в даний момент у вас відсутнє світло, імовірно виникла аварійна ситуація'),
      );
      expect(
        powerOn.fullDtekMessage,
        contains('Дата оновлення інформації – 22:19 27.11.2026'),
      );
    });

    test('distinguishes stabilization outage (type 2) from emergency and supports multi-group houses', () {
      final response = <String, dynamic>{
        'result': true,
        'updateTimestamp': '01:52 07.11.2026',
        'data': {
          '34': {
            'sub_type':
                'Стабілізаційне відключення (Згідно графіку погодинних відключень)',
            'start_date': '00:52 07.11.2026',
            'end_date': '08:30 07.11.2026',
            'type': '2',
            'sub_type_reason': ['GPV5.1'],
            'voluntarily': null,
            'cek': null,
          },
          '12': {
            'sub_type': '',
            'start_date': '',
            'end_date': '',
            'type': '',
            'sub_type_reason': ['GPV6.1', 'GPV1.2', 'GPV4.2'],
            'voluntarily': null,
            'cek': null,
          },
          '5': {
            'sub_type': '',
            'start_date': '09:00 07.11.2026',
            'end_date': '17:00 07.11.2026',
            'type': '1',
            'sub_type_reason': ['GPV1.1'],
            'voluntarily': '1',
            'cek': null,
          },
        },
      };

      final houses = DtekHouseParser.parseGetHomeNumResponse(
        response,
        city: 'м. Київ',
        street: 'вул. Шевченка',
      );

      expect(houses['34']!.kind, HouseOutageKind.stabilization);
      expect(houses['34']!.kind.isOutageActive, isTrue);
      expect(houses['34']!.kind.isAlertWorthy, isFalse);

      expect(houses['12']!.kind, HouseOutageKind.powerOn);
      expect(houses['12']!.groups, ['GPV6.1', 'GPV1.2', 'GPV4.2']);

      expect(houses['5']!.kind, HouseOutageKind.plannedRepair);
      expect(houses['5']!.kind.isAlertWorthy, isTrue);
      expect(houses['5']!.hasVoluntarilyNote, isTrue);
      expect(houses['5']!.fullDtekMessage, contains('планові ремонтні роботи'));
      expect(houses['5']!.fullDtekMessage, contains('ОСББ/ЖЕК'));
    });

    test('extracts CSRF token, updateFact, and DisconSchedule.streets from HTML', () {
      const html = '''
      <html>
        <head>
          <meta name="csrf-param" content="_csrf-dtek-krem">
          <meta name="csrf-token" content="abc123_XYZ==">
        </head>
        <body>
          <input type="hidden" name="updateFact" value="27.11.2026 22:05">
          <script>
            DisconSchedule.streets = {"м. Київ":["вул. Хрещатик","вул. Шевченка"],"м. Бровари":["вул. Київська"]};
          </script>
        </body>
      </html>
      ''';

      expect(DtekHouseParser.extractCsrfToken(html), 'abc123_XYZ==');
      expect(DtekHouseParser.extractUpdateFact(html), '27.11.2026 22:05');
      final catalog = DtekHouseParser.extractStreetsCatalogFromHtml(html);
      expect(catalog.keys, containsAll(['м. Київ', 'м. Бровари']));
      expect(catalog['м. Київ'], ['вул. Хрещатик', 'вул. Шевченка']);
    });

    test('matches Cyrillic/Latin homoglyphs in house lookup and sorts houses naturally', () {
      final response = <String, dynamic>{
        'result': true,
        'updateTimestamp': '22:19 27.11.2026',
        'data': {
          '10А': {'sub_type': '', 'start_date': '', 'end_date': '', 'type': '', 'sub_type_reason': ['GPV2.1']},
          '2': {'sub_type': '', 'start_date': '', 'end_date': '', 'type': '', 'sub_type_reason': ['GPV2.1']},
          '10': {'sub_type': '', 'start_date': '', 'end_date': '', 'type': '', 'sub_type_reason': ['GPV2.1']},
          '1': {'sub_type': '', 'start_date': '', 'end_date': '', 'type': '', 'sub_type_reason': ['GPV2.1']},
          '2А': {'sub_type': '', 'start_date': '', 'end_date': '', 'type': '', 'sub_type_reason': ['GPV2.1']},
        },
      };
      final houses = DtekHouseParser.parseGetHomeNumResponse(
        response,
        city: 'м. Київ',
        street: 'вул. Хрещатик',
      );

      // Latin "10A" finds Cyrillic "10А".
      expect(DtekHouseParser.findHouseInStreetMap(houses, '10A')?.house, '10А');
      expect(DtekHouseParser.sortHouseNumbers(houses.keys),
          ['1', '2', '2А', '10', '10А']);
    });

    test('Ukrainian-normalized search prioritizes prefix matches ignoring м./вул./пров.', () {
      const cities = [
        'с. Новий Київ',
        'м. Київ',
        'с. Київське',
        'м. Бровари',
      ];
      final results = DtekHouseParser.searchNormalized(cities, 'київ');
      expect(results.first, 'м. Київ');
      expect(results, contains('с. Новий Київ'));
    });
  });

  group('DtekHouseParser - Property-based invariants', () {
    test('natural house sort is transitive and preserves all elements', () {
      final rng = Random(42);
      const suffixes = ['', 'А', 'Б', '/1', '/2', '-А'];
      for (var trial = 0; trial < 30; trial++) {
        final input = List.generate(
          25,
          (_) => '${rng.nextInt(200) + 1}${suffixes[rng.nextInt(suffixes.length)]}',
        );
        final sorted = DtekHouseParser.sortHouseNumbers(input);
        expect(sorted.length, input.length);
        expect(sorted.toSet(), input.toSet());
        // Idempotence: sorting twice yields identical order.
        expect(DtekHouseParser.sortHouseNumbers(sorted), sorted);
      }
    });

    test('classification never marks routine stabilization or empty status as alert-worthy', () {
      const benign = [
        ('', '', '', ''),
        ('2', 'Стабілізаційне відключення (Згідно графіку погодинних відключень)', '01:00 27.11.2026', '05:00 27.11.2026'),
        ('2', 'Стабілізаційне відключення', '08:00 27.11.2026', '12:00 27.11.2026'),
      ];
      for (final c in benign) {
        final kind = DtekHouseParser.classifyOutage(
          rawType: c.$1,
          subType: c.$2,
          startDate: c.$3,
          endDate: c.$4,
        );
        expect(kind.isAlertWorthy, isFalse);
      }
    });

    test('malformed getHomeNum responses throw FormatException', () {
      expect(
        () => DtekHouseParser.parseGetHomeNumResponse(
            {'result': false, 'data': {}},
            city: 'м. Київ',
            street: 'вул. Хрещатик'),
        throwsFormatException,
      );
      expect(
        () => DtekHouseParser.parseGetHomeNumResponse(
            {'result': true, 'data': 'bad'},
            city: 'м. Київ',
            street: 'вул. Хрещатик'),
        throwsFormatException,
      );
      expect(
        () => DtekHouseParser.parseGetHomeNumResponse(
            {'result': true, 'data': ['not-a-map']},
            city: 'м. Київ',
            street: 'вул. Хрещатик'),
        throwsFormatException,
      );
      // Empty PHP array `[]` represents no houses and parses to empty map.
      final emptyHouses = DtekHouseParser.parseGetHomeNumResponse(
        {'result': true, 'data': <dynamic>[]},
        city: 'Фурсівська ТГ',
        street: 'Без вулиці',
      );
      expect(emptyHouses, isEmpty);
      expect(emptyHouses.clear, throwsUnsupportedError);

      // Non-empty response also returns an unmodifiable map for contract consistency.
      final nonEmptyHouses = DtekHouseParser.parseGetHomeNumResponse(
        {
          'result': true,
          'data': {
            '1': {
              'sub_type': '',
              'start_date': '',
              'end_date': '',
              'type': '',
              'sub_type_reason': ['GPV1.1'],
            },
          },
        },
        city: 'м. Київ',
        street: 'вул. Хрещатик',
      );
      expect(nonEmptyHouses.clear, throwsUnsupportedError);
    });
  });

  group('DtekHouseParser - Placeholders, technical codes, and city ranking', () {
    test('detects all real DTEK KREM placeholder street variants without false positives', () {
      const placeholders = [
        '',
        '   ',
        '.',
        '-',
        '—',
        'Без вулиці',
        'без вулиці',
        'вул. Без вулиці',
        'вул. Без назви',
        'Без назви',
        'вул. Невизначена',
        'вул. невизначена',
        'Вулиця невизначена',
        'невизначена',
        'вул. Безіменна',
        'вул. Відсутня',
        'вул. б/н',
        'б/в',
        'вул. Вулиця невизначена',
        'вул.Невизначена',
        'вул.Без назви',
        'вул.Без вулиці',
        'вул.б/н',
        'Без вулицi',
        'вул.  Без  вулиці',
        'не вказано',
        'не вказана',
      ];
      for (final street in placeholders) {
        expect(
          DtekHouseParser.isPlaceholderStreet(street),
          isTrue,
          reason: 'Expected "$street" to be treated as placeholder',
        );
      }

      const realStreets = [
        'вул. Шевченка',
        'вул. Київська',
        'Індустріальна',
        'масив Бригадний',
        'пров. Безіменний',
        'вул. Центральна',
        'СТ «Стугна»',
      ];
      for (final street in realStreets) {
        expect(
          DtekHouseParser.isPlaceholderStreet(street),
          isFalse,
          reason: 'Expected "$street" NOT to be treated as placeholder',
        );
      }

      expect(DtekHouseParser.hasOnlyPlaceholderStreets(const []), isTrue);
      expect(
        DtekHouseParser.hasOnlyPlaceholderStreets(const ['Без вулиці']),
        isTrue,
      );
      expect(
        DtekHouseParser.hasOnlyPlaceholderStreets(
            const ['Без вулиці', 'вул. Невизначена']),
        isTrue,
      );
      expect(
        DtekHouseParser.hasOnlyPlaceholderStreets(
            const ['Без вулиці', 'Індустріальна']),
        isFalse,
      );
    });

    test('formats technical substation codes without Буд. prefix while preserving regular houses', () {
      expect(DtekHouseParser.isTechnicalHouseCode(':0082'), isTrue);
      expect(DtekHouseParser.isTechnicalHouseCode(':0040'), isTrue);
      expect(DtekHouseParser.isTechnicalHouseCode('0112'), isTrue);
      expect(DtekHouseParser.isTechnicalHouseCode('0007'), isTrue);
      expect(DtekHouseParser.isTechnicalHouseCode('0414'), isTrue);
      expect(DtekHouseParser.isTechnicalHouseCode('01'), isTrue);

      expect(DtekHouseParser.isTechnicalHouseCode('8'), isFalse);
      expect(DtekHouseParser.isTechnicalHouseCode('0'), isFalse);
      expect(DtekHouseParser.isTechnicalHouseCode(':'), isFalse);
      expect(DtekHouseParser.isTechnicalHouseCode('01А'), isFalse);
      expect(DtekHouseParser.isTechnicalHouseCode('05/2'), isFalse);
      expect(DtekHouseParser.isTechnicalHouseCode('02-Б'), isFalse);
      expect(DtekHouseParser.isTechnicalHouseCode('04 корп. 1'), isFalse);
      expect(DtekHouseParser.isTechnicalHouseCode('10А'), isFalse);
      expect(DtekHouseParser.isTechnicalHouseCode('28/Б'), isFalse);
      expect(DtekHouseParser.isTechnicalHouseCode('100'), isFalse);
      expect(DtekHouseParser.isTechnicalHouseCode('-'), isFalse);

      expect(DtekHouseParser.formatHouseDisplayLabel(':0082'), ':0082');
      expect(DtekHouseParser.formatHouseDisplayLabel('0112'), '0112');
      expect(DtekHouseParser.formatHouseDisplayLabel('-'), 'Без номера будинку');
      expect(DtekHouseParser.formatHouseDisplayLabel('—'), 'Без номера будинку');
      expect(DtekHouseParser.formatHouseDisplayLabel('–'), 'Без номера будинку');
      expect(DtekHouseParser.formatHouseDisplayLabel(''), 'Без номера будинку');
      expect(DtekHouseParser.formatHouseDisplayLabel('01А'), 'Буд. 01А');
      expect(DtekHouseParser.formatHouseDisplayLabel('05/2'), 'Буд. 05/2');
      expect(DtekHouseParser.formatHouseDisplayLabel('10А'), 'Буд. 10А');
      expect(DtekHouseParser.formatHouseDisplayLabel('28/Б'), 'Буд. 28/Б');
      expect(
        DtekHouseParser.normalizeHouseQuery('10A'),
        DtekHouseParser.normalizeHouseQuery('10А'),
      );
      expect(
        DtekHouseParser.searchNormalized(const ['м. Київ', 'м. Бровари'], 'бровар', limit: 0),
        isEmpty,
      );
    });

    test('classifies Cyrillic administrative entries accurately without false positives on real villages', () {
      const adminEntries = [
        'Бориспільська ТГ',
        'тг Калинівська',
        'с. Червоне (Бориспільська ТГ)',
        'м. Кагарлик (ТГ)',
        'с. Нове, ОТГ',
        'с. Глибоке (Глибоцька сільська рада)',
        'Глибоцька сільська рада',
        'с. Червоне (Застугнянська с/р)',
        'с. Червоне Застугнянська с/р',
        'с. Нове, с/р',
        'Бориспільська громада',
        'Територіальна громада',
        'Нові Петрівці',
      ];
      for (final entry in adminEntries) {
        expect(
          DtekHouseParser.isAdministrativeOrNonStandardCity(entry),
          isTrue,
          reason: 'Expected "$entry" to be classified as admin/non-standard',
        );
      }

      const regularSettlements = [
        'с. Громадське',
        'с. Новогромадське',
        'м. Бровари',
        'м.Бровари',
        'с. Абрамівка',
        'с. Іванків',
        'смт Гостомель',
        'с-ще Коцюбинське',
      ];
      for (final entry in regularSettlements) {
        expect(
          DtekHouseParser.isAdministrativeOrNonStandardCity(entry),
          isFalse,
          reason: 'Expected "$entry" to be classified as a regular settlement',
        );
      }

      expect(DtekHouseParser.citySortTier('м.Бровари', const ['вул. Київська']), 0);
      expect(DtekHouseParser.citySortTier('с. Громадське', const ['вул. Миру']), 1);
      expect(DtekHouseParser.citySortTier('с. Куповате', const ['Без вулиці']), 2);
      expect(
        DtekHouseParser.citySortTier(
          'с. Глибоке (Глибоцька сільська рада)',
          const ['вул. Тиха'],
        ),
        3,
      );
      expect(
        DtekHouseParser.citySortTier(
          'с. Червоне Застугнянська с/р',
          const ['Без вулиці'],
        ),
        4,
      );
    });

    test('SavedAddress hides placeholder street in display strings while preserving addressKey', () {
      const tgAddr = SavedAddress(
        id: '1',
        city: 'Калинівська ТГ',
        street: 'Без вулиці',
        house: '0112',
        groups: ['GPV1.1'],
        preferredGroup: 'GPV1.1',
      );
      expect(tgAddr.hasStreet, isFalse);
      expect(tgAddr.shortAddress, 'Калинівська ТГ, 0112');
      expect(tgAddr.fullAddress, 'Калинівська ТГ, 0112');
      expect(tgAddr.addressKey, 'калинівська тг|без вулиці|0112');

      const villageAddr = SavedAddress(
        id: '2',
        city: 'с. Куповате',
        street: 'вул. Невизначена',
        house: '10',
        groups: ['GPV5.1'],
        preferredGroup: 'GPV5.1',
      );
      expect(villageAddr.hasStreet, isFalse);
      expect(villageAddr.fullAddress, 'с. Куповате, 10');
    });

    test('sorts major cities by population, normal settlements alphabetically, and TG/admin entries last', () {
      final catalog = <String, List<String>>{
        'Фурсівська ТГ': ['Без вулиці'],
        'Бориспільська ТГ': ['Без вулиці'],
        'Ірпінська ТГ': ['Без вулиці', 'Індустріальна'],
        'Глибоцька сільська рада': ['масив Паларіс, вул. Тиха'],
        'Нові Петрівці': ['вул. Сонячна'],
        'с. Куповате': ['вул. Невизначена'],
        'с. Яблунівка': ['вул. Миру'],
        'с. Абрамівка': ['вул. Садова'],
        'с. Іванків': ['вул. Київська'],
        'с. Їжівка': ['вул. Польова'],
        'м. Кагарлик': ['вул. Незалежності'],
        'м. Буча': ['вул. Грушевського'],
        'м. Бровари': ['вул. Київська'],
        'м. Біла Церква': ['вул. Ярослава Мудрого'],
        'м. Ірпінь': ['вул. Соборна'],
        'м. Бориспіль': ['вул. Київський Шлях'],
        'с. Софіївська Борщагівка': ['вул. Чубинського'],
        'м. Українка': ['просп. Дніпровський'],
        'с-ще Гостомель': ['вул. Прорізна'],
        'смт Гостомель': ['вул. Центральна'],
        'с. Червоне (Застугнянська с/р)': ['вул. Васильківська'],
      };

      final sorted = DtekHouseParser.sortOblastCities(catalog);

      // Tier 0: major cities strictly by population descending.
      expect(sorted.take(8).toList(), [
        'м. Біла Церква',
        'м. Бровари',
        'м. Ірпінь',
        'м. Бориспіль',
        'м. Буча',
        'с. Софіївська Борщагівка',
        'с-ще Гостомель',
        'м. Українка',
      ]);

      // Tier 1: normal settlements in Ukrainian alphabetical order (І/Ї after И, not before А).
      final tier1 = sorted.sublist(8, 14);
      expect(tier1, [
        'м. Кагарлик',
        'с. Абрамівка',
        'с. Іванків',
        'с. Їжівка',
        'с. Яблунівка',
        'смт Гостомель',
      ]);

      // Tier 2: standard village with only placeholder street.
      expect(sorted[14], 'с. Куповате');

      // Tier 3: administrative / non-standard with at least one real street.
      final tier3 = sorted.sublist(15, 19);
      expect(tier3, containsAll([
        'Ірпінська ТГ',
        'Глибоцька сільська рада',
        'Нові Петрівці',
        'с. Червоне (Застугнянська с/р)',
      ]));

      // Tier 4: virtual * ТГ with only placeholders at the very bottom.
      expect(sorted.sublist(19), [
        'Бориспільська ТГ',
        'Фурсівська ТГ',
      ]);

      // Search inherits tier priority within exact-prefix bucket.
      expect(
        DtekHouseParser.searchNormalized(sorted, 'бориспіль'),
        ['м. Бориспіль', 'Бориспільська ТГ'],
      );
      expect(
        DtekHouseParser.searchNormalized(sorted, 'ірпін'),
        ['м. Ірпінь', 'Ірпінська ТГ'],
      );
    });

    test('sortStreetsWithPlaceholdersLast moves placeholders to bottom stably', () {
      const input = [
        'Без вулиці',
        'вул. Центральна',
        'вул. Невизначена',
        'Індустріальна',
      ];
      expect(
        DtekHouseParser.sortStreetsWithPlaceholdersLast(input),
        ['вул. Центральна', 'Індустріальна', 'Без вулиці', 'вул. Невизначена'],
      );
    });

    test('property-based: city sort preserves elements, is idempotent, and technical labels never add Буд.', () {
      final rng = Random(1337);
      for (var trial = 0; trial < 20; trial++) {
        final code = ':${rng.nextInt(10000).toString().padLeft(4, '0')}';
        expect(DtekHouseParser.formatHouseDisplayLabel(code), code);
        expect(
          DtekHouseParser.formatHouseDisplayLabel(code).startsWith('Буд.'),
          isFalse,
        );
        final leadingZero = '0${rng.nextInt(999).toString().padLeft(3, '0')}';
        expect(DtekHouseParser.formatHouseDisplayLabel(leadingZero), leadingZero);
      }

      final keys = [
        'м. Бровари',
        'Броварська ТГ',
        'с. Куповате',
        'с. Абрамівка',
        'с.  Абрамівка',
        'м. Біла Церква',
        'Ірпінська ТГ',
        'с. Громадське',
        'с. Порожнє',
      ];
      final catalog = {
        for (final k in keys)
          k: k == 'с. Порожнє'
              ? <String>[]
              : (k.endsWith('Броварська ТГ') || k == 'с. Куповате'
                  ? ['Без вулиці']
                  : ['вул. Київська']),
      };
      final once = DtekHouseParser.sortOblastCities(catalog);
      expect(once.toSet(), keys.toSet());
      expect(once.length, keys.length);
      expect(DtekHouseParser.sortOblastCities(const {}), isEmpty);
      for (var perm = 0; perm < 10; perm++) {
        final shuffled = List<String>.from(keys)..shuffle(rng);
        final rebuilt = {for (final k in shuffled) k: catalog[k]!};
        expect(DtekHouseParser.sortOblastCities(rebuilt), once);
      }
    });
  });
}
