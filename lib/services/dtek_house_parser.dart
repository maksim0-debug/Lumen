import 'dart:convert';

import '../models/address_models.dart';
import '../models/dtek_region.dart';
import 'parser_service.dart';

/// Pure, deterministic parser for DTEK Kyiv Regional Power Grids address catalog,
/// CSRF metadata, `/ua/ajax` `getHomeNum` responses, and verbatim notice rendering.
class DtekHouseParser {
  static const String _noBlackoutMessage =
      'Якщо в даний момент у вас відсутнє світло, імовірно виникла аварійна '
      'ситуація, або діють стабілізаційні або екстрені відключення. Просимо '
      'перевірити інформацію через 15 хвилин, саме стільки часу потрібно для '
      'оновлення даних на сайті.';

  static const String _extraNoBlackoutMessage =
      'У разі відсутності світла у зоні, що гарантує його наявність '
      '(на графіку – білий колір), оформіть заявку нижче.';

  static const String _voluntarilyMessage =
      'Для отримання інформації про графік відключень за Вашою адресою '
      'звертайтеся до ОСББ/ЖЕК/Керуючої компанії.';

  static const String _unscheduledEmergencyWarning =
      'Увага!\nГрафіки стабілізаційних відключень не діють. Час відновлення '
      'світла може змінюватись відповідно до ситуації в енергосистемі та '
      'команд НЕК Укренерго';

  static final RegExp _emergencyUnscheduledPattern =
      RegExp(r'екстрен[а-яіїєґ]*');
  static final RegExp _emergencyRepairPattern = RegExp(r'аварійн[а-яіїєґ]*');
  static final RegExp _stabilizationPattern = RegExp(
      r'стабілізаційн[а-яіїєґ]*|графік[а-яіїєґ]*\s+погодинн|погодинн[а-яіїєґ]*\s+відключ');
  static final RegExp _plannedPattern = RegExp(r'планов[а-яіїєґ]*');
  static final RegExp _prefixStripPattern = RegExp(
      r'^(?:м\.|с\.|смт\.?|с-ще|сел\.|вул\.|пров\.|просп\.|пр-т|бульв\.|б-р|пл\.|наб\.|шосе|туп\.|узвіз|ж/м|с/т|ст\.|масив)\s*',
      caseSensitive: false);
  static const String _cyr = r'а-яіїєґ';
  static final RegExp _whitespacePattern = RegExp(r'\s+');
  static final RegExp _naturalSplitPattern = RegExp(r'\d+|\D+');
  static final RegExp _settlementDotSpacingPattern = RegExp(
      r'^(м|с|смт|сел|хут|х|ст)\.\s*',
      caseSensitive: false);
  static final RegExp _standardSettlementPrefixPattern = RegExp(
      r'^(?:м\.|с\.|смт\.?|с-ще|сел\.|хут\.|х\.|ст\.)\s*\S',
      caseSensitive: false);
  static final RegExp _adminCityPattern = RegExp(
      '(?:^|[^$_cyr])(?:тг|тт|отг|с/р)(?:\$|[^$_cyr])'
      '|(?:^|[^$_cyr])(?:громад(?:а|и|і|у|ою|ам|ами|ах)?|територіальн[$_cyr]*|сільськ[$_cyr]*\\s+рад[$_cyr]*)(?:\$|[^$_cyr])',
      caseSensitive: false);
  static final RegExp _colonTechCodePattern = RegExp(r'^:\S+');
  static final RegExp _leadingZeroCodePattern = RegExp(r'^0\d+$');

  /// Major Kyiv Oblast cities and urban settlements (~15k+ population,
  /// ordered descending by official Derzhstat 2022 figures / verified data).
  static const List<String> majorKyivOblastCitiesByPopulation = [
    'м. Біла Церква',
    'м. Бровари',
    'м. Ірпінь',
    'м. Бориспіль',
    'м. Фастів',
    'м. Вишневе',
    'м. Буча',
    'м. Васильків',
    'м. Боярка',
    'м. Обухів',
    'м. Вишгород',
    'м. Переяслав',
    'с. Софіївська Борщагівка',
    'м. Славутич',
    'м. Яготин',
    'с-ще Коцюбинське',
    'с-ще Гостомель',
    'м. Березань',
    'м. Богуслав',
    'м. Сквира',
    'м. Українка',
  ];

  static final Map<String, int> _majorCityRank = {
    for (var i = 0; i < majorKyivOblastCitiesByPopulation.length; i++)
      _normalizeSearchText(majorKyivOblastCitiesByPopulation[i]): i,
  };

  static const String _ukrainianAlphabet =
      'абвгґдеєжзиіїйклмнопрстуфхцчшщьюя';
  static final Map<int, int> _ukrainianOrder = {
    for (var i = 0; i < _ukrainianAlphabet.length; i++)
      _ukrainianAlphabet.codeUnitAt(i): i,
  };

  /// Returns `true` when [street] is a synthetic DTEK placeholder rather than
  /// a real street name (e.g. `""`, `"."`, `"Без вулиці"`, `"вул. Невизначена"`).
  static bool isPlaceholderStreet(String street) =>
      isPlaceholderStreetName(street);

  /// Returns `true` when [streets] is empty or contains only placeholders.
  static bool hasOnlyPlaceholderStreets(Iterable<String> streets) =>
      streets.every(isPlaceholderStreet);

  /// Returns `true` when [city] refers to Kyiv city itself (`"м. Київ"`, `"Київ"`).
  static bool isKyivCityEntry(String city) {
    final normalized = _normalizeSearchText(city);
    if (normalized == 'київ') return true;
    if (!normalized.startsWith('м.')) return false;
    return normalized.substring(2).trim() == 'київ';
  }

  /// Returns `true` for virtual/administrative buckets (`* ТГ`, `тг *`,
  /// `сільська рада`, `с/р`) or entries lacking a standard settlement prefix.
  static bool isAdministrativeOrNonStandardCity(String city) {
    return _isAdministrativeNormalized(_normalizeSearchText(city));
  }

  static bool _isAdministrativeNormalized(String normalized) {
    return _adminCityPattern.hasMatch(normalized) ||
        !_standardSettlementPrefixPattern.hasMatch(normalized);
  }

  static String _normalizeMajorCityKey(String normalized) {
    return normalized.replaceFirstMapped(
      _settlementDotSpacingPattern,
      (m) => '${m.group(1)}. ',
    );
  }

  static int? _majorCityRankForNormalized(String normalized) {
    return _majorCityRank[normalized] ??
        _majorCityRank[_normalizeMajorCityKey(normalized)];
  }

  /// Assigns a deterministic display tier for a Kyiv Oblast catalog entry:
  /// - `0`: Major city (`>= ~15k` pop), ordered by population descending.
  /// - `1`: Standard settlement with at least one real street.
  /// - `2`: Standard settlement containing only placeholder streets.
  /// - `3`: Virtual/administrative or non-standard entry with real street(s).
  /// - `4`: Virtual/administrative or non-standard entry with only placeholders.
  static int citySortTier(String city, List<String> streets) {
    final normalized = _normalizeSearchText(city);
    return _citySortTierNormalized(normalized, streets);
  }

  static int _citySortTierNormalized(String normalized, List<String> streets) {
    if (_majorCityRankForNormalized(normalized) != null) return 0;
    final isAdmin = _isAdministrativeNormalized(normalized);
    final onlyPlaceholders = hasOnlyPlaceholderStreets(streets);
    if (!isAdmin && !onlyPlaceholders) return 1;
    if (!isAdmin && onlyPlaceholders) return 2;
    if (isAdmin && !onlyPlaceholders) return 3;
    return 4;
  }

  /// Sorts Kyiv Oblast settlements by [citySortTier] (major cities first by
  /// population descending, regular settlements alphabetically, TG/admin last).
  static List<String> sortOblastCities(Map<String, List<String>> catalog) {
    // Precompute normalization, tier, and major rank once (O(N)) rather than
    // repeating RegExp normalization O(N log N) times inside the comparator.
    final keyed = catalog.entries.map((entry) {
      final normalized = _normalizeSearchText(entry.key);
      final majorRank = _majorCityRankForNormalized(normalized);
      final tier = majorRank != null
          ? 0
          : _citySortTierNormalized(normalized, entry.value);
      return (
        key: entry.key,
        normalized: normalized,
        tier: tier,
        majorRank: majorRank ?? -1,
      );
    }).toList();

    keyed.sort((a, b) {
      final tierCmp = a.tier.compareTo(b.tier);
      if (tierCmp != 0) return tierCmp;
      if (a.tier == 0) {
        final rankCmp = a.majorRank.compareTo(b.majorRank);
        if (rankCmp != 0) return rankCmp;
        return a.key.compareTo(b.key);
      }
      return _compareUkrainianNormalized(a.normalized, b.normalized, a.key, b.key);
    });
    return keyed.map((e) => e.key).toList(growable: false);
  }

  /// Stably moves placeholder streets to the end while keeping real streets first.
  static List<String> sortStreetsWithPlaceholdersLast(
    Iterable<String> streets,
  ) {
    final real = <String>[];
    final placeholders = <String>[];
    for (final street in streets) {
      if (isPlaceholderStreet(street)) {
        placeholders.add(street);
      } else {
        real.add(street);
      }
    }
    real.addAll(placeholders);
    return real;
  }

  /// Returns `true` for raw DTEK substation/feeder/object codes such as
  /// `:0082`, `:0040`, or zero-padded identifiers like `0112`, `0007`, `0414`.
  static bool isTechnicalHouseCode(String house) {
    final trimmed = house.trim();
    if (trimmed.isEmpty) return false;
    return _colonTechCodePattern.hasMatch(trimmed) ||
        _leadingZeroCodePattern.hasMatch(trimmed);
  }

  /// Formats a DTEK house or technical object key for user-facing lists.
  static String formatHouseDisplayLabel(String house) {
    final trimmed = house.trim();
    if (isPlaceholderHouseValue(trimmed)) return 'Без номера будинку';
    if (isTechnicalHouseCode(trimmed)) return trimmed;
    return 'Буд. $trimmed';
  }

  static int _compareUkrainianNormalized(
    String na,
    String nb,
    String rawA,
    String rawB,
  ) {
    final minLen = na.length < nb.length ? na.length : nb.length;
    for (var i = 0; i < minLen; i++) {
      final ca = na.codeUnitAt(i);
      final cb = nb.codeUnitAt(i);
      if (ca == cb) continue;
      final oa = _ukrainianOrder[ca];
      final ob = _ukrainianOrder[cb];
      if (oa != null && ob != null) return oa.compareTo(ob);
      if (oa != null) return 1;
      if (ob != null) return -1;
      return ca.compareTo(cb);
    }
    final lenCmp = na.length.compareTo(nb.length);
    if (lenCmp != 0) return lenCmp;
    return rawA.compareTo(rawB);
  }

  /// Extracts the `<meta name="csrf-token" content="...">` token from DTEK HTML.
  static String? extractCsrfToken(String html) {
    if (html.isEmpty) return null;
    for (final match in RegExp(r'<meta\b[^>]*>', caseSensitive: false)
        .allMatches(html)) {
      final tag = match.group(0)!;
      if (!RegExp(r'''name\s*=\s*["']csrf-token["']''', caseSensitive: false)
          .hasMatch(tag)) {
        continue;
      }
      final content = RegExp(r'''content\s*=\s*["']([^"']+)["']''',
              caseSensitive: false)
          .firstMatch(tag);
      if (content != null) {
        final token = content.group(1)!.trim();
        if (token.isNotEmpty) return token;
      }
    }
    return null;
  }

  /// Extracts `updateFact` timestamp from `<input name="updateFact">` or `DisconSchedule.fact`.
  static String? extractUpdateFact(String html) {
    if (html.isEmpty) return null;
    for (final match in RegExp(r'<input\b[^>]*>', caseSensitive: false)
        .allMatches(html)) {
      final tag = match.group(0)!;
      if (!RegExp(r'''name\s*=\s*["']updateFact["']''', caseSensitive: false)
          .hasMatch(tag)) {
        continue;
      }
      final value = RegExp(r'''value\s*=\s*["']([^"']*)["']''',
              caseSensitive: false)
          .firstMatch(tag);
      if (value != null && value.group(1)!.trim().isNotEmpty) {
        return value.group(1)!.trim();
      }
    }
    final factUpdate = RegExp(
            r'''DisconSchedule\.fact\s*=\s*\{[^;]*?"update"\s*:\s*"([^"]+)"''')
        .firstMatch(html);
    if (factUpdate != null && factUpdate.group(1)!.trim().isNotEmpty) {
      return factUpdate.group(1)!.trim();
    }
    return null;
  }

  /// Extracts `DisconSchedule.streets` from HTML.
  ///
  /// Supports both KREM's nested city map (`{ "<city>": ["<street>", ...] }`)
  /// and KEM's flat street array (`["<street>", ...]`, wrapped under
  /// [fixedCityName]).
  static Map<String, List<String>> extractStreetsCatalogFromHtml(
    String html, {
    String? fixedCityName,
  }) {
    final literal = _extractJsAssignmentLiteral(html, 'DisconSchedule.streets');
    if (literal.isEmpty) return const {};
    try {
      final decoded = jsonDecode(literal);
      return parseStreetsMap(decoded, fixedCityName: fixedCityName);
    } catch (_) {
      return const {};
    }
  }

  /// Parses `streets` from either `DisconSchedule.streets` or `/ua/ajax`
  /// `getStreets`. Supports both nested city maps and flat street arrays
  /// (wrapped under [fixedCityName], defaulting to `'м. Київ'` for arrays).
  static Map<String, List<String>> parseStreetsMap(
    Object? raw, {
    String? fixedCityName,
  }) {
    final Object? source = raw is Map && raw.containsKey('streets')
        ? raw['streets']
        : raw;
    if (source is List) {
      final city = (fixedCityName?.trim().isNotEmpty == true)
          ? fixedCityName!.trim()
          : (DtekRegionConfig.kem.fixedCityName ?? 'м. Київ');
      final streets = <String>[];
      for (final item in source) {
        if (item == null) continue;
        final text = item.toString();
        if (text.trim().isNotEmpty) {
          streets.add(text);
        }
      }
      if (streets.isEmpty) return const {};
      return {city: List.unmodifiable(streets)};
    }
    if (source is! Map) return const {};
    final catalog = <String, List<String>>{};
    for (final entry in source.entries) {
      final city = entry.key?.toString().trim() ?? '';
      if (city.isEmpty) continue;
      final value = entry.value;
      if (value is! List) continue;
      final streets = <String>[];
      for (final item in value) {
        if (item == null) continue;
        streets.add(item.toString());
      }
      catalog[city] = List.unmodifiable(streets);
    }
    return catalog;
  }

  /// Classifies a house's outage status from DTEK `type` and `sub_type` fields.
  static HouseOutageKind classifyOutage({
    required String rawType,
    required String subType,
    required String startDate,
    required String endDate,
  }) {
    final cleanSub = subType.trim();
    final cleanStart = startDate.trim();
    final cleanEnd = endDate.trim();
    final cleanType = rawType.trim();

    if (cleanSub.isEmpty &&
        cleanStart.isEmpty &&
        cleanEnd.isEmpty &&
        cleanType.isEmpty) {
      return HouseOutageKind.powerOn;
    }

    final normalized = cleanSub.toLowerCase().replaceAll('i', 'і');

    // Planned repair works: DTEK type "1" or explicit "планові" wording.
    if (cleanType == '1' || _plannedPattern.hasMatch(normalized)) {
      return HouseOutageKind.plannedRepair;
    }

    // Stabilization outage per hourly schedule (even though DTEK uses type "2").
    if (_stabilizationPattern.hasMatch(normalized) &&
        !_emergencyUnscheduledPattern.hasMatch(normalized) &&
        !_emergencyRepairPattern.hasMatch(normalized)) {
      return HouseOutageKind.stabilization;
    }

    // Emergency unscheduled outage suspending hourly schedules.
    if (_emergencyUnscheduledPattern.hasMatch(normalized)) {
      return HouseOutageKind.emergencyUnscheduled;
    }

    // Local emergency repair works (e.g. "Аварійні ремонтні роботи").
    if (_emergencyRepairPattern.hasMatch(normalized)) {
      return HouseOutageKind.emergencyRepair;
    }

    // Fallback: if DTEK still marks type == "2" with an unknown non-empty outage reason.
    if (cleanType == '2' && cleanSub.isNotEmpty) {
      return HouseOutageKind.emergencyRepair;
    }

    // If neither emergency, repair, planned, nor stabilization is indicated, treat as powerOn.
    return HouseOutageKind.powerOn;
  }

  /// Normalizes DTEK `sub_type_reason` array into valid Lumen group keys (`GPVx.y`).
  static List<String> normalizeGroups(
    Object? rawReasons, {
    DtekRegion region = DtekRegion.krem,
  }) {
    if (rawReasons is! List) return const [];
    final seen = <String>{};
    final result = <String>[];
    for (final item in rawReasons) {
      final raw = item?.toString().trim() ?? '';
      if (raw.isEmpty) continue;
      final normalized = _normalizeGroupKey(raw, region: region);
      if (normalized != null && seen.add(normalized)) {
        result.add(normalized);
      }
    }
    return List.unmodifiable(result);
  }

  static String? _normalizeGroupKey(
    String raw, {
    DtekRegion region = DtekRegion.krem,
  }) {
    final upper = raw.toUpperCase().replaceAll(' ', '');
    if (region == DtekRegion.krem) {
      if (ParserService.allGroups.contains(upper)) return upper;
      final match = RegExp(r'([1-6]\.[12])').firstMatch(upper);
      if (match != null) {
        final candidate = 'GPV${match.group(1)}';
        if (ParserService.allGroups.contains(candidate)) return candidate;
      }
      return null;
    }
    if (isValidGroupId(upper)) return upper;
    final match = RegExp(r'(?:GPV)?([1-9]\d{0,2}\.[1-9]\d?)').firstMatch(upper);
    if (match != null) {
      final candidate = 'GPV${match.group(1)}';
      if (isValidGroupId(candidate)) return candidate;
    }
    return null;
  }

  /// Reconstructs the verbatim DTEK notice message matching `discon-schedule.js` `alertMessageBlock`.
  static String buildDtekNoticeMessage({
    required HouseOutageKind kind,
    required String rawType,
    required String subType,
    required String startDate,
    required String endDate,
    required bool hasVoluntarilyNote,
    required bool hasCekNote,
    required String cekText,
    required String updateTimestamp,
  }) {
    final parts = <String>[];

    final isNoOutagePayload = subType.trim().isEmpty &&
        startDate.trim().isEmpty &&
        endDate.trim().isEmpty;

    if (isNoOutagePayload) {
      if (hasCekNote && cekText.trim().isNotEmpty) {
        parts.add(cekText.trim());
      } else {
        parts.add(_noBlackoutMessage);
        if (hasVoluntarilyNote) {
          parts.add(_voluntarilyMessage);
        }
        parts.add(_extraNoBlackoutMessage);
      }
    } else {
      final reasonText = rawType.trim() == '1'
          ? 'планові ремонтні роботи'
          : (subType.trim().isNotEmpty ? subType.trim() : 'відключення електроенергії');
      final lines = <String>[
        'За вашою адресою в даний момент відсутня електроенергія',
        'Причина: $reasonText',
      ];
      if (startDate.trim().isNotEmpty) {
        lines.add('Час початку – ${startDate.trim()}');
      }
      if (endDate.trim().isNotEmpty) {
        lines.add('Орієнтовний час відновлення електроенергії – до ${endDate.trim()}');
      }
      parts.add(lines.join('\n'));
      if (hasVoluntarilyNote) {
        parts.add(_voluntarilyMessage);
      }
    }

    if (updateTimestamp.trim().isNotEmpty) {
      parts.add('Дата оновлення інформації – ${updateTimestamp.trim()}');
    }

    if (kind == HouseOutageKind.emergencyUnscheduled) {
      parts.add(_unscheduledEmergencyWarning);
    }

    return parts.join('\n\n');
  }

  /// Parses the JSON returned by `POST /ua/ajax` (`method=getHomeNum`).
  static Map<String, HouseOutageStatus> parseGetHomeNumResponse(
    Map<String, dynamic> response, {
    required String city,
    required String street,
    DtekRegion region = DtekRegion.krem,
    String cekText = '',
    int? fetchedAt,
  }) {
    if (response['result'] != true) {
      throw const FormatException('DTEK getHomeNum returned result != true');
    }
    final data = response['data'];
    // DTEK's PHP backend encodes empty house collections as `[]`.
    if (data is List && data.isEmpty) {
      return const {};
    }
    if (data is! Map) {
      throw const FormatException('DTEK getHomeNum response missing data map');
    }
    final updateTimestamp = response['updateTimestamp']?.toString().trim() ?? '';
    final timestamp = fetchedAt ?? DateTime.now().millisecondsSinceEpoch;
    final parsed = <String, HouseOutageStatus>{};

    for (final entry in data.entries) {
      final house = entry.key?.toString().trim() ?? '';
      if (house.isEmpty) continue;
      final value = entry.value;
      if (value is! Map) continue;

      final rawType = value['type']?.toString().trim() ?? '';
      final subType = value['sub_type']?.toString().trim() ?? '';
      final startDate = value['start_date']?.toString().trim() ?? '';
      final endDate = value['end_date']?.toString().trim() ?? '';
      final groups = normalizeGroups(value['sub_type_reason'], region: region);
      final hasVoluntarily = _isTruthy(value['voluntarily']);
      final hasCek = _isTruthy(value['cek']);

      final kind = classifyOutage(
        rawType: rawType,
        subType: subType,
        startDate: startDate,
        endDate: endDate,
      );

      final message = buildDtekNoticeMessage(
        kind: kind,
        rawType: rawType,
        subType: subType,
        startDate: startDate,
        endDate: endDate,
        hasVoluntarilyNote: hasVoluntarily,
        hasCekNote: hasCek,
        cekText: cekText,
        updateTimestamp: updateTimestamp,
      );

      parsed[house] = HouseOutageStatus(
        region: region,
        city: city,
        street: street,
        house: house,
        kind: kind,
        rawType: rawType,
        subType: subType,
        startDate: startDate,
        endDate: endDate,
        groups: groups,
        hasVoluntarilyNote: hasVoluntarily,
        hasCekNote: hasCek,
        cekText: cekText,
        updateTimestamp: updateTimestamp,
        fetchedAt: timestamp,
        fullDtekMessage: message,
      );
    }

    return Map.unmodifiable(parsed);
  }

  /// Looks up a house in a parsed `getHomeNum` map with exact match first,
  /// then case- and Cyrillic/Latin-homoglyph-insensitive fallback (e.g. `10A` vs `10А`).
  static HouseOutageStatus? findHouseInStreetMap(
    Map<String, HouseOutageStatus> houses,
    String targetHouse,
  ) {
    final exact = houses[targetHouse];
    if (exact != null) return exact;
    final trimmed = targetHouse.trim();
    if (houses.containsKey(trimmed)) return houses[trimmed];
    final targetNorm = _normalizeHouseKey(trimmed);
    for (final entry in houses.entries) {
      if (_normalizeHouseKey(entry.key) == targetNorm) {
        return entry.value;
      }
    }
    if (houses.length == 1 && houses.containsKey('-')) {
      return houses['-'];
    }
    return null;
  }

  /// Normalizes a house number or search query by stripping whitespace,
  /// lowercasing, and mapping Latin homoglyphs (`A`, `B`, `C`, ...) to Cyrillic.
  static String normalizeHouseQuery(String value) => _normalizeHouseKey(value);

  static String _normalizeHouseKey(String value) {
    // Normalize Latin homoglyphs to Cyrillic so user typing "10A" finds "10А".
    const replacements = {
      'a': 'а',
      'b': 'в',
      'c': 'с',
      'e': 'е',
      'h': 'н',
      'i': 'і',
      'k': 'к',
      'm': 'м',
      'o': 'о',
      'p': 'р',
      't': 'т',
      'x': 'х',
    };
    final lower = value.trim().toLowerCase().replaceAll(_whitespacePattern, '');
    final buffer = StringBuffer();
    for (var i = 0; i < lower.length; i++) {
      final ch = lower[i];
      buffer.write(replacements[ch] ?? ch);
    }
    return buffer.toString();
  }

  /// Naturally sorts house numbers: `1, 2, 2А, 3, 10, 10А, 12`.
  static List<String> sortHouseNumbers(Iterable<String> houses) {
    final list = houses.toList();
    list.sort((a, b) {
      final aParts = _splitNatural(a);
      final bParts = _splitNatural(b);
      final minLen = aParts.length < bParts.length ? aParts.length : bParts.length;
      for (var i = 0; i < minLen; i++) {
        final ap = aParts[i];
        final bp = bParts[i];
        final an = int.tryParse(ap);
        final bn = int.tryParse(bp);
        final cmp = (an != null && bn != null)
            ? an.compareTo(bn)
            : ap.toLowerCase().compareTo(bp.toLowerCase());
        if (cmp != 0) return cmp;
      }
      return aParts.length.compareTo(bParts.length);
    });
    return list;
  }

  static List<String> _splitNatural(String value) {
    return _naturalSplitPattern
        .allMatches(value.trim())
        .map((m) => m.group(0)!)
        .toList();
  }

  /// Smart Ukrainian-normalized search for cities and streets.
  /// Prioritizes exact/prefix matches after stripping common prefixes (`м.`, `вул.`, `пров.`).
  static List<String> searchNormalized(
    Iterable<String> items,
    String query, {
    int limit = 60,
  }) {
    if (limit <= 0) return const [];
    final cleanQuery = _normalizeSearchText(query);
    if (cleanQuery.isEmpty) {
      return items.take(limit).toList();
    }
    final strippedQuery =
        cleanQuery.replaceFirst(_prefixStripPattern, '').trim();
    final effectiveQuery =
        strippedQuery.isNotEmpty ? strippedQuery : cleanQuery;

    final exactPrefix = <String>[];
    final wordBoundary = <String>[];
    final contains = <String>[];

    for (final item in items) {
      final normItem = _normalizeSearchText(item);
      final strippedItem =
          normItem.replaceFirst(_prefixStripPattern, '').trim();

      if (normItem.startsWith(cleanQuery) ||
          strippedItem.startsWith(effectiveQuery)) {
        exactPrefix.add(item);
      } else if (normItem.contains(' $effectiveQuery') ||
          normItem.contains('-$effectiveQuery')) {
        wordBoundary.add(item);
      } else if (normItem.contains(effectiveQuery) ||
          normItem.contains(cleanQuery)) {
        contains.add(item);
      }
    }

    final result = <String>[];
    for (final bucket in [exactPrefix, wordBoundary, contains]) {
      for (final item in bucket) {
        result.add(item);
        if (result.length >= limit) return result;
      }
    }
    return result;
  }

  static String _normalizeSearchText(String input) {
    return input
        .trim()
        .toLowerCase()
        .replaceAll('i', 'і')
        .replaceAll('’', "'")
        .replaceAll('`', "'")
        .replaceAll('ʼ', "'")
        .replaceAll(_whitespacePattern, ' ');
  }

  static bool _isTruthy(Object? value) {
    if (value == null) return false;
    if (value is bool) return value;
    if (value is num) return value != 0;
    if (value is String) {
      final trimmed = value.trim().toLowerCase();
      return trimmed.isNotEmpty && trimmed != 'false' && trimmed != '0';
    }
    return true;
  }

  static String _extractJsAssignmentLiteral(String html, String symbol) {
    final pattern = RegExp('${RegExp.escape(symbol)}\\s*=\\s*');
    for (final match in pattern.allMatches(html)) {
      final start = match.end;
      if (start >= html.length) continue;
      final opener = html[start];
      if (opener != '{' && opener != '[') continue;
      var depth = 0;
      var quoted = false;
      var escaped = false;
      for (var i = start; i < html.length; i++) {
        final c = html[i];
        if (quoted) {
          if (escaped) {
            escaped = false;
          } else if (c == r'\') {
            escaped = true;
          } else if (c == '"') {
            quoted = false;
          }
        } else if (c == '"') {
          quoted = true;
        } else if (c == '{' || c == '[') {
          depth++;
        } else if (c == '}' || c == ']') {
          depth--;
          if (depth == 0) {
            return html.substring(start, i + 1);
          }
        }
      }
    }
    return '';
  }
}
