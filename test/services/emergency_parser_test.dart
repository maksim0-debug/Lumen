import 'dart:io';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:lumen/models/emergency_status.dart';
import 'package:lumen/services/parser_service.dart';
import 'package:lumen/services/emergency_status_parser.dart';

void main() {
  group('ParserService Emergency Shutdown Extraction Tests', () {
    final cases = jsonDecode(File('test/fixtures/emergency_status_cases.json')
        .readAsStringSync()) as List<dynamic>;
    for (final item in cases.cast<Map<String, dynamic>>()) {
      test(item['name'] as String, () {
        expect(
            ParserService.analyzeEmergencyStatus(item['html'] as String)
                .isEmergency,
            item['active']);
        if (item.containsKey('possible')) {
          final observation = EmergencyStatusParser.parseObservation(
              item['html'] as String, 1)!;
          expect(observation.isPossible, item['possible']);
          expect(observation.confirmed, true);
          if (item.containsKey('noticeText')) {
            expect(observation.noticeText, item['noticeText']);
          }
          if (item.containsKey('scope')) {
            expect(observation.scope?.id, item['scope']);
          }
          if (item.containsKey('affectedRaions')) {
            expect(
              observation.affectedRaions.map((r) => r.id).toList(),
              item['affectedRaions'],
            );
          }
        }
      });
    }

    test(
        'extractEmergencyStatus returns false when only FAQ mentions emergency outages without modal',
        () {
      const faqHtmlOnly = '''
<!DOCTYPE html>
<html>
<head><title>Розклад відключень</title></head>
<body>
  <div class="faq">
    <p>Спершу перевірте, чи є інформація про аварійні, графіки або екстрені відключення за вашою адресою.</p>
    <p>Якщо немає світла у білій зоні графіка – це можуть бути екстрені відключення.</p>
    <p>Чим відрізняються стабілізаційні відключення за графіками та екстрені відключення?</p>
  </div>
</body>
</html>
''';

      final isEmergency = ParserService.extractEmergencyStatus(faqHtmlOnly);
      expect(isEmergency, isFalse);
    });

    test('extractEmergencyStatus returns false for empty or regular HTML', () {
      expect(ParserService.extractEmergencyStatus(''), isFalse);
      expect(
          ParserService.extractEmergencyStatus(
              '<html><body><h1>Hello</h1></body></html>'),
          isFalse);
    });

    test(
        'extractEmergencyStatus detects modal-attention with exact intro phrase',
        () {
      const modalHtml = '''
<div class="m-attention micromodal-slide" id="modal-attention" aria-hidden="true">
  <div class="modal__overlay">
    <div class="modal__container">
      <div class="m-attention__body">
        <div class="m-attention__text">
          <p>За наказом НЕК Укренерго <strong>введені екстрені відключення</strong> електроенергії.<br />Графіки відключень при цьому не діють.</p>
        </div>
      </div>
    </div>
  </div>
</div>
''';

      expect(ParserService.extractEmergencyStatus(modalHtml), isTrue);
    });

    test(
        'extractEmergencyStatus returns false if modal-attention has unrelated text',
        () {
      const unrelatedModalHtml = '''
<div class="m-attention micromodal-slide" id="modal-attention" aria-hidden="true">
  <div class="modal__overlay">
    <div class="modal__container">
      <div class="m-attention__body">
        <div class="m-attention__text">
          <p>Технічні роботи на сайті з 02:00 до 03:00.</p>
        </div>
      </div>
    </div>
  </div>
</div>
''';
      expect(ParserService.extractEmergencyStatus(unrelatedModalHtml), isFalse);
    });

    test('extractEmergencyStatus handles uppercase and Cyrillic variations',
        () {
      const upperHtml = '''
<div id="modal-attention">
  <div class="m-attention__text">
    ЗА НАКАЗОМ НЕК УКРЕНЕРГО ВВЕДЕНІ ЕКСТРЕНІ ВІДКЛЮЧЕННЯ
  </div>
</div>
''';
      expect(ParserService.extractEmergencyStatus(upperHtml), isTrue);
    });

    test(
        'extractEmergencyStatus returns false for planned outage warnings in modal',
        () {
      const plannedHtml = '''
<div id="modal-attention">
  <div class="m-attention__text">
    Введені планові ремонтні роботи в мережі.
  </div>
</div>
''';
      expect(ParserService.extractEmergencyStatus(plannedHtml), isFalse);
    });

    test(
        'detects all Ukrainian inflections of accident noun as possible emergency',
        () {
      const inflections = [
        'Сталася аварія в мережі.',
        'Через аварію знеструмлено частину споживачів.',
        'Внаслідок аварії в мережі діють обмеження.',
        'У зв’язку з аварією на підстанції можливі затримки.',
        'Зафіксовані аварії на лініях електропередач.',
        'Через аваріях на підстанціях знеструмлено вулиці.',
        'Через аварiю в мережi знеструмлено частково м. Бiла Церква.',
      ];
      for (final text in inflections) {
        final observation = EmergencyStatusParser.parseObservation(
          '<div id="modal-attention"><p>$text</p></div>',
          1000,
        );
        expect(observation, isNotNull, reason: text);
        expect(observation!.active, isTrue, reason: text);
        expect(observation.isPossible, isTrue, reason: text);
      }
    });

    test(
        'handles Latin i homoglyphs in suspended schedules fallback and abbreviations',
        () {
      const html = '''
<div id="modal-attention">
  <p>За наказом НЕК Укренерго 23.12 дiють стабiлiзацiйнi вiдключення.</p>
  <p>Через пошкодження мережi знеструмлено частково м. Бiла Церква та Бiлоцеркiвський район. Тут графiки не дiють.</p>
</div>
''';
      final observation = EmergencyStatusParser.parseObservation(html, 1000);
      expect(observation, isNotNull);
      expect(observation!.active, isTrue);
      expect(observation.isPossible, isTrue);
    });

    test(
        'does not merge distinct sentences ending in oblast or hour abbreviations',
        () {
      const html = '''
<div id="modal-attention">
  <p>Роботи тривають до 18:00 год. Екстрені відключення скасовано.</p>
</div>
''';
      final observation = EmergencyStatusParser.parseObservation(html, 1000);
      expect(observation, isNotNull);
      expect(observation!.active, isFalse);
      expect(observation.isPossible, isFalse);
    });

    test(
        'does not produce false positives on randomized benign stabilization notices',
        () {
      const dates = ['01.01', '23.12', '31.12.2026'];
      const phrases = [
        'діють стабілізаційні відключення електроенергії',
        'обмежень електроенергії немає, графіки відключень не діють',
        'планові ремонтні роботи для безаварійної роботи мережі',
        'аварію в мережі повністю ліквідовано',
        'наслідки аварії усунуто, світло повернули всім абонентам',
        'у випадку аварії перевірте, чи є аварія за вашою адресою',
        'аварійно-відновлювальні роботи завершено',
      ];
      for (final date in dates) {
        for (final phrase in phrases) {
          final html =
              '<div id="modal-attention"><p>На $date $phrase.</p></div>';
          final observation =
              EmergencyStatusParser.parseObservation(html, 1000);
          expect(observation, isNotNull, reason: '$date: $phrase');
          expect(observation!.active, isFalse, reason: '$date: $phrase');
          expect(observation.isPossible, isFalse, reason: '$date: $phrase');
        }
      }
    });

    test(
        'parses real DTEK homepage newdesign-modal HTML with inline spans and OK button',
        () {
      const liveHomepageModal = '''
<div class="m-attention micromodal-slide newdesign-modal is-open" id="modal-attention" aria-hidden="false">
  <div class="modal__overlay modal__overlay--opacity" tabindex="-1" data-micromodal-close="">
    <div class="modal__container m-attention__container modal__container--firstPopup" role="dialog" aria-modal="true">
      <div class="modal__container__inner">
        <div class="modal__head"><h6 class="modal__title">Шановні клієнти!</h6></div>
        <div class="m-attention__body">
          <div class="m-attention__text"><p>За наказом НЕК Укренерго <strong>23.12</strong><span data-teams="true">&nbsp;</span>діють <strong>стабілізаційні відключення електроенергії</strong>.&nbsp;Через аварію в мережі знеструмлено частково <strong>м. Біла Церква та Білоцерківський</strong> район. Тут графіки не діють.</p></div>
        </div>
      </div>
      <button class="modal__close m-attention__close modal__close__ok">Добре</button>
    </div>
  </div>
</div>
''';
      final observation =
          EmergencyStatusParser.parseObservation(liveHomepageModal, 2000);
      expect(observation, isNotNull);
      expect(observation!.active, isTrue);
      expect(observation.isPossible, isTrue);
      expect(observation.confirmed, isTrue);
      expect(observation.noticeText, contains('Біла Церква'));
      expect(observation.noticeText, isNot(contains('Добре')));
    });

    test('mergeObservations prioritizes active homepage notice over shutdowns maintenance banner',
        () {
      const maintenanceShutdowns = EmergencyObservation(
        false,
        1000,
        confirmed: true,
        noticeText: 'Ми проводимо технічні роботи',
      );
      const localHomeAccident = EmergencyObservation(
        true,
        1005,
        confirmed: true,
        isPossible: true,
        noticeText: 'Через аварію в мережі знеструмлено частково м. Біла Церква.',
      );
      const globalEmergency = EmergencyObservation(
        true,
        1010,
        confirmed: true,
        isPossible: false,
        noticeText: 'Введені екстрені відключення.',
      );

      final mergedLocal = EmergencyStatusParser.mergeObservations(
          maintenanceShutdowns, localHomeAccident);
      expect(mergedLocal, same(localHomeAccident));

      final mergedGlobalOnPrimary = EmergencyStatusParser.mergeObservations(
          globalEmergency, localHomeAccident);
      expect(mergedGlobalOnPrimary, same(globalEmergency));

      final mergedUpgradeToGlobal = EmergencyStatusParser.mergeObservations(
          localHomeAccident, globalEmergency);
      expect(mergedUpgradeToGlobal, same(globalEmergency));

      final mergedBothInactive = EmergencyStatusParser.mergeObservations(
          maintenanceShutdowns,
          const EmergencyObservation(false, 1005, confirmed: true));
      expect(mergedBothInactive, same(maintenanceShutdowns));

      final mergedFallbackOnly =
          EmergencyStatusParser.mergeObservations(maintenanceShutdowns, null);
      expect(mergedFallbackOnly, same(maintenanceShutdowns));
    });
  });
}
