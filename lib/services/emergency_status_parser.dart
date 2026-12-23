import '../models/dtek_region.dart';
import '../models/emergency_status.dart';
import '../models/kyiv_oblast_raion.dart';
import 'kyiv_oblast_raion_directory.dart';
import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;

/// Parsed emergency classification for a single notice text block.
class ParsedNoticeEmergency {
  final bool active;
  final bool hasGlobal;
  final EmergencyScope? scope;
  final Set<KyivOblastRaion> affectedRaions;
  final bool isPartialWording;

  const ParsedNoticeEmergency({
    required this.active,
    required this.hasGlobal,
    required this.scope,
    required this.affectedRaions,
    required this.isPartialWording,
  });
}

/// Only operational notices count. FAQ text and script contents are excluded.
class EmergencyStatusParser {
  static bool _insideIgnoredElement(Element element) {
    for (Node? parent = element.parentNode;
        parent != null;
        parent = parent.parentNode) {
      if (parent is Element &&
          ['script', 'style', 'template', 'noscript']
              .contains(parent.localName)) {
        return true;
      }
    }
    return false;
  }

  static String _text(Node node) {
    if (node is Text) return node.data;
    if (node is Element &&
        ['script', 'style', 'template', 'noscript', 'button', 'svg']
            .contains(node.localName)) {
      return '';
    }
    final content = node.nodes.map(_text).join();
    return node is Element &&
            ['p', 'div', 'br', 'li', 'h2', 'h3', 'h4', 'h5', 'h6']
                .contains(node.localName)
        ? '$content\n'
        : content;
  }

  static final _numericDot = RegExp(r'(?<=\d)\.(?=\d)');
  static final _abbreviationDot = RegExp(
      r'(^|[\s(,«"—–-])(м|с|смт|с-ще|вул|пров|просп|пр-т|бульв|б-р|буд|кв)\.(?=\s*[а-яіїєґ0-9])');
  static final _emergency = RegExp(
      r'(?<![а-яіїєґ])(?:екстрен[а-яіїєґ]*|аварі(?:йн[а-яіїєґ]*(?:-(?:відновлювальн|ремонтн)[а-яіїєґ]*)?|[яюїйє][а-яіїєґ]*))(?:\s+(?:відключен|вимкнен|знеструмлен|робот)[а-яіїєґ]*)?');
  static const _cancellationWords =
      r'(?:скасован[а-яіїєґ]*|відмінен[а-яіїєґ]*|припинен[а-яіїєґ]*|ліквідован[а-яіїєґ]*|усунут[а-яіїєґ]*|усунен[а-яіїєґ]*|завершен[а-яіїєґ]*|не діють|не застосовуються|не застосовують|не вводяться|не запроваджуються|не введен[а-яіїєґ]*|не запроваджен[а-яіїєґ]*|немає|відсутн[а-яіїєґ]*)';
  static const _cancellationFiller =
      r"(?:(?:електроенергії|наслідк[а-яіїєґ]*|повністю|вже|було|були|наразі|більше|(?:в|у|на)\s+(?:(?:електро)?мереж|ліні|підстанці|енергооб['’ʼ]?єкт)[а-яіїєґ]*)\s+)*";
  static final _cancelled =
      RegExp('$_cancellationWords\\s+$_cancellationFiller${_emergency.pattern}|'
          '${_emergency.pattern}\\s+$_cancellationFiller$_cancellationWords');
  static final _hypothetical = RegExp(
      r'(?<![а-яіїєґ])(?:якщо|(?:у|в)\s+(?:разі|випадку)|чи\s+є|уникн|запобіг|не допуст|недопущ|будуть)');
  static final _standard = RegExp(
      r'(?:введені|введено|запроваджені|запроваджено|застосовуються|діють)\s+екстрені відключення|екстрені відключення\s+(?:введені|введено|запроваджені|запроваджено|діють|застосовуються)');
  static final _local =
      RegExp(r'район|частин|частков|окрем|громад|населен|вулиц|адрес|локаль');
  static final _partialWording =
      RegExp(r'частков|частин|окрем|локаль|вулиц|адрес|можлив|можуть|може');
  static final _otherRaionsCatchAll = RegExp(
      r'(?<![а-яіїєґ])(?:(?:в|у|та|і|й)\s+інших\s+(?:район|громад|населен)|решт[іау]\s+(?:област|район)|та\s+інших(?:\s+район)?)');
  static final _whole = RegExp(
      r'(?:всій|усій|всю|усю)\s+област|(?:всіх|усіх)\s+(?:район|громад)|'
      r'(?:всьому|усьому)\s+(?:києв|міст)|'
      r'по\s+(?:(?:всьому|усьому)\s+)?(?:києву|місту)');
  static final _uncertain = RegExp(r'можлив|можуть|може');
  static final _unscheduledOutage = RegExp(
      r"(?<![а-яіїєґ])(?:знеструмлен[а-яіїєґ]*|без\s+(?:світла|електропостачання|електроенергії)|пошкоджен[а-яіїєґ]*\s+(?:(?:електро)?мереж|ліні|підстанці|енергооб['’ʼ]?єкт)[а-яіїєґ]*)");
  static final _outageResolved = RegExp(
      r'(?<![а-яіїєґ])(?:(?:відновлен|заживлен|ліквідован|усунут|усунен|скасован|завершен)[оіаей](?![а-яіїєґ])|повернул[иао](?![а-яіїєґ])|немає|відсутн[а-яіїєґ]*|планов[а-яіїєґ]*)');
  static final _schedulesSuspended = RegExp(
      r"(?<![а-яіїєґ])графік[а-яіїєґ]*(?:\s+[а-яіїєґ'’ʼ-]+){0,4}\s+не\s+(?:діють|застосовуються|застосовують|працюють)");

  static List<String> _splitSentences(String normalized) => normalized
      .replaceAll(_numericDot, '/')
      .replaceAllMapped(_abbreviationDot, (match) => '${match[1]}${match[2]} ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .split(RegExp(r'[.!?;]'));

  static bool? parse(String html, {DtekRegion region = DtekRegion.krem}) =>
      parseObservation(html, 1, region: region)?.active;

  /// Analyses a plain-text DTEK operational notice to extract emergency status,
  /// geographic [EmergencyScope], affected Kyiv Oblast raions, and whether the
  /// notice uses partial wording (`частково`, `аварія`, `можливі`, etc.).
  static ParsedNoticeEmergency analyzeNoticeText(
    String source, {
    DtekRegion region = DtekRegion.krem,
  }) {
    final text = source
        .toLowerCase()
        .replaceAll('i', 'і')
        .replaceAll(RegExp(r'\s+'), ' ');
    var hasEmergency = false;
    var hasGlobalEmergency = false;
    var hasUnscheduledOutage = false;
    var hasSchedulesSuspended = false;
    var hasUnscopedEmergency = false;
    var hasPartial = false;
    final emergencyRaions = <KyivOblastRaion>{};
    final outageRaions = <KyivOblastRaion>{};
    var hasUnscopedOutage = false;

    for (final part in _splitSentences(text)) {
      final sentence = part.replaceAll(_cancelled, '');
      if (_hypothetical.hasMatch(sentence)) {
        continue;
      }
      final sentenceRaions = region == DtekRegion.krem
          ? KyivOblastRaionDirectory.extractMentionedRaions(sentence)
          : const <KyivOblastRaion>{};

      if (_emergency.hasMatch(sentence)) {
        hasEmergency = true;
        final isWholeSentence = _whole.hasMatch(sentence);
        final isLocalSentence =
            (_local.hasMatch(sentence) || sentenceRaions.isNotEmpty) &&
                !isWholeSentence;
        if (_standard.hasMatch(sentence) &&
            !_uncertain.hasMatch(sentence) &&
            !isLocalSentence) {
          hasGlobalEmergency = true;
        }
        if (_partialWording.hasMatch(sentence)) {
          hasPartial = true;
        }
        if (region == DtekRegion.krem) {
          if (isWholeSentence ||
              _otherRaionsCatchAll.hasMatch(sentence) ||
              sentenceRaions.isEmpty) {
            hasUnscopedEmergency = true;
          } else {
            emergencyRaions.addAll(sentenceRaions);
          }
        }
      }
      if (_unscheduledOutage.hasMatch(sentence) &&
          !_outageResolved.hasMatch(sentence)) {
        hasUnscheduledOutage = true;
        if (_partialWording.hasMatch(sentence)) {
          hasPartial = true;
        }
        if (region == DtekRegion.krem) {
          if (_whole.hasMatch(sentence) ||
              _otherRaionsCatchAll.hasMatch(sentence) ||
              sentenceRaions.isEmpty) {
            hasUnscopedOutage = true;
          } else {
            outageRaions.addAll(sentenceRaions);
          }
        }
      }
      if (_schedulesSuspended.hasMatch(sentence)) {
        hasSchedulesSuspended = true;
      }
    }

    var active = hasEmergency;
    final combinedRaions = <KyivOblastRaion>{...emergencyRaions};
    var unscoped = hasUnscopedEmergency;
    if (!hasEmergency && hasUnscheduledOutage && hasSchedulesSuspended) {
      active = true;
      combinedRaions.addAll(outageRaions);
      unscoped = hasUnscopedOutage;
    }

    if (!active) {
      return const ParsedNoticeEmergency(
        active: false,
        hasGlobal: false,
        scope: null,
        affectedRaions: <KyivOblastRaion>{},
        isPartialWording: false,
      );
    }

    if (hasGlobalEmergency) {
      return const ParsedNoticeEmergency(
        active: true,
        hasGlobal: true,
        scope: EmergencyScope.global,
        affectedRaions: <KyivOblastRaion>{},
        isPartialWording: false,
      );
    }

    final orderedRaions = KyivOblastRaion.parseSet(combinedRaions);
    if (region == DtekRegion.krem &&
        !unscoped &&
        orderedRaions.isNotEmpty &&
        orderedRaions.length < KyivOblastRaion.values.length) {
      return ParsedNoticeEmergency(
        active: true,
        hasGlobal: false,
        scope: EmergencyScope.raions,
        affectedRaions: orderedRaions,
        isPartialWording: hasPartial,
      );
    }

    return ParsedNoticeEmergency(
      active: true,
      hasGlobal: false,
      scope: EmergencyScope.oblastPartial,
      affectedRaions: orderedRaions,
      isPartialWording: true,
    );
  }

  /// Combines emergency observations from `/ua/shutdowns` ([primary]) and the
  /// operator homepage `/ua` ([secondary]). DTEK sometimes displays a site
  /// maintenance banner on `/ua/shutdowns` while publishing the active outage
  /// notice exclusively on `/ua`.
  static EmergencyObservation? mergeObservations(
    EmergencyObservation? primary,
    EmergencyObservation? secondary,
  ) {
    if (primary != null && primary.active && !primary.isPossible) {
      return primary;
    }
    if (secondary != null && secondary.active) {
      if (primary == null || !primary.active) return secondary;
      if (primary.isPossible && !secondary.isPossible) return secondary;
      return primary;
    }
    return primary ?? secondary;
  }

  /// A readable operational modal is evidence even when its wording changes.
  /// A challenge, empty modal or incomplete page is still unknown.
  static EmergencyObservation? parseObservation(
    String html,
    int observedAt, {
    DtekRegion region = DtekRegion.krem,
  }) {
    if (html.isEmpty ||
        RegExp(r'_Incapsula_Resource|cf-browser-verification|Just a moment\.\.\.')
            .hasMatch(html)) {
      return null;
    }
    final document = html_parser.parse(html);
    final notices = document
        .querySelectorAll('#modal-attention, .m-attention, .modal-attention')
        .where((notice) => !_insideIgnoredElement(notice))
        .toList();
    final states = <bool>{};
    var hasGlobal = false;
    var hasUnscopedActive = false;
    final affectedRaions = <KyivOblastRaion>{};
    final texts = <String>{};
    for (final notice in notices) {
      final source = _text(notice)
          .split('\n')
          .map((line) => line.replaceAll(RegExp(r'\s+'), ' ').trim())
          .where((line) => line.isNotEmpty)
          .join('\n\n');
      if (source.isEmpty) continue;
      texts.add(source);
      final parsed = analyzeNoticeText(source, region: region);
      // Cancellation of global restrictions can coexist with a local accident.
      if (parsed.active) {
        states.add(true);
        hasGlobal = hasGlobal || parsed.hasGlobal;
        if (parsed.scope == EmergencyScope.raions) {
          affectedRaions.addAll(parsed.affectedRaions);
        } else if (parsed.scope != EmergencyScope.global) {
          hasUnscopedActive = true;
          affectedRaions.addAll(parsed.affectedRaions);
        }
      } else {
        states.add(false);
      }
    }
    if (states.length == 1) {
      final active = states.single;
      final orderedRaions =
          active ? KyivOblastRaion.parseSet(affectedRaions) : const <KyivOblastRaion>{};
      final EmergencyScope? scope;
      if (!active) {
        scope = null;
      } else if (hasGlobal) {
        scope = EmergencyScope.global;
      } else if (region == DtekRegion.krem &&
          !hasUnscopedActive &&
          orderedRaions.isNotEmpty &&
          orderedRaions.length < KyivOblastRaion.values.length) {
        scope = EmergencyScope.raions;
      } else {
        scope = EmergencyScope.oblastPartial;
      }
      return EmergencyObservation(
        active,
        observedAt,
        region: region,
        confirmed: true,
        isPossible: active && !hasGlobal,
        noticeText: texts.join('\n\n'),
        scope: scope,
        affectedRaions:
            scope == EmergencyScope.global ? const <KyivOblastRaion>{} : orderedRaions,
      );
    }
    if (states.isNotEmpty || notices.isNotEmpty) return null;
    // A script-only bridge, a login page and incomplete HTML are not evidence
    // of cancellation. Require a complete recognizable DTEK schedule page.
    final complete =
        RegExp(r'<html(?:\s|>)', caseSensitive: false).hasMatch(html) &&
            RegExp(r'<body(?:\s|>)', caseSensitive: false).hasMatch(html) &&
            RegExp(r'</body\s*>', caseSensitive: false).hasMatch(html) &&
            RegExp(r'</html\s*>', caseSensitive: false).hasMatch(html) &&
            RegExp(r'DisconSchedule\.fact\s*=').hasMatch(html);
    return complete
        ? EmergencyObservation(false, observedAt,
            region: region, confirmed: true)
        : null;
  }
}
