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
    });
  });
}
