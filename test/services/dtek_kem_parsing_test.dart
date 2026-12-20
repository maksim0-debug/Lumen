import 'dart:convert';
import 'dart:io';

import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumen/models/dtek_region.dart';
import 'package:lumen/services/android_fetch_diagnostics.dart';
import 'package:lumen/services/dtek_house_parser.dart';
import 'package:lumen/services/dtek_snapshot.dart';
import 'package:lumen/services/emergency_status_parser.dart';
import 'package:lumen/services/parser_service.dart';
import 'package:lumen/services/parser_transport_policy.dart';

void main() {
  group('KEM fixture and DtekSnapshot dynamic discovery', () {
    test('discovers exact 60 active groups from fact.data, ignoring preset keys', () {
      final fixture = jsonDecode(
        File('test/fixtures/kyiv-2026-11-13.json').readAsStringSync(),
      ) as Map<String, dynamic>;
      final now = DateTime.utc(2026, 11, 13, 12);
      final snapshot = DtekSnapshot.parse(
        jsonEncode(fixture['fact']),
        null,
        now: now,
        region: DtekRegion.kem,
      );

      expect(snapshot.region, DtekRegion.kem);
      expect(snapshot.todayDate, '2026-11-13');
      expect(snapshot.update, '13.11.2026 09:37');
      expect(snapshot.schedules, hasLength(60));
      expect(snapshot.schedules.keys.first, 'GPV1.1');
      expect(snapshot.schedules.keys.last, 'GPV60.1');
      expect(snapshot.schedules.keys.contains('GPV1.2'), isFalse);
      expect(snapshot.schedules['GPV10.1']!.today.hours, hasLength(24));
    });

    test('fails closed on KEM midnight rollover empty fact.data array', () {
      final stamp = DateTime.utc(2026, 11, 12, 22).millisecondsSinceEpoch ~/ 1000;
      final rollover = jsonEncode({
        'today': stamp,
        'update': '13.11.2026 00:02',
        'data': <Object>[],
      });
      expect(
        () => DtekSnapshot.parse(
          rollover,
          null,
          now: DateTime.utc(2026, 11, 13, 0, 5),
          region: DtekRegion.kem,
        ),
        throwsFormatException,
      );
    });
  });

  group('DtekHouseParser KEM array streets and multi-digit queues', () {
    test('extracts DisconSchedule.streets flat array under fixedCityName', () {
      const html = '''
        <script>
          DisconSchedule.streets = ["вул. Хрещатик", "просп. Перемоги", "вул. Шевченка"];
        </script>
      ''';
      final catalog = DtekHouseParser.extractStreetsCatalogFromHtml(
        html,
        fixedCityName: DtekRegionConfig.kem.fixedCityName,
      );
      expect(catalog.keys, ['м. Київ']);
      expect(catalog['м. Київ'], ['вул. Хрещатик', 'просп. Перемоги', 'вул. Шевченка']);

      final fromAjax = DtekHouseParser.parseStreetsMap(
        {'result': true, 'streets': ['вул. Богдана Хмельницького']},
        fixedCityName: 'м. Київ',
      );
      expect(fromAjax['м. Київ'], ['вул. Богдана Хмельницького']);
    });

    test('normalizes multi-digit KEM queues while keeping KREM strict', () {
      expect(
        DtekHouseParser.normalizeGroups(
          ['GPV60.1', 'GPV2.1', 'GPV10.1', '100.2'],
          region: DtekRegion.kem,
        ),
        ['GPV60.1', 'GPV2.1', 'GPV10.1', 'GPV100.2'],
      );
      expect(
        DtekHouseParser.normalizeGroups(
          ['GPV60.1', 'GPV2.1', 'GPV10.1'],
          region: DtekRegion.krem,
        ),
        ['GPV2.1'],
      );
    });

    test('preserves house corpus and fraction keys without collapsing', () {
      final response = <String, dynamic>{
        'result': true,
        'updateTimestamp': '10:00 13.11.2026',
        'data': {
          '1': {'type': '', 'sub_type': '', 'start_date': '', 'end_date': '', 'sub_type_reason': ['GPV1.1']},
          '1/к.1': {'type': '', 'sub_type': '', 'start_date': '', 'end_date': '', 'sub_type_reason': ['GPV18.1']},
          '1 корп.1': {'type': '', 'sub_type': '', 'start_date': '', 'end_date': '', 'sub_type_reason': ['GPV60.1']},
        },
      };
      final houses = DtekHouseParser.parseGetHomeNumResponse(
        response,
        city: 'м. Київ',
        street: 'вул. Хрещатик',
        region: DtekRegion.kem,
      );
      expect(DtekHouseParser.findHouseInStreetMap(houses, '1/к.1')?.groups, ['GPV18.1']);
      expect(DtekHouseParser.findHouseInStreetMap(houses, '1 корп.1')?.groups, ['GPV60.1']);
      expect(DtekHouseParser.findHouseInStreetMap(houses, '1')?.groups, ['GPV1.1']);
      expect(houses['1 корп.1']!.region, DtekRegion.kem);
    });
  });

  group('Cookie jar origin isolation and ParserService per-region sessions', () {
    test('replaceFromWebView replaces only target origin cookies', () {
      final now = DateTime.utc(2026, 11, 13, 12);
      final kremUri = DtekRegionConfig.krem.shutdownsUri;
      final kemUri = DtekRegionConfig.kem.shutdownsUri;
      final jar = ParserCookieJar();

      jar.replaceFromWebView([Cookie(name: 'krem_sess', value: 'A')], kremUri, now);
      jar.replaceFromWebView([Cookie(name: 'kem_sess', value: 'B')], kemUri, now);

      expect(jar.header(kremUri, now), 'krem_sess=A');
      expect(jar.header(kemUri, now), 'kem_sess=B');

      jar.replaceFromWebView([Cookie(name: 'kem_sess', value: 'C')], kemUri, now);
      expect(jar.header(kremUri, now), 'krem_sess=A');
      expect(jar.header(kemUri, now), 'kem_sess=C');
    });

    test('ParserService.forRegion isolates verification holds and cookies', () {
      final krem = ParserService.forRegion(DtekRegion.krem);
      final kem = ParserService.forRegion(DtekRegion.kem);
      addTearDown(() {
        krem.clearInteractiveChallenge();
        kem.clearInteractiveChallenge();
      });
      expect(krem.targetUri, DtekRegionConfig.krem.shutdownsUri);
      expect(kem.targetUri, DtekRegionConfig.kem.shutdownsUri);
      krem.markInteractiveChallengeRequired(reason: 'krem_captcha');
      expect(krem.isVerificationRequired, isTrue);
      expect(kem.isVerificationRequired, isFalse);

      expect(
        ParserService.cycleGroupFor(['GPV1.1', 'GPV10.1', 'GPV60.1'], 'GPV10.1', 1),
        'GPV60.1',
      );
      expect(
        ParserService.cycleGroupFor(['GPV1.1', 'GPV10.1', 'GPV60.1'], 'GPV1.1', -1),
        'GPV60.1',
      );
    });
  });

  group('EmergencyStatusParser Kyiv city phrasing and SSR modals', () {
    test('ignores non-emergency maintenance text in SSR aria-hidden modal', () {
      const html = '''
        <html><body>
          <div id="modal-attention" class="m-attention" aria-hidden="true">
            <p>Ми проводимо технічні роботи, деякі сервіси тимчасово недоступні.</p>
          </div>
          <script>DisconSchedule.fact = {"data":{}};</script>
        </body></html>
      ''';
      final obs = EmergencyStatusParser.parseObservation(
        html,
        1000,
        region: DtekRegion.kem,
      );
      expect(obs, isNotNull);
      expect(obs!.active, isFalse);
      expect(obs.region, DtekRegion.kem);
    });

    test('detects active Kyiv-wide SSR emergency modal as non-local', () {
      const html = '''
        <html><body>
          <div id="modal-attention" class="m-attention micromodal-slide" aria-hidden="true">
            <p>Застосовуються екстрені відключення по всьому Києву та у всіх районах.</p>
          </div>
        </body></html>
      ''';
      final obs = EmergencyStatusParser.parseObservation(
        html,
        1000,
        region: DtekRegion.kem,
      );
      expect(obs, isNotNull);
      expect(obs!.active, isTrue);
      expect(obs.isPossible, isFalse);
      expect(obs.region, DtekRegion.kem);
    });

    test('validationReason recognizes incomplete schedule messages broadly', () {
      expect(
        AndroidFetchDiagnostics.validationReason(
          const FormatException('Incomplete schedule for GPV60.1'),
        ),
        'incomplete_group',
      );
      expect(
        AndroidFetchDiagnostics.validationReason(
          const FormatException('Incomplete schedule for 18.1'),
        ),
        'incomplete_group',
      );
    });
  });
}
