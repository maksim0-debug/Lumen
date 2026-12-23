import '../models/dtek_region.dart';

/// Утилітарні функції форматування часу, тривалості, дат та тексту.
class AppFormatters {
  /// Форматування хвилин від початку дня у рядок виду "HH:mm".
  static String formatTime(int minutesFromStart) {
    int hours = minutesFromStart ~/ 60;
    int minutes = minutesFromStart % 60;
    return "${hours.toString().padLeft(2, '0')}:${minutes.toString().padLeft(2, '0')}";
  }

  /// Форматування тривалості у хвилинах у читабельний рядок виду "Xг Yхв".
  static String formatDuration(int totalMinutes) {
    int hours = totalMinutes ~/ 60;
    int minutes = totalMinutes % 60;
    if (hours > 0 && minutes > 0) return "$hoursг $minutesхв";
    if (hours > 0) return "$hoursг";
    return "$minutesхв";
  }

  /// Formats minutes as hours without a trailing zero for whole hours.
  static String formatHours(int totalMinutes) => totalMinutes % 60 == 0
      ? (totalMinutes ~/ 60).toString()
      : (totalMinutes / 60).toStringAsFixed(1);

  /// Форматування дати/часу DateTime у рядок виду "HH:mm".
  static String fmtTime(DateTime dt) {
    return "${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}";
  }

  /// Форматування годин та хвилин у рядок виду "HH:mm".
  static String fmtHM(int h, int m) {
    return "${h.toString().padLeft(2, '0')}:${m.toString().padLeft(2, '0')}";
  }

  /// Аліас для fmtHM.
  static String formatHourMinute(int h, int m) => fmtHM(h, m);

  /// Форматування дати у ключ виду "YYYY-MM-DD".
  static String formatDateKey(DateTime dt) {
    return "${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}";
  }

  /// Форматування дати у вигляд "DD.MM.YYYY".
  static String formatDate(DateTime dt) {
    return "${dt.day.toString().padLeft(2, '0')}.${dt.month.toString().padLeft(2, '0')}.${dt.year}";
  }

  /// Default maximum character length for a settlement badge in the AppBar
  /// (including the trailing ellipsis `…` when truncated).
  static const int defaultSettlementBadgeMaxLength = 16;

  /// Compact maximum character length for a settlement badge inside dense
  /// single-line metadata rows such as the house status card.
  static const int compactSettlementBadgeMaxLength = 14;

  static final RegExp _settlementWhitespacePattern = RegExp(r'\s+');
  static final RegExp _settlementTrailingParenPattern =
      RegExp(r'\s*\([^)]*\)\s*$');
  static final RegExp _settlementPrefixPattern = RegExp(
    r'^(?:(?:с-ще|смт)(?:\.\s*|\s+|$)|(?:м|с|сел|хут|х|ст)\.\s*)',
    caseSensitive: false,
  );
  static final RegExp _trailingEllipsisTrimPattern =
      RegExp(r'''[\s,.;:\-–—'"’ʼ`]+$''');

  /// Extracts a clean, user-friendly settlement name from a DTEK city string
  /// (e.g. `"м. Біла Церква"` -> `"Біла Церква"`,
  /// `"с. Калинівка (Броварський р-н)"` -> `"Калинівка"`).
  ///
  /// When [maxLength] is provided and the cleaned name exceeds it, truncates
  /// cleanly to at most [maxLength] runes including a trailing ellipsis (`…`),
  /// trimming stray trailing spaces or punctuation before the ellipsis.
  static String formatSettlementName(
    String? rawCity, {
    int? maxLength = defaultSettlementBadgeMaxLength,
  }) {
    if (rawCity == null) return '';
    var cleaned = rawCity.trim().replaceAll(_settlementWhitespacePattern, ' ');
    if (cleaned.isEmpty) return '';

    final withoutParen =
        cleaned.replaceFirst(_settlementTrailingParenPattern, '').trim();
    if (withoutParen.isNotEmpty) {
      cleaned = withoutParen;
    }

    cleaned = cleaned.replaceFirst(_settlementPrefixPattern, '').trim();
    if (cleaned.isEmpty) return '';

    if (maxLength == null) return cleaned;
    if (maxLength <= 0) return '';
    final runes = cleaned.runes.toList(growable: false);
    if (runes.length <= maxLength) return cleaned;
    if (maxLength == 1) return '…';

    var prefix = String.fromCharCodes(runes.take(maxLength - 1));
    prefix = prefix.replaceFirst(_trailingEllipsisTrimPattern, '');
    if (prefix.isEmpty) {
      prefix = String.fromCharCodes(runes.take(maxLength - 1)).trimRight();
    }
    return '$prefix…';
  }

  /// Formats a concise location badge for a saved address or region.
  ///
  /// - For [DtekRegion.kem], always returns `'Київ'`.
  /// - For [DtekRegion.krem], returns the cleaned and truncated settlement name
  ///   from [city] (e.g. `'Біла Церква'`), falling back to `'Обл.'` when [city]
  ///   is blank or indistinguishable from `'Київ'`.
  static String formatLocationBadge({
    required DtekRegion region,
    String? city,
    int maxLength = defaultSettlementBadgeMaxLength,
  }) {
    final fallback = DtekRegionConfig.forRegion(region).shortBadge;
    if (region == DtekRegion.kem) return fallback;
    final fullSettlement = formatSettlementName(city, maxLength: null);
    if (fullSettlement.isEmpty || fullSettlement.toLowerCase() == 'київ') {
      return fallback;
    }
    return formatSettlementName(fullSettlement, maxLength: maxLength);
  }

  /// Formats a bare or qualified group identifier into its concise numeric form
  /// (e.g. `"GPV2.1"` -> `"2.1"`, `"kem:GPV18.1"` -> `"18.1"`).
  static String formatGroupNumber(String groupKey) {
    final trimmed = groupKey.trim();
    if (trimmed.isEmpty) return '';
    final bare = parseQualifiedGroup(trimmed).group;
    final clean = bare.replaceFirst('GPV', '').trim();
    return clean.isNotEmpty ? clean : bare;
  }

  /// Форматування коду черги/групи у читабельний рядок (наприклад, "GPV2.1" -> "Група 2.1").
  static String formatGroupName(String groupKey) {
    final trimmed = groupKey.trim();
    if (trimmed.isEmpty) return "";
    if (trimmed.startsWith("Група")) return trimmed;
    final clean = formatGroupNumber(trimmed);
    return clean.isNotEmpty ? "Група $clean" : trimmed;
  }

  /// Formats a group identifier with its concise region or settlement badge
  /// (e.g. "Київ · 18.1", "Біла Церква · 2.1", or "Обл. · Група 2.1").
  static String formatGroupBadge(
    String groupKey, {
    DtekRegion? region,
    String? locationLabel,
    bool short = false,
  }) {
    final trimmed = groupKey.trim();
    if (trimmed.isEmpty) return '';
    final parsed = parseQualifiedGroup(trimmed);
    final effectiveRegion = region ?? parsed.region;
    final customBadge = locationLabel?.trim() ?? '';
    final badge = customBadge.isNotEmpty
        ? customBadge
        : DtekRegionConfig.forRegion(effectiveRegion).shortBadge;
    final label = short
        ? formatGroupNumber(parsed.group)
        : formatGroupName(parsed.group);
    return '$badge · $label';
  }

  /// Грамотне відмінювання українською: 1 версія, 2 версії, 5 версій.
  static String pluralVersions(int count) {
    final mod10 = count % 10;
    final mod100 = count % 100;
    if (mod100 >= 11 && mod100 <= 14) return "версій";
    if (mod10 == 1) return "версія";
    if (mod10 >= 2 && mod10 <= 4) return "версії";
    return "версій";
  }

  /// Форматування тексту сповіщення про зміну графіку на основі різниці у хвилинах відключень.
  static String formatScheduleChangeMessage({
    required int oldMinutes,
    required int newMinutes,
  }) {
    final diff = newMinutes - oldMinutes;
    if (diff != 0) {
      final diffStr = formatHours(diff.abs());
      return diff > 0
          ? "Світла стало МЕНШЕ на $diffStr год. 😔"
          : "Світла стало БІЛЬШЕ на $diffStr год. 🎉";
    } else {
      return "Змінився час відключень на сьогодні ⚡";
    }
  }
}

// Top-level aliases for direct functional usage
String formatTime(int minutesFromStart) =>
    AppFormatters.formatTime(minutesFromStart);
String formatDuration(int totalMinutes) =>
    AppFormatters.formatDuration(totalMinutes);
String fmtTime(DateTime dt) => AppFormatters.fmtTime(dt);
String fmtHM(int h, int m) => AppFormatters.fmtHM(h, m);
String formatHourMinute(int h, int m) => AppFormatters.formatHourMinute(h, m);
String formatDateKey(DateTime dt) => AppFormatters.formatDateKey(dt);
String formatDate(DateTime dt) => AppFormatters.formatDate(dt);
String formatGroupName(String groupKey) =>
    AppFormatters.formatGroupName(groupKey);
String pluralVersions(int count) => AppFormatters.pluralVersions(count);
String formatScheduleChangeMessage({
  required int oldMinutes,
  required int newMinutes,
}) =>
    AppFormatters.formatScheduleChangeMessage(
      oldMinutes: oldMinutes,
      newMinutes: newMinutes,
    );
