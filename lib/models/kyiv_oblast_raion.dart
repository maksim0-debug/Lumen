/// Official administrative districts (raions) of Kyiv Oblast
/// per Verkhovna Rada of Ukraine Resolution No. 807-IX (17.07.2020)
/// and official KATOTTG registry (`UA32`).
enum KyivOblastRaion {
  bilaTserkva(
    id: 'bila_tserkva',
    katottgPrefix: 'UA3202',
    fullName: 'Білоцерківський район',
    shortName: 'Білоцерківський р-н',
    locativeShortName: 'Білоцерківському р-ні',
  ),
  boryspil(
    id: 'boryspil',
    katottgPrefix: 'UA3204',
    fullName: 'Бориспільський район',
    shortName: 'Бориспільський р-н',
    locativeShortName: 'Бориспільському р-ні',
  ),
  brovary(
    id: 'brovary',
    katottgPrefix: 'UA3206',
    fullName: 'Броварський район',
    shortName: 'Броварський р-н',
    locativeShortName: 'Броварському р-ні',
  ),
  bucha(
    id: 'bucha',
    katottgPrefix: 'UA3208',
    fullName: 'Бучанський район',
    shortName: 'Бучанський р-н',
    locativeShortName: 'Бучанському р-ні',
  ),
  vyshhorod(
    id: 'vyshhorod',
    katottgPrefix: 'UA3210',
    fullName: 'Вишгородський район',
    shortName: 'Вишгородський р-н',
    locativeShortName: 'Вишгородському р-ні',
  ),
  obukhiv(
    id: 'obukhiv',
    katottgPrefix: 'UA3212',
    fullName: 'Обухівський район',
    shortName: 'Обухівський р-н',
    locativeShortName: 'Обухівському р-ні',
  ),
  fastiv(
    id: 'fastiv',
    katottgPrefix: 'UA3214',
    fullName: 'Фастівський район',
    shortName: 'Фастівський р-н',
    locativeShortName: 'Фастівському р-ні',
  );

  final String id;
  final String katottgPrefix;
  final String fullName;
  final String shortName;
  final String locativeShortName;

  const KyivOblastRaion({
    required this.id,
    required this.katottgPrefix,
    required this.fullName,
    required this.shortName,
    required this.locativeShortName,
  });

  static final Map<String, KyivOblastRaion> _byId = {
    for (final raion in values) raion.id: raion,
  };

  /// Strictly parses a canonical raion identifier, returning `null` if unknown.
  static KyivOblastRaion? tryParse(String? raw) {
    if (raw == null) return null;
    return _byId[raw.trim().toLowerCase()];
  }

  /// Parses an iterable or comma-separated list of canonical raion IDs into
  /// a deterministically ordered immutable set (in enum order).
  static Set<KyivOblastRaion> parseSet(Object? raw) {
    final parsed = <KyivOblastRaion>{};
    if (raw is String) {
      for (final token in raw.split(',')) {
        final raion = tryParse(token);
        if (raion != null) parsed.add(raion);
      }
    } else if (raw is Iterable) {
      for (final item in raw) {
        if (item is KyivOblastRaion) {
          parsed.add(item);
        } else if (item is String) {
          final raion = tryParse(item);
          if (raion != null) parsed.add(raion);
        }
      }
    }
    if (parsed.isEmpty) return const <KyivOblastRaion>{};
    return Set<KyivOblastRaion>.unmodifiable(
      values.where(parsed.contains),
    );
  }

  /// Formats a list of raions in enum order for compact UI labels.
  static String formatShortList(Iterable<KyivOblastRaion> raions) {
    final ordered = values.where(raions.contains).toList(growable: false);
    if (ordered.isEmpty) return '';
    if (ordered.length == 1) return ordered.first.shortName;
    if (ordered.length == 2) {
      final a = ordered[0].fullName.replaceFirst(' район', '');
      final b = ordered[1].fullName.replaceFirst(' район', '');
      return '$a та $b р-ни';
    }
    if (ordered.length == 3) {
      final a = ordered[0].fullName.replaceFirst(' район', '');
      final b = ordered[1].fullName.replaceFirst(' район', '');
      final c = ordered[2].fullName.replaceFirst(' район', '');
      return '$a, $b та $c р-ни';
    }
    return '${ordered.length} райони області';
  }
}

/// Geographic scope of an active DTEK emergency/accident notice.
enum EmergencyScope {
  /// Confirmed emergency affecting the entire operator region (oblast or Kyiv).
  global('global'),

  /// Scoped strictly to one or more recognized raions; unaffected raions can
  /// safely hide the banner and suppress irrelevant notifications.
  raions('raions'),

  /// Partial/local/uncertain outage where specific affected raions could not
  /// be exhaustively determined (fail-open fallback).
  oblastPartial('oblast_partial');

  final String id;
  const EmergencyScope(this.id);

  static EmergencyScope? tryParse(String? raw) {
    final normalized = raw?.trim().toLowerCase();
    return switch (normalized) {
      'global' => EmergencyScope.global,
      'raions' => EmergencyScope.raions,
      'oblast_partial' => EmergencyScope.oblastPartial,
      _ => null,
    };
  }
}
