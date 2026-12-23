import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:timezone/timezone.dart' as tz;

import '../services/schedule_clock.dart';
import '../utils/app_formatters.dart';
import 'dtek_region.dart';
import 'kyiv_oblast_raion.dart';

final RegExp _whitespaceCollapsePattern = RegExp(r'\s+');
final RegExp _placeholderHouseDashPattern = RegExp(r'^[\-—–]+$');

final RegExp _placeholderStreetPattern = RegExp(
  r'^(?:[.\-—–_?]*|(?:(?:вул\.\s*|(?:вул|вулиця)\s+))?(?:без\s+вулиці|без\s+назви|невизначена|вулиця\s+невизначена|безіменна|відсутня|б/н|б/в|не\s+вказано|не\s+вказана))$',
  caseSensitive: false,
);

/// Returns `true` for synthetic DTEK street placeholders such as `""`, `"."`,
/// `"Без вулиці"`, `"вул. Без назви"`, `"вул. Невизначена"`, or `"вул. Безіменна"`.
bool isPlaceholderStreetName(String street) {
  final normalized = street
      .trim()
      .toLowerCase()
      .replaceAll('i', 'і')
      .replaceAll(_whitespaceCollapsePattern, ' ');
  return _placeholderStreetPattern.hasMatch(normalized);
}

/// Returns `true` when [house] is empty or a dash placeholder (`"-"`, `"—"`, `"–"`).
bool isPlaceholderHouseValue(String house) {
  final trimmed = house.trim();
  return trimmed.isEmpty || _placeholderHouseDashPattern.hasMatch(trimmed);
}

/// Classification of the live house-level outage status reported by DTEK.
enum HouseOutageKind {
  /// DTEK reports no active outage for this house (power expected ON).
  powerOn,

  /// Scheduled stabilization outage according to hourly GPV graph.
  stabilization,

  /// Planned maintenance / repair works (`type == "1"` or planned wording).
  plannedRepair,

  /// Local emergency repair works (`Аварійні ремонтні роботи`, etc.).
  emergencyRepair,

  /// Emergency unscheduled outage suspending hourly schedules (`Екстренні відключення`).
  emergencyUnscheduled,

  /// House status has not been loaded or could not be determined.
  unknown;

  bool get isOutageActive =>
      this != HouseOutageKind.powerOn && this != HouseOutageKind.unknown;

  bool get isEmergency =>
      this == HouseOutageKind.emergencyRepair ||
      this == HouseOutageKind.emergencyUnscheduled;

  /// Outages that deviate from routine stabilization schedules and warrant alerts.
  bool get isAlertWorthy =>
      this == HouseOutageKind.emergencyRepair ||
      this == HouseOutageKind.emergencyUnscheduled ||
      this == HouseOutageKind.plannedRepair;

  bool get suspendsSchedule => this == HouseOutageKind.emergencyUnscheduled;

  static HouseOutageKind fromName(String? name) {
    for (final value in HouseOutageKind.values) {
      if (value.name == name) return value;
    }
    return HouseOutageKind.unknown;
  }
}

/// A user-saved concrete address (city, street, house) with its DTEK queue(s).
@immutable
class SavedAddress {
  final String id;
  final DtekRegion region;
  final String city;
  final String street;
  final String house;
  final String label;
  final List<String> groups;
  final String preferredGroup;
  final bool isFavorite;
  final bool notifyOutages;
  final int sortOrder;
  final int createdAt;

  /// Optional explicit Kyiv Oblast raion chosen by the user to disambiguate
  /// homonymous villages (e.g., `с. Калинівка`) or unmapped settlements.
  final KyivOblastRaion? raionOverride;

  const SavedAddress({
    required this.id,
    this.region = DtekRegion.krem,
    required this.city,
    required this.street,
    required this.house,
    this.label = '',
    required this.groups,
    required this.preferredGroup,
    this.isFavorite = false,
    this.notifyOutages = true,
    this.sortOrder = 0,
    this.createdAt = 0,
    this.raionOverride,
  });

  /// Stable logical key identifying the physical address independent of label.
  ///
  /// Legacy KREM keeps the original `city|street|house` format for full
  /// backward compatibility; KEM prefixes with `kem|`.
  String get addressKey {
    final base =
        '${city.trim().toLowerCase()}|${street.trim().toLowerCase()}|${house.trim().toLowerCase()}';
    return region == DtekRegion.krem ? base : '${region.id}|$base';
  }

  bool get hasStreet => !isPlaceholderStreetName(street);
  bool get hasHouse => !isPlaceholderHouseValue(house);

  String get shortAddress {
    final parts = <String>[];
    if (hasStreet) {
      parts.add(street.trim());
    } else if (city.trim().isNotEmpty) {
      parts.add(city.trim());
    }
    if (hasHouse) {
      parts.add(house.trim());
    }
    return parts.isEmpty ? city.trim() : parts.join(', ');
  }

  String get fullAddress {
    final parts = <String>[];
    if (city.trim().isNotEmpty) parts.add(city.trim());
    if (hasStreet) parts.add(street.trim());
    if (hasHouse) parts.add(house.trim());
    return parts.join(', ');
  }

  String get displayTitle => label.trim().isNotEmpty ? label.trim() : shortAddress;

  /// Resolves the concise settlement or region badge for UI surfaces such as
  /// the AppBar subtitle or house status card.
  ///
  /// - For [DtekRegion.kem], always returns `'Київ'`.
  /// - For [DtekRegion.krem], returns the cleaned and truncated settlement name
  ///   (e.g. `'Біла Церква'`), unless it would duplicate [avoidDuplicateIn]
  ///   (for example, when a streetless village address already displays the
  ///   settlement name in its primary title or short address). In that case,
  ///   or if [city] is empty, falls back to `'Обл.'` when
  ///   [fallbackToRegionBadge] is `true`, or `null` otherwise.
  String? locationBadgeLabel({
    required bool fallbackToRegionBadge,
    String? avoidDuplicateIn,
    int maxLength = AppFormatters.defaultSettlementBadgeMaxLength,
  }) {
    if (region == DtekRegion.kem) {
      return DtekRegionConfig.kem.shortBadge;
    }

    final fullSettlement =
        AppFormatters.formatSettlementName(city, maxLength: null);
    final fallback =
        fallbackToRegionBadge ? DtekRegionConfig.krem.shortBadge : null;
    if (fullSettlement.isEmpty || fullSettlement.toLowerCase() == 'київ') {
      return fallback;
    }

    if (avoidDuplicateIn != null && avoidDuplicateIn.trim().isNotEmpty) {
      final normalizedTarget = AppFormatters.formatSettlementName(
        avoidDuplicateIn,
        maxLength: null,
      ).toLowerCase();
      final normalizedSettlement = fullSettlement.toLowerCase();
      if (normalizedTarget == normalizedSettlement ||
          normalizedTarget.startsWith('$normalizedSettlement,')) {
        return fallback;
      }
    }

    return AppFormatters.formatSettlementName(
      fullSettlement,
      maxLength: maxLength,
    );
  }

  String get primaryGroup {
    if (preferredGroup.isNotEmpty && groups.contains(preferredGroup)) {
      return preferredGroup;
    }
    if (groups.isNotEmpty) return groups.first;
    if (preferredGroup.isNotEmpty) return preferredGroup;
    return DtekRegionConfig.forRegion(region).defaultGroup ?? '';
  }

  /// Cross-region qualified identifier for [primaryGroup] (empty if none).
  String get qualifiedPrimaryGroup {
    final primary = primaryGroup;
    return primary.isEmpty ? '' : qualifyGroup(region, primary);
  }

  /// Cross-region qualified identifiers for all assigned [groups].
  List<String> get qualifiedGroups =>
      List.unmodifiable(groups.map((g) => qualifyGroup(region, g)));

  bool get isMultiGroup => groups.length > 1;

  SavedAddress copyWith({
    String? id,
    DtekRegion? region,
    String? city,
    String? street,
    String? house,
    String? label,
    List<String>? groups,
    String? preferredGroup,
    bool? isFavorite,
    bool? notifyOutages,
    int? sortOrder,
    int? createdAt,
    KyivOblastRaion? raionOverride,
    bool clearRaionOverride = false,
  }) {
    return SavedAddress(
      id: id ?? this.id,
      region: region ?? this.region,
      city: city ?? this.city,
      street: street ?? this.street,
      house: house ?? this.house,
      label: label ?? this.label,
      groups: groups ?? this.groups,
      preferredGroup: preferredGroup ?? this.preferredGroup,
      isFavorite: isFavorite ?? this.isFavorite,
      notifyOutages: notifyOutages ?? this.notifyOutages,
      sortOrder: sortOrder ?? this.sortOrder,
      createdAt: createdAt ?? this.createdAt,
      raionOverride: clearRaionOverride
          ? null
          : (raionOverride ?? this.raionOverride),
    );
  }

  Map<String, Object?> toDbRow({
    bool includeRegion = false,
    bool includeRaionOverride = false,
  }) => {
        'id': id,
        if (includeRegion) 'region': region.id,
        if (includeRaionOverride) 'raion_override': raionOverride?.id,
        'city': city,
        'street': street,
        'house': house,
        'label': label,
        'groups_json': jsonEncode(groups),
        'preferred_group': preferredGroup,
        'is_favorite': isFavorite ? 1 : 0,
        'notify_outages': notifyOutages ? 1 : 0,
        'sort_order': sortOrder,
        'created_at': createdAt,
      };

  factory SavedAddress.fromDbRow(Map<String, Object?> row) {
    final region = DtekRegion.fromId(row['region'] as String?);
    final rawGroups = row['groups_json'] as String? ?? '[]';
    final decoded = jsonDecode(rawGroups);
    final groups = decoded is List
        ? decoded.whereType<String>().where((g) => g.isNotEmpty).toList()
        : <String>[];
    final preferred = row['preferred_group'] as String? ??
        (groups.isNotEmpty
            ? groups.first
            : (DtekRegionConfig.forRegion(region).defaultGroup ?? ''));
    return SavedAddress(
      id: row['id'] as String,
      region: region,
      city: row['city'] as String,
      street: row['street'] as String? ?? '',
      house: row['house'] as String? ?? '',
      label: row['label'] as String? ?? '',
      groups: List.unmodifiable(groups),
      preferredGroup: preferred,
      isFavorite: (row['is_favorite'] as int? ?? 0) == 1,
      notifyOutages: (row['notify_outages'] as int? ?? 1) == 1,
      sortOrder: row['sort_order'] as int? ?? 0,
      createdAt: row['created_at'] as int? ?? 0,
      raionOverride: region == DtekRegion.krem
          ? KyivOblastRaion.tryParse(row['raion_override'] as String?)
          : null,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SavedAddress &&
          id == other.id &&
          region == other.region &&
          city == other.city &&
          street == other.street &&
          house == other.house &&
          label == other.label &&
          listEquals(groups, other.groups) &&
          preferredGroup == other.preferredGroup &&
          isFavorite == other.isFavorite &&
          notifyOutages == other.notifyOutages &&
          sortOrder == other.sortOrder &&
          createdAt == other.createdAt &&
          raionOverride == other.raionOverride;

  @override
  int get hashCode => Object.hash(
        id,
        region,
        city,
        street,
        house,
        label,
        Object.hashAll(groups),
        preferredGroup,
        isFavorite,
        notifyOutages,
        sortOrder,
        createdAt,
        raionOverride,
      );
}

/// Live house-level outage observation parsed from DTEK `/ua/ajax` `getHomeNum`.
@immutable
class HouseOutageStatus {
  final DtekRegion region;
  final String city;
  final String street;
  final String house;
  final HouseOutageKind kind;
  final String rawType;
  final String subType;
  final String startDate;
  final String endDate;
  final List<String> groups;
  final bool hasVoluntarilyNote;
  final bool hasCekNote;
  final String cekText;
  final String updateTimestamp;
  final int fetchedAt;
  final String fullDtekMessage;

  static const Duration freshness = Duration(minutes: 30);

  const HouseOutageStatus({
    this.region = DtekRegion.krem,
    required this.city,
    required this.street,
    required this.house,
    required this.kind,
    this.rawType = '',
    this.subType = '',
    this.startDate = '',
    this.endDate = '',
    this.groups = const [],
    this.hasVoluntarilyNote = false,
    this.hasCekNote = false,
    this.cekText = '',
    this.updateTimestamp = '',
    this.fetchedAt = 0,
    this.fullDtekMessage = '',
  });

  bool isFreshAt(int nowMs) =>
      kind != HouseOutageKind.unknown &&
      fetchedAt > 0 &&
      fetchedAt <= nowMs + const Duration(minutes: 2).inMilliseconds &&
      nowMs - fetchedAt <= freshness.inMilliseconds;

  /// Parses DTEK's `"HH:mm dd.MM.yyyy"` timestamp in Europe/Kyiv time zone.
  static tz.TZDateTime? parseDtekDateTime(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return null;
    final match =
        RegExp(r'^(\d{1,2}):(\d{2})\s+(\d{1,2})\.(\d{1,2})\.(\d{4})$')
            .firstMatch(trimmed);
    if (match == null) return null;
    final hour = int.tryParse(match.group(1)!);
    final minute = int.tryParse(match.group(2)!);
    final day = int.tryParse(match.group(3)!);
    final month = int.tryParse(match.group(4)!);
    final year = int.tryParse(match.group(5)!);
    if (hour == null ||
        minute == null ||
        day == null ||
        month == null ||
        year == null ||
        hour < 0 ||
        hour > 23 ||
        minute < 0 ||
        minute > 59 ||
        month < 1 ||
        month > 12 ||
        day < 1 ||
        day > 31) {
      return null;
    }
    final dt =
        tz.TZDateTime(ScheduleClock.location, year, month, day, hour, minute);
    if (dt.year != year || dt.month != month || dt.day != day) return null;
    return dt;
  }

  tz.TZDateTime? get outageStartTime => parseDtekDateTime(startDate);
  tz.TZDateTime? get estimatedRestorationTime => parseDtekDateTime(endDate);

  /// Formats restoration time concisely relative to [now] (e.g., "до 22:57" or "до 02:00 (28.11)").
  String? formatRestorationShort(DateTime now) {
    final restored = estimatedRestorationTime;
    if (restored == null) {
      return endDate.trim().isEmpty ? null : 'до ${endDate.trim()}';
    }
    final nowKyiv = ScheduleClock.from(now);
    final timeStr = AppFormatters.fmtHM(restored.hour, restored.minute);
    final isSameDay = restored.year == nowKyiv.year &&
        restored.month == nowKyiv.month &&
        restored.day == nowKyiv.day;
    if (isSameDay) return 'до $timeStr';
    final dayStr =
        '${restored.day.toString().padLeft(2, '0')}.${restored.month.toString().padLeft(2, '0')}';
    return 'до $timeStr ($dayStr)';
  }

  /// Formats remaining duration until estimated restoration, or null if in the past/unavailable.
  String? formatRemainingUntilRestoration(DateTime now) {
    final restored = estimatedRestorationTime;
    if (restored == null) return null;
    final diff = restored.difference(ScheduleClock.from(now));
    if (diff.inMinutes <= 0) return null;
    return '~${AppFormatters.formatDuration(diff.inMinutes)}';
  }

  /// Stable fingerprint for notification deduplication (distinguishes reason, start, and end).
  String get outageFingerprint =>
      '${kind.name}|${subType.trim()}|${startDate.trim()}|${endDate.trim()}';

  /// Fingerprint of the outage event itself (ignoring restoration ETA adjustments).
  String get outageEventKey =>
      '${kind.name}|${subType.trim()}|${startDate.trim()}';

  /// Human-readable primary reason text for notifications and compact UI.
  String get reasonLabel {
    if (subType.trim().isNotEmpty) return subType.trim();
    switch (kind) {
      case HouseOutageKind.plannedRepair:
        return 'Планові ремонтні роботи';
      case HouseOutageKind.emergencyRepair:
        return 'Аварійні ремонтні роботи';
      case HouseOutageKind.emergencyUnscheduled:
        return 'Екстрені відключення';
      case HouseOutageKind.stabilization:
        return 'Стабілізаційне відключення';
      case HouseOutageKind.powerOn:
        return 'Відключень не зафіксовано';
      case HouseOutageKind.unknown:
        return 'Статус невідомий';
    }
  }

  Map<String, Object?> toJson() => {
        'region': region.id,
        'city': city,
        'street': street,
        'house': house,
        'kind': kind.name,
        'rawType': rawType,
        'subType': subType,
        'startDate': startDate,
        'endDate': endDate,
        'groups': groups,
        'hasVoluntarilyNote': hasVoluntarilyNote,
        'hasCekNote': hasCekNote,
        'cekText': cekText,
        'updateTimestamp': updateTimestamp,
        'fetchedAt': fetchedAt,
        'fullDtekMessage': fullDtekMessage,
      };

  factory HouseOutageStatus.fromJson(Map<String, dynamic> json) {
    final rawGroups = json['groups'];
    final groups = rawGroups is List
        ? rawGroups.whereType<String>().where((g) => g.isNotEmpty).toList()
        : <String>[];
    return HouseOutageStatus(
      region: DtekRegion.fromId(json['region'] as String?),
      city: json['city'] as String? ?? '',
      street: json['street'] as String? ?? '',
      house: json['house'] as String? ?? '',
      kind: HouseOutageKind.fromName(json['kind'] as String?),
      rawType: json['rawType'] as String? ?? '',
      subType: json['subType'] as String? ?? '',
      startDate: json['startDate'] as String? ?? '',
      endDate: json['endDate'] as String? ?? '',
      groups: List.unmodifiable(groups),
      hasVoluntarilyNote: json['hasVoluntarilyNote'] == true,
      hasCekNote: json['hasCekNote'] == true,
      cekText: json['cekText'] as String? ?? '',
      updateTimestamp: json['updateTimestamp'] as String? ?? '',
      fetchedAt: json['fetchedAt'] as int? ?? 0,
      fullDtekMessage: json['fullDtekMessage'] as String? ?? '',
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is HouseOutageStatus &&
          region == other.region &&
          city == other.city &&
          street == other.street &&
          house == other.house &&
          kind == other.kind &&
          rawType == other.rawType &&
          subType == other.subType &&
          startDate == other.startDate &&
          endDate == other.endDate &&
          listEquals(groups, other.groups) &&
          hasVoluntarilyNote == other.hasVoluntarilyNote &&
          hasCekNote == other.hasCekNote &&
          cekText == other.cekText &&
          updateTimestamp == other.updateTimestamp &&
          fetchedAt == other.fetchedAt &&
          fullDtekMessage == other.fullDtekMessage;

  @override
  int get hashCode => Object.hash(
        region,
        city,
        street,
        house,
        kind,
        rawType,
        subType,
        startDate,
        endDate,
        Object.hashAll(groups),
        hasVoluntarilyNote,
        hasCekNote,
        cekText,
        updateTimestamp,
        fetchedAt,
        fullDtekMessage,
      );
}
