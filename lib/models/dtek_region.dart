import 'package:flutter/foundation.dart';

/// Supported DTEK electricity distribution regions / operators.
///
/// Missing or legacy region identifiers ALWAYS default to [DtekRegion.krem].
/// Never infer a region from a city string such as `'Київ'` or `'м. Київ'`.
enum DtekRegion {
  /// Kyiv Oblast — DTEK Kyiv Regional Electric Networks (legacy default).
  krem('krem'),

  /// Kyiv City — DTEK Kyiv Electric Networks.
  kem('kem');

  final String id;
  const DtekRegion(this.id);

  /// Parses an explicit region identifier, defaulting to [DtekRegion.krem].
  static DtekRegion fromId(String? raw) {
    final normalized = raw?.trim().toLowerCase();
    if (normalized == 'kem') return DtekRegion.kem;
    return DtekRegion.krem;
  }

  /// Strictly parses a region identifier, returning `null` if unknown.
  static DtekRegion? tryParse(String? raw) {
    final normalized = raw?.trim().toLowerCase();
    return switch (normalized) {
      'krem' => DtekRegion.krem,
      'kem' => DtekRegion.kem,
      _ => null,
    };
  }
}

/// Shape of the `DisconSchedule.streets` catalog exposed by a DTEK region site.
enum StreetsCatalogFormat {
  /// Nested JSON object mapping city names to street lists (`{city: [streets]}`).
  nestedByCity,

  /// Flat JSON array of street names scoped to a single city (`[streets]`).
  flatArray,
}

/// Immutable operator configuration for a [DtekRegion].
@immutable
class DtekRegionConfig {
  final DtekRegion region;
  final String id;
  final String displayName;
  final String operatorName;
  final String shortBadge;
  final String origin;
  final String homePath;
  final String shutdownsPath;
  final String ajaxPath;
  final String streetsCacheFile;
  final StreetsCatalogFormat streetsFormat;
  final String? fixedCityName;
  final String? defaultGroup;
  final String topicPrefix;
  final int maxHtmlBytes;
  final List<String>? staticGroups;
  final String? outageDataUaRegionId;
  final List<String> outageDataUaUrls;

  const DtekRegionConfig({
    required this.region,
    required this.id,
    required this.displayName,
    required this.operatorName,
    required this.shortBadge,
    required this.origin,
    this.homePath = '/ua',
    this.shutdownsPath = '/ua/shutdowns',
    this.ajaxPath = '/ua/ajax',
    required this.streetsCacheFile,
    required this.streetsFormat,
    this.fixedCityName,
    this.defaultGroup,
    required this.topicPrefix,
    required this.maxHtmlBytes,
    this.staticGroups,
    this.outageDataUaRegionId,
    this.outageDataUaUrls = const [],
  });

  Uri get originUri => Uri.parse(origin);
  Uri get homeUri => originUri.resolve(homePath);
  Uri get shutdownsUri => originUri.resolve(shutdownsPath);
  Uri get ajaxUri => originUri.resolve(ajaxPath);
  String get snapshotTopic => '${topicPrefix}lumen_schedules_v1';
  String get emergencyTopic => '${topicPrefix}emergency_alerts';
  String get workerRegionParam => id;

  static const List<String> kremStaticGroups = [
    'GPV1.1',
    'GPV1.2',
    'GPV2.1',
    'GPV2.2',
    'GPV3.1',
    'GPV3.2',
    'GPV4.1',
    'GPV4.2',
    'GPV5.1',
    'GPV5.2',
    'GPV6.1',
    'GPV6.2',
  ];

  /// Standard Kyiv city queue list (`GPV1.1..GPV60.1`) used only as an instant
  /// UI picker fallback before live `fact.data` has been fetched. Parsers must
  /// keep using [kem.staticGroups] (`null`) so queues are discovered dynamically.
  static final List<String> kemDefaultPickerGroups = List.unmodifiable([
    for (var major = 1; major <= 60; major++) 'GPV$major.1',
  ]);

  static const DtekRegionConfig krem = DtekRegionConfig(
    region: DtekRegion.krem,
    id: 'krem',
    displayName: 'Київська область',
    operatorName: 'ДТЕК Київські регіональні електромережі',
    shortBadge: 'Обл.',
    origin: 'https://www.dtek-krem.com.ua',
    streetsCacheFile: 'dtek_streets_cache_v1.json',
    streetsFormat: StreetsCatalogFormat.nestedByCity,
    fixedCityName: null,
    defaultGroup: 'GPV2.1',
    topicPrefix: '',
    maxHtmlBytes: 2 * 1024 * 1024,
    staticGroups: kremStaticGroups,
    outageDataUaRegionId: 'kyiv-region',
    outageDataUaUrls: [
      'https://raw.githubusercontent.com/uapowerguardkit/outage-data-ua/main/data/kyiv-region.json',
      'https://raw.githubusercontent.com/osinniy/outage-data-ua-clean/main/data/kyiv-region.json',
    ],
  );

  static const DtekRegionConfig kem = DtekRegionConfig(
    region: DtekRegion.kem,
    id: 'kem',
    displayName: 'м. Київ',
    operatorName: 'ДТЕК Київські електромережі',
    shortBadge: 'Київ',
    origin: 'https://www.dtek-kem.com.ua',
    streetsCacheFile: 'dtek_streets_kem_cache_v1.json',
    streetsFormat: StreetsCatalogFormat.flatArray,
    fixedCityName: 'м. Київ',
    defaultGroup: null,
    topicPrefix: 'kem_',
    maxHtmlBytes: 4 * 1024 * 1024,
    staticGroups: null,
    outageDataUaRegionId: 'kyiv',
    outageDataUaUrls: [
      'https://raw.githubusercontent.com/uapowerguardkit/outage-data-ua/main/data/kyiv.json',
      'https://raw.githubusercontent.com/osinniy/outage-data-ua-clean/main/data/kyiv.json',
    ],
  );

  static const List<DtekRegionConfig> all = [krem, kem];

  static DtekRegionConfig forRegion(DtekRegion region) => switch (region) {
        DtekRegion.krem => krem,
        DtekRegion.kem => kem,
      };
}

/// Validates bare DTEK group/queue identifiers such as `GPV1.1`..`GPV60.1`.
final RegExp validGroupIdPattern = RegExp(r'^GPV[1-9]\d{0,2}\.[1-9]\d?$');

/// Returns `true` if [group] is a valid bare DTEK queue identifier.
bool isValidGroupId(String? group) =>
    group != null && validGroupIdPattern.hasMatch(group);

/// Parses a bare (or qualified) group identifier into numeric `(major, minor)`.
({int major, int minor})? parseGroupKey(String? raw) {
  if (raw == null || raw.isEmpty) return null;
  final bare = parseQualifiedGroup(raw).group;
  if (!validGroupIdPattern.hasMatch(bare)) return null;
  final numeric = bare.substring(3);
  final dot = numeric.indexOf('.');
  if (dot <= 0) return null;
  final major = int.tryParse(numeric.substring(0, dot));
  final minor = int.tryParse(numeric.substring(dot + 1));
  if (major == null || minor == null) return null;
  return (major: major, minor: minor);
}

/// Numerically compares two group identifiers (`GPV2.1 < GPV10.1 < GPV60.1`).
///
/// When qualified keys belong to different regions, [DtekRegion.krem] sorts
/// before [DtekRegion.kem].
int compareGroupIds(String a, String b) {
  final parsedA = parseQualifiedGroup(a);
  final parsedB = parseQualifiedGroup(b);
  if (parsedA.region != parsedB.region) {
    return parsedA.region.index.compareTo(parsedB.region.index);
  }
  final keyA = parseGroupKey(parsedA.group);
  final keyB = parseGroupKey(parsedB.group);
  if (keyA != null && keyB != null) {
    final majorCmp = keyA.major.compareTo(keyB.major);
    if (majorCmp != 0) return majorCmp;
    return keyA.minor.compareTo(keyB.minor);
  }
  return parsedA.group.compareTo(parsedB.group);
}

/// Encodes a group identifier for cross-region flat maps, DB keys, and widgets.
///
/// Legacy KREM keeps bare identifiers (e.g. `'GPV2.1'`); KEM uses `'kem:'`
/// prefix without underscores (e.g. `'kem:GPV18.1'`).
String qualifyGroup(DtekRegion region, String group) {
  final bare = parseQualifiedGroup(group).group;
  if (region == DtekRegion.krem) return bare;
  return '${region.id}:$bare';
}

/// Splits a bare or region-qualified group key into `(region, bareGroup)`.
({DtekRegion region, String group}) parseQualifiedGroup(String raw) {
  final trimmed = raw.trim();
  if (trimmed.startsWith('kem:')) {
    return (region: DtekRegion.kem, group: trimmed.substring(4));
  }
  if (trimmed.startsWith('krem:')) {
    return (region: DtekRegion.krem, group: trimmed.substring(5));
  }
  return (region: DtekRegion.krem, group: trimmed);
}
