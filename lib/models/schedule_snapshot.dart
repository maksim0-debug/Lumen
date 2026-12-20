import 'dart:convert';

import '../services/parser_service.dart';
import '../services/schedule_clock.dart';
import '../utils/app_formatters.dart';
import 'dtek_region.dart';
import 'schedule_status.dart';

/// Complete source publication, shared by FCM and the recovery API.
///
/// Supports legacy `v: 1` (KREM fixed 12 groups + 24-bit alerts bitmask) and
/// `v: 2` (region-scoped dynamic 1..500 groups + string alerts list).
class ScheduleSnapshot {
  static const int maxV1Bytes = 4096;
  static const int maxV2Bytes = 65536;
  static const int maxV2Groups = 500;

  final int schemaVersion;
  final DtekRegion region;
  final String journalId;
  final int sequence;
  final String todayDate;
  final String tomorrowDate;
  final int sourceVersion;
  final String sourceUpdatedAt;
  final int alerts;
  final Set<String> alertedGroups;
  final Map<String, FullSchedule> schedules;

  ScheduleSnapshot._(
    this.journalId,
    this.sequence,
    this.todayDate,
    this.tomorrowDate,
    this.sourceVersion,
    this.sourceUpdatedAt,
    this.alerts,
    this.schedules, {
    this.schemaVersion = 1,
    this.region = DtekRegion.krem,
    Set<String>? alertedGroups,
  }) : alertedGroups = Set.unmodifiable(alertedGroups ?? const <String>{});

  static String _date(Object? raw) {
    if (raw is! String) throw const FormatException('Missing snapshot date');
    final date = DateTime.tryParse(raw);
    if (date == null || AppFormatters.formatDateKey(date) != raw) {
      throw const FormatException('Invalid snapshot date');
    }
    return raw;
  }

  static DailySchedule _immutableDay(String encoded) => DailySchedule(
      List.unmodifiable(DailySchedule.fromEncodedString(encoded).hours));

  factory ScheduleSnapshot.parse(Object? raw, {DateTime? now}) {
    if (raw is String) {
      final byteLength = utf8.encode(raw).length;
      if (byteLength > maxV2Bytes) {
        throw const FormatException('Snapshot exceeds size limit');
      }
      final decoded = jsonDecode(raw);
      if (decoded is Map && decoded['v'] == 1 && byteLength > maxV1Bytes) {
        throw const FormatException('Snapshot exceeds size limit');
      }
      raw = decoded;
    }
    if (raw is! Map) {
      throw const FormatException('Unsupported snapshot schema');
    }
    final schemaVersion = raw['v'];
    if (schemaVersion == 1) {
      return _parseV1(raw, now: now);
    }
    if (schemaVersion == 2) {
      return _parseV2(raw, now: now);
    }
    throw const FormatException('Unsupported snapshot schema');
  }

  static ScheduleSnapshot _parseV1(Map raw, {DateTime? now}) {
    final journal = raw['journalId'];
    final sequence = raw['sequence'];
    final version = raw['sourceVersion'];
    final update = raw['sourceUpdatedAt'];
    final alerts = raw['alerts'];
    final groups = raw['groups'];
    final today = _date(raw['todayDate']);
    final tomorrow = _date(raw['tomorrowDate']);
    final todayValue = DateTime.parse(today);
    if (tomorrow !=
            AppFormatters.formatDateKey(DateTime(
                todayValue.year, todayValue.month, todayValue.day + 1)) ||
        journal is! String ||
        !RegExp(r'^[a-zA-Z0-9-]{1,64}$').hasMatch(journal) ||
        sequence is! int ||
        sequence < 1 ||
        sequence > 9007199254740991 ||
        version is! int ||
        version <= 0 ||
        version >
            (now ?? DateTime.now()).millisecondsSinceEpoch + 4 * 3600000 ||
        update is! String ||
        ScheduleClock.parseVersion(update) != version ||
        alerts is! int ||
        alerts < 0 ||
        alerts > 0xffffff ||
        groups is! Map ||
        groups.length != ParserService.allGroups.length) {
      throw const FormatException('Invalid snapshot metadata');
    }
    final schedules = <String, FullSchedule>{};
    bool? tomorrowPublished;
    final code = RegExp(r'^[0-4]{24}$');
    for (final group in ParserService.allGroups) {
      final pair = groups[group];
      if (pair is! List ||
          pair.length != 2 ||
          pair[0] is! String ||
          !code.hasMatch(pair[0] as String) ||
          (pair[1] != null &&
              (pair[1] is! String || !code.hasMatch(pair[1] as String)))) {
        throw const FormatException('Incomplete snapshot group');
      }
      final published = pair[1] != null;
      if (tomorrowPublished != null && tomorrowPublished != published) {
        throw const FormatException('Partial tomorrow publication');
      }
      tomorrowPublished = published;
      schedules[group] = FullSchedule(
        today: _immutableDay(pair[0] as String),
        tomorrow: published
            ? _immutableDay(pair[1] as String)
            : _immutableDay(DailySchedule.emptyCode),
        lastUpdatedSource: update,
      );
    }
    return ScheduleSnapshot._(
      journal,
      sequence,
      today,
      tomorrow,
      version,
      update,
      alerts,
      Map.unmodifiable(schedules),
      schemaVersion: 1,
      region: DtekRegion.krem,
    );
  }

  static ScheduleSnapshot _parseV2(Map raw, {DateTime? now}) {
    final region = DtekRegion.tryParse(raw['region'] as String?);
    final journal = raw['journalId'];
    final sequence = raw['sequence'];
    final version = raw['sourceVersion'];
    final update = raw['sourceUpdatedAt'];
    final rawAlerts = raw['alerts'];
    final groups = raw['groups'];
    final today = _date(raw['todayDate']);
    final tomorrow = _date(raw['tomorrowDate']);
    final todayValue = DateTime.parse(today);
    if (region == null ||
        tomorrow !=
            AppFormatters.formatDateKey(DateTime(
                todayValue.year, todayValue.month, todayValue.day + 1)) ||
        journal is! String ||
        !RegExp(r'^[a-zA-Z0-9-]{1,64}$').hasMatch(journal) ||
        sequence is! int ||
        sequence < 1 ||
        sequence > 9007199254740991 ||
        version is! int ||
        version <= 0 ||
        version >
            (now ?? DateTime.now()).millisecondsSinceEpoch + 4 * 3600000 ||
        update is! String ||
        ScheduleClock.parseVersion(update) != version ||
        rawAlerts is! List ||
        groups is! Map ||
        groups.isEmpty ||
        groups.length > maxV2Groups) {
      throw const FormatException('Invalid snapshot metadata');
    }

    final alerted = <String>{};
    for (final entry in rawAlerts) {
      if (entry is! String || entry.trim().isEmpty) {
        throw const FormatException('Invalid snapshot alerts entry');
      }
      alerted.add(entry.trim());
    }

    final schedules = <String, FullSchedule>{};
    final code = RegExp(r'^[0-4]{24}$');
    final sortedEntries = groups.entries.toList()
      ..sort((a, b) => compareGroupIds('${a.key}', '${b.key}'));
    for (final entry in sortedEntries) {
      final rawKey = entry.key;
      if (rawKey is! String || !isValidGroupId(rawKey)) {
        throw const FormatException('Invalid snapshot group key');
      }
      final pair = entry.value;
      if (pair is! List || pair.length != 2 || pair[0] is! String) {
        throw const FormatException('Incomplete snapshot group');
      }
      final todayCode = pair[0] as String;
      if (!code.hasMatch(todayCode)) {
        throw const FormatException('Incomplete snapshot group');
      }
      final rawTomorrow = pair[1];
      final tomorrowPublished =
          rawTomorrow != null && rawTomorrow != DailySchedule.emptyCode;
      if (tomorrowPublished &&
          (rawTomorrow is! String || !code.hasMatch(rawTomorrow))) {
        throw const FormatException('Incomplete snapshot group');
      }
      schedules[rawKey] = FullSchedule(
        today: _immutableDay(todayCode),
        tomorrow: tomorrowPublished
            ? _immutableDay(rawTomorrow as String)
            : _immutableDay(DailySchedule.emptyCode),
        lastUpdatedSource: update,
      );
    }

    return ScheduleSnapshot._(
      journal,
      sequence,
      today,
      tomorrow,
      version,
      update,
      0,
      Map.unmodifiable(schedules),
      schemaVersion: 2,
      region: region,
      alertedGroups: alerted,
    );
  }

  /// Cross-region qualified view of [schedules] (bare for KREM, `kem:` for KEM).
  Map<String, FullSchedule> get qualifiedSchedules => Map.unmodifiable({
        for (final entry in schedules.entries)
          qualifyGroup(region, entry.key): entry.value,
      });

  bool alertsFor(String group, String dayType) {
    final bare = parseQualifiedGroup(group).group;
    if (schemaVersion >= 2) {
      final qualified = qualifyGroup(region, bare);
      return alertedGroups.contains(bare) ||
          alertedGroups.contains(qualified) ||
          alertedGroups.contains('$bare:$dayType') ||
          alertedGroups.contains('$qualified:$dayType');
    }
    final index = ParserService.allGroups.indexOf(bare);
    if (index < 0) return false;
    return alerts & (1 << (index * 2 + (dayType == 'tomorrow' ? 1 : 0))) != 0;
  }

  bool isCurrent(DateTime now) =>
      todayDate == AppFormatters.formatDateKey(ScheduleClock.from(now));

  Map<String, Object?> toJson() {
    if (schemaVersion >= 2) {
      return {
        'v': 2,
        'region': region.id,
        'journalId': journalId,
        'sequence': sequence,
        'todayDate': todayDate,
        'tomorrowDate': tomorrowDate,
        'sourceVersion': sourceVersion,
        'sourceUpdatedAt': sourceUpdatedAt,
        'alerts': alertedGroups.toList()..sort(),
        'groups': {
          for (final e in schedules.entries)
            e.key: [
              e.value.today.scheduleHash,
              e.value.tomorrow.isEmpty
                  ? DailySchedule.emptyCode
                  : e.value.tomorrow.scheduleHash,
            ]
        },
      };
    }
    return {
      'v': 1,
      'journalId': journalId,
      'sequence': sequence,
      'todayDate': todayDate,
      'tomorrowDate': tomorrowDate,
      'sourceVersion': sourceVersion,
      'sourceUpdatedAt': sourceUpdatedAt,
      'alerts': alerts,
      'groups': {
        for (final e in schedules.entries)
          e.key: [
            e.value.today.scheduleHash,
            e.value.tomorrow.isEmpty ? null : e.value.tomorrow.scheduleHash,
          ]
      },
    };
  }
}
