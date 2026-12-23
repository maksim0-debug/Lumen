import '../data/kyiv_oblast_raions_data.dart';
import '../models/address_models.dart';
import '../models/dtek_region.dart';
import '../models/kyiv_oblast_raion.dart';

enum _SettlementKind { city, town, village }

/// Pure, synchronous offline directory mapping official Kyiv Oblast settlements,
/// territorial communities (hromadas), and legacy pre-2020 raions to the 7
/// official post-2020 raions (`UA32`, KATOTTG).
class KyivOblastRaionDirectory {
  KyivOblastRaionDirectory._();

  static final RegExp _apostrophePattern = RegExp(r"[’ʼ`ʹ′]");
  static final RegExp _whitespacePattern = RegExp(r'\s+');
  static final RegExp _cityPrefixPattern = RegExp(r'^м\.\s*');
  static final RegExp _townPrefixPattern = RegExp(r'^(?:с-ще|смт\.?)\s+');
  static final RegExp _villagePrefixPattern =
      RegExp(r'^(?:сел|хут|с|х|ст)\.\s*');
  static final RegExp _trailingParenPattern = RegExp(r'\s*\(([^)]*)\)\s*$');

  // Official post-2020 raion stems (matches all Ukrainian grammatical cases).
  static final List<(RegExp, Set<KyivOblastRaion>)> _noticeRaionPatterns = [
    (
      RegExp(r'(?<![а-яіїєґ])білоцерківськ[а-яіїєґ]*'),
      const {KyivOblastRaion.bilaTserkva},
    ),
    (
      RegExp(r'(?<![а-яіїєґ])бориспільськ[а-яіїєґ]*'),
      const {KyivOblastRaion.boryspil},
    ),
    (
      RegExp(r'(?<![а-яіїєґ])броварськ[а-яіїєґ]*'),
      const {KyivOblastRaion.brovary},
    ),
    (
      RegExp(r'(?<![а-яіїєґ])бучанськ[а-яіїєґ]*'),
      const {KyivOblastRaion.bucha},
    ),
    (
      RegExp(r'(?<![а-яіїєґ])вишгородськ[а-яіїєґ]*'),
      const {KyivOblastRaion.vyshhorod},
    ),
    (
      RegExp(r'(?<![а-яіїєґ])обухівськ[а-яіїєґ]*'),
      const {KyivOblastRaion.obukhiv},
    ),
    (
      RegExp(r'(?<![а-яіїєґ])фастівськ[а-яіїєґ]*'),
      const {KyivOblastRaion.fastiv},
    ),
  ];

  // Legacy pre-2020 raions and major hromada adjectives that DTEK dispatchers
  // occasionally still use in operational notices. Split legacy raions map to
  // ALL successor raions (fail-open safety).
  static final List<(RegExp, Set<KyivOblastRaion>)> _noticeLegacyAndHromadaPatterns = [
    // Bila Tserkva Raion successors
    (
      RegExp(r'(?<![а-яіїєґ])(?:володарськ|рокитнянськ|сквирськ|ставищенськ|таращанськ|тетіївськ|узинськ|гребінківськ)[а-яіїєґ]*'),
      const {KyivOblastRaion.bilaTserkva},
    ),
    // Boryspil Raion successors
    (
      RegExp(r'(?<![а-яіїєґ])(?:переяслав(?:-хмельницьк|ськ)|яготинськ|вороньківськ|золочівськ|пристоличн)[а-яіїєґ]*'),
      const {KyivOblastRaion.boryspil},
    ),
    // Brovary Raion successors
    (
      RegExp(r'(?<![а-яіїєґ])(?:баришівськ|згурівськ|березанськ|великодимерськ|калитянськ|зазимськ)[а-яіїєґ]*'),
      const {KyivOblastRaion.brovary},
    ),
    // Bucha Raion successors
    (
      RegExp(r'(?<![а-яіїєґ])(?:бородянськ|макарівськ|ірпінськ|гостомельськ|вишневськ|білогородськ|борщагівськ|дмитрівськ|коцюбинськ|немішаївськ|пісківськ)[а-яіїєґ]*'),
      const {KyivOblastRaion.bucha},
    ),
    // Vyshhorod Raion successors
    (
      RegExp(r'(?<![а-яіїєґ])(?:іванківськ|поліськ|димерськ|славутицьк|пірнівськ|петрівськ)[а-яіїєґ]*'),
      const {KyivOblastRaion.vyshhorod},
    ),
    // Obukhiv Raion successors
    (
      RegExp(r'(?<![а-яіїєґ])(?:богуславськ|кагарлицьк|миронівськ|ржищівськ|козинськ|феодосіївськ)[а-яіїєґ]*'),
      const {KyivOblastRaion.obukhiv},
    ),
    // Fastiv Raion successors
    (
      RegExp(r'(?<![а-яіїєґ])(?:боярськ|глевахівськ|гатненськ|чабанівськ|бишівськ|кожанськ|калинівськ)[а-яіїєґ]*'),
      const {KyivOblastRaion.fastiv},
    ),
    // Vasylkiv: hromada is Obukhiv, former raion was split across Obukhiv/Fastiv/Bila Tserkva
    (
      RegExp(r'(?<![а-яіїєґ])васильківськ[а-яіїєґ]*\s+(?:міськ[а-яіїєґ]*\s+)?громад'),
      const {KyivOblastRaion.obukhiv},
    ),
    (
      RegExp(r'(?<![а-яіїєґ])васильківськ[а-яіїєґ]*'),
      const {
        KyivOblastRaion.obukhiv,
        KyivOblastRaion.fastiv,
        KyivOblastRaion.bilaTserkva,
      },
    ),
    // Former Kyiv-Sviatoshyn Raion was split across Bucha, Fastiv, Obukhiv
    (
      RegExp(r'(?<![а-яіїєґ])києво-св(?:ятошинськ)?[а-яіїєґ]*\.?'),
      const {
        KyivOblastRaion.bucha,
        KyivOblastRaion.fastiv,
        KyivOblastRaion.obukhiv,
      },
    ),
  ];

  // All 24 official cities + major towns of Kyiv Oblast in Ukrainian cases.
  static final List<(RegExp, Set<KyivOblastRaion>)> _noticeCityPatterns = [
    // Bila Tserkva Raion
    (
      RegExp(r'(?<![а-яіїєґ])біл[аіїуо][а-яіїєґ]*\s+церкв[аиіуою](?![а-яіїєґ])'),
      const {KyivOblastRaion.bilaTserkva},
    ),
    (
      RegExp(r'(?<![а-яіїєґ])(?:сквир[аиіу]|таращ[аіу]|теті[їє]в[аіу]?|узин[аіу]?|володар(?:к[аиу]|ц[і])|рокитн[ео][а-яіїєґ]*|ставищ[еаі]|гребінк[аиіу]|фурс[иах]?)(?![а-яіїєґ])'),
      const {KyivOblastRaion.bilaTserkva},
    ),
    // Boryspil Raion
    (
      RegExp(r'(?<![а-яіїєґ])(?:борисп[оі]л[ьяюі]|переяслав[аіу]?(?:-хмельницьк[а-яіїєґ]*)?|яготин[аіу]?)(?![а-яіїєґ])'),
      const {KyivOblastRaion.boryspil},
    ),
    // Brovary Raion
    (
      RegExp(r'(?<![а-яіїєґ])(?:бровар[иіа][а-яіїєґ]*|березан[ьіію]|баришів(?:к[аиу]|ц[і])|згурів(?:к[аиу]|ц[і])|велик[аіїуо][а-яіїєґ]*\s+димер(?:к[аиу]|ц[і]))(?![а-яіїєґ])'),
      const {KyivOblastRaion.brovary},
    ),
    // Bucha Raion
    (
      RegExp(r'(?<![а-яіїєґ])(?:буч[аіу](?![а-яіїєґ])|ірп[еі]н[ьяію]|вишнев[ео][а-яіїєґ]*|гостомел[ьяію]|ворзел[ьяію]|коцюбинськ[ео][а-яіїєґ]*|бородян(?:к[аиу]|ц[і])|макар[оі]в[аіу]?|немішаєв[еаіо]?|пісків(?:к[аиу]|ц[і])|борщагів(?:к[аиу]|ц[і]))(?![а-яіїєґ])'),
      const {KyivOblastRaion.bucha},
    ),
    // Vyshhorod Raion
    (
      RegExp(r'(?<![а-яіїєґ])(?:вишгород[аіу]?|славутич[аіу]?|димер[аіу]?|іванк[оі]в[аіу]?|красятич[аіу]?)(?![а-яіїєґ])'),
      const {KyivOblastRaion.vyshhorod},
    ),
    // Obukhiv Raion
    (
      RegExp(r'(?<![а-яіїєґ])(?:обух[оі]в[аіу]?|васильк[оі]в[аіу]?|богуслав[аіу]?|кагарлик[аіу]?|миронів(?:к[аиу]|ц[і])|ржищ[еі]в[аіу]?|україн(?:к[аиу]|ц[і])|козин[аіу]?)(?![а-яіїєґ])'),
      const {KyivOblastRaion.obukhiv},
    ),
    // Fastiv Raion
    (
      RegExp(r'(?<![а-яіїєґ])(?:фаст[оі]в[аіу]?|бояр(?:к[аиу]|ц[і])|глевах[аиу]|глевас[і]|чабан[иіа][а-яіїєґ]*|гатенськ[а-яіїєґ]*|гатн[ео][а-яіїєґ]*|крюківщин[аиіу]|кожан(?:к[аиу]|ц[і]))(?![а-яіїєґ])'),
      const {KyivOblastRaion.fastiv},
    ),
  ];

  // Lazy O(1) reverse lookup indexes built once from official KATOTTG seeds.
  static final _DirectoryIndex _index = _DirectoryIndex.build();

  /// Normalizes Ukrainian text: lowercase, Latin `i` -> Cyrillic `і`,
  /// unified apostrophe `'`, collapsed whitespace.
  static String normalize(String raw) => raw
      .trim()
      .toLowerCase()
      .replaceAll('i', 'і')
      .replaceAll(_apostrophePattern, "'")
      .replaceAll(_whitespacePattern, ' ');

  static String _stripApostrophes(String normalized) =>
      normalized.replaceAll("'", '');

  /// Resolves a Kyiv Oblast DTEK city/settlement label to its official raion(s).
  ///
  /// Returns:
  /// - Single-element set for unambiguous settlements (cities, towns, unique villages).
  /// - Multi-element set for homonymous villages that exist in 2+ raions.
  /// - Empty set for Kyiv city (`м. Київ`), blank strings, or unmapped/unknown entries.
  static Set<KyivOblastRaion> resolveRaionsForCity(String? rawCity) {
    if (rawCity == null) return const <KyivOblastRaion>{};
    final normalized = normalize(rawCity);
    if (normalized.isEmpty) return const <KyivOblastRaion>{};
    if (normalized == 'київ' || normalized == 'м. київ' || normalized == 'м.київ') {
      return const <KyivOblastRaion>{};
    }

    _SettlementKind? kind;
    var rest = normalized;
    if (_cityPrefixPattern.hasMatch(rest)) {
      kind = _SettlementKind.city;
      rest = rest.replaceFirst(_cityPrefixPattern, '');
    } else if (_townPrefixPattern.hasMatch(rest)) {
      kind = _SettlementKind.town;
      rest = rest.replaceFirst(_townPrefixPattern, '');
    } else if (_villagePrefixPattern.hasMatch(rest)) {
      kind = _SettlementKind.village;
      rest = rest.replaceFirst(_villagePrefixPattern, '');
    }

    String? parenHint;
    final parenMatch = _trailingParenPattern.firstMatch(rest);
    if (parenMatch != null) {
      parenHint = parenMatch.group(1)?.trim();
      rest = rest.substring(0, parenMatch.start).trim();
    } else {
      rest = rest.trim();
    }

    Set<KyivOblastRaion> candidates = const <KyivOblastRaion>{};

    // 1. Exact (settlementKind, name) lookup narrows homonyms like `с-ще Калинівка`
    // vs `с. Калинівка` or `м. Вишневе`.
    if (kind != null && rest.isNotEmpty) {
      candidates = _index.byKindAndName[(kind, rest)] ??
          _index.byKindAndNameNoApos[(kind, _stripApostrophes(rest))] ??
          const <KyivOblastRaion>{};
    }

    // 2. General name lookup across all official settlements and aliases.
    if (candidates.isEmpty && rest.isNotEmpty) {
      candidates = _index.byName[rest] ??
          _index.byNameNoApos[_stripApostrophes(rest)] ??
          const <KyivOblastRaion>{};
    }

    // 3. Multi-word alias substring match (e.g. `Сеньківська с/р, СМ Європейський Маєток`).
    if (candidates.isEmpty) {
      for (final entry in _index.multiWordAliases) {
        if (normalized.contains(entry.$1)) {
          candidates = entry.$2;
          break;
        }
      }
    }

    // 4. Hromada / TG token match (e.g. `Обухівська ТГ`, `Бориспільська ТГ`).
    if (candidates.isEmpty) {
      final matched = <KyivOblastRaion>{};
      for (final entry in _index.byHromada.entries) {
        final pattern = RegExp(
          '(?:^|[\\s,])${RegExp.escape(entry.key)}(?:\$|[\\s,])',
        );
        if (pattern.hasMatch(normalized)) {
          matched.addAll(entry.value);
        }
      }
      if (matched.isNotEmpty) {
        candidates = _orderedSet(matched);
      }
    }

    // 5. Optional parenthetical hint narrowing (e.g. `с. Буча (Києво-Св.)`).
    if (candidates.length > 1 && parenHint != null && parenHint.isNotEmpty) {
      final hintRaions = extractMentionedRaions(parenHint);
      if (hintRaions.isNotEmpty) {
        final narrowed = candidates.intersection(hintRaions);
        if (narrowed.isNotEmpty) {
          return _orderedSet(narrowed);
        }
      }
    }

    return candidates;
  }

  /// Resolves the official Kyiv Oblast raion(s) for a [SavedAddress].
  ///
  /// Respects [SavedAddress.raionOverride] when the user explicitly
  /// disambiguated a homonymous or unmapped settlement.
  static Set<KyivOblastRaion> resolveRaionsForAddress(SavedAddress? address) {
    if (address == null || address.region != DtekRegion.krem) {
      return const <KyivOblastRaion>{};
    }
    if (address.raionOverride != null) {
      return Set<KyivOblastRaion>.unmodifiable([address.raionOverride!]);
    }
    return resolveRaionsForCity(address.city);
  }

  /// Returns `true` when [rawCity] matches settlements in 2+ different raions.
  static bool isAmbiguousCity(String? rawCity) =>
      resolveRaionsForCity(rawCity).length > 1;

  /// Extracts all Kyiv Oblast raions explicitly referenced in a normalized
  /// Ukrainian notice sentence (via modern raion names, legacy pre-2020 raions,
  /// hromadas, or major cities/towns).
  static Set<KyivOblastRaion> extractMentionedRaions(String text) {
    final normalized = normalize(text);
    if (normalized.isEmpty) return const <KyivOblastRaion>{};
    final found = <KyivOblastRaion>{};

    for (final (pattern, raions) in _noticeRaionPatterns) {
      if (pattern.hasMatch(normalized)) {
        found.addAll(raions);
      }
    }

    // Check Vasylkiv hromada specifically before broad Vasylkiv legacy match.
    var textForLegacy = normalized;
    final vasylkivHromada = _noticeLegacyAndHromadaPatterns
        .firstWhere((e) => e.$1.pattern.contains('васильківськ') && e.$1.pattern.contains('громад'));
    if (vasylkivHromada.$1.hasMatch(textForLegacy)) {
      found.addAll(vasylkivHromada.$2);
      textForLegacy = textForLegacy.replaceAll(vasylkivHromada.$1, ' ');
    }

    for (final (pattern, raions) in _noticeLegacyAndHromadaPatterns) {
      if (identical(pattern, vasylkivHromada.$1)) continue;
      if (pattern.hasMatch(textForLegacy)) {
        found.addAll(raions);
      }
    }

    for (final (pattern, raions) in _noticeCityPatterns) {
      if (pattern.hasMatch(normalized)) {
        found.addAll(raions);
      }
    }

    if (found.isEmpty) return const <KyivOblastRaion>{};
    return _orderedSet(found);
  }

  static Set<KyivOblastRaion> _orderedSet(Iterable<KyivOblastRaion> items) {
    final set = items.toSet();
    return Set<KyivOblastRaion>.unmodifiable(
      KyivOblastRaion.values.where(set.contains),
    );
  }
}

class _DirectoryIndex {
  final Map<(_SettlementKind, String), Set<KyivOblastRaion>> byKindAndName;
  final Map<(_SettlementKind, String), Set<KyivOblastRaion>>
      byKindAndNameNoApos;
  final Map<String, Set<KyivOblastRaion>> byName;
  final Map<String, Set<KyivOblastRaion>> byNameNoApos;
  final Map<String, Set<KyivOblastRaion>> byHromada;
  final List<(String, Set<KyivOblastRaion>)> multiWordAliases;

  const _DirectoryIndex({
    required this.byKindAndName,
    required this.byKindAndNameNoApos,
    required this.byName,
    required this.byNameNoApos,
    required this.byHromada,
    required this.multiWordAliases,
  });

  static _DirectoryIndex build() {
    final kindMutable = <(_SettlementKind, String), Set<KyivOblastRaion>>{};
    final kindNoAposMutable =
        <(_SettlementKind, String), Set<KyivOblastRaion>>{};
    final nameMutable = <String, Set<KyivOblastRaion>>{};
    final nameNoAposMutable = <String, Set<KyivOblastRaion>>{};
    final hromadaMutable = <String, Set<KyivOblastRaion>>{};
    final aliasMutable = <String, Set<KyivOblastRaion>>{};

    void addKind(_SettlementKind kind, String raw, KyivOblastRaion raion) {
      final n = KyivOblastRaionDirectory.normalize(raw);
      final na = n.replaceAll("'", '');
      (kindMutable[(kind, n)] ??= <KyivOblastRaion>{}).add(raion);
      (kindNoAposMutable[(kind, na)] ??= <KyivOblastRaion>{}).add(raion);
      (nameMutable[n] ??= <KyivOblastRaion>{}).add(raion);
      (nameNoAposMutable[na] ??= <KyivOblastRaion>{}).add(raion);
    }

    for (final entry in kyivOblastRaionSeeds.entries) {
      final raion = entry.key;
      final seed = entry.value;
      for (final c in seed.cities) {
        addKind(_SettlementKind.city, c, raion);
      }
      for (final t in seed.towns) {
        addKind(_SettlementKind.town, t, raion);
      }
      for (final v in seed.villages) {
        addKind(_SettlementKind.village, v, raion);
      }
      for (final a in seed.aliases) {
        final n = KyivOblastRaionDirectory.normalize(a);
        final na = n.replaceAll("'", '');
        (nameMutable[n] ??= <KyivOblastRaion>{}).add(raion);
        (nameNoAposMutable[na] ??= <KyivOblastRaion>{}).add(raion);
        if (n.contains(' ')) {
          (aliasMutable[n] ??= <KyivOblastRaion>{}).add(raion);
        }
      }
      for (final h in seed.hromadas) {
        final n = KyivOblastRaionDirectory.normalize(h);
        (hromadaMutable[n] ??= <KyivOblastRaion>{}).add(raion);
      }
    }

    Set<KyivOblastRaion> freeze(Set<KyivOblastRaion> s) =>
        Set<KyivOblastRaion>.unmodifiable(
          KyivOblastRaion.values.where(s.contains),
        );

    return _DirectoryIndex(
      byKindAndName: {
        for (final e in kindMutable.entries) e.key: freeze(e.value),
      },
      byKindAndNameNoApos: {
        for (final e in kindNoAposMutable.entries) e.key: freeze(e.value),
      },
      byName: {
        for (final e in nameMutable.entries) e.key: freeze(e.value),
      },
      byNameNoApos: {
        for (final e in nameNoAposMutable.entries) e.key: freeze(e.value),
      },
      byHromada: {
        for (final e in hromadaMutable.entries) e.key: freeze(e.value),
      },
      multiWordAliases: [
        for (final e in aliasMutable.entries) (e.key, freeze(e.value)),
      ]..sort((a, b) => b.$1.length.compareTo(a.$1.length)),
    );
  }
}
