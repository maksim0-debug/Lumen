import 'schedule_clock.dart';
import 'dart:io';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:lumen_schedule_widgets/lumen_schedule_widgets.dart';
import '../models/dtek_region.dart';
import '../utils/app_formatters.dart';
import '../models/schedule_status.dart';
import 'app_logger.dart';
import 'android_fetch_diagnostics.dart';

class WidgetService {
  static const int maxPayloadBytes = 65536;

  static final WidgetService _instance = WidgetService._internal();
  factory WidgetService() => _instance;
  WidgetService._internal();

  /// Builds a `v: 2` widget snapshot JSON payload aligned with `WidgetSnapshotPlugin.java`.
  ///
  /// Uses qualified group keys (`'GPV2.1'`, `'kem:GPV18.1'`), per-region monotonic
  /// watermarks (`regionWatermarks` / `regionUpdatedAt`), string-list `alerts`,
  /// and strictly enforces the 65536 UTF-8 byte ceiling by prioritizing subscribed
  /// groups, then KREM 12 groups, then remaining KEM groups sorted numerically.
  @visibleForTesting
  static String buildSnapshotPayload(
    Map<String, FullSchedule> allSchedules, {
    DateTime? now,
    Set<String> prioritizedGroups = const {},
    List<String> alerts = const [],
  }) {
    final clock = now ?? ScheduleClock.now();
    final regionWatermarks = <String, int>{};
    final regionUpdatedAt = <String, String>{};
    final normalizedGroups = <String, FullSchedule>{};

    for (final entry in allSchedules.entries) {
      final parsed = parseQualifiedGroup(entry.key);
      if (!isValidGroupId(parsed.group)) continue;
      final qualified = qualifyGroup(parsed.region, parsed.group);
      normalizedGroups[qualified] = entry.value;

      final update = entry.value.lastUpdatedSource;
      regionUpdatedAt.putIfAbsent(parsed.region.id, () => update);
      try {
        final parsedVer = ScheduleClock.parseVersion(update);
        final prevVer = regionWatermarks[parsed.region.id] ?? 0;
        if (parsedVer >= prevVer) {
          regionWatermarks[parsed.region.id] = parsedVer;
          regionUpdatedAt[parsed.region.id] = update;
        }
      } on FormatException {
        // Manual/legacy cache rows remain displayable without resetting valid watermarks.
        regionWatermarks.putIfAbsent(parsed.region.id, () => 0);
      }
    }

    final primaryRegion = regionWatermarks.containsKey(DtekRegion.krem.id)
        ? DtekRegion.krem.id
        : (regionWatermarks.keys.isNotEmpty
            ? regionWatermarks.keys.first
            : DtekRegion.krem.id);
    // Use the monotonic maximum across regions for the top-level version so a
    // newer KEM update does not cause mixed-region snapshots to be dropped.
    final sourceVersion = regionWatermarks.values
        .fold<int>(0, (best, value) => value > best ? value : best);
    final sourceUpdatedAt = regionUpdatedAt[primaryRegion] ??
        (allSchedules.values.isNotEmpty
            ? allSchedules.values.first.lastUpdatedSource
            : '');

    final orderedKeys = <String>[];
    final seen = <String>{};
    void addKey(String raw) {
      final parsed = parseQualifiedGroup(raw);
      if (!isValidGroupId(parsed.group)) return;
      final qualified = qualifyGroup(parsed.region, parsed.group);
      if (normalizedGroups.containsKey(qualified) && seen.add(qualified)) {
        orderedKeys.add(qualified);
      }
    }

    for (final g in prioritizedGroups) {
      addKey(g);
    }
    for (final g in DtekRegionConfig.kremStaticGroups) {
      addKey(g);
    }
    final remaining = normalizedGroups.keys
        .where((k) => !seen.contains(k))
        .toList()
      ..sort(compareGroupIds);
    orderedKeys.addAll(remaining);

    final baseMap = <String, Object?>{
      'v': 2,
      'todayDate': AppFormatters.formatDateKey(clock),
      'tomorrowDate': AppFormatters.formatDateKey(ScheduleClock.day(clock, 1)),
      'sourceVersion': sourceVersion,
      'sourceUpdatedAt': sourceUpdatedAt,
      if (regionWatermarks.isNotEmpty) 'regionWatermarks': regionWatermarks,
      if (regionUpdatedAt.isNotEmpty) 'regionUpdatedAt': regionUpdatedAt,
      'alerts': alerts
          .where((a) {
            final parsed = parseQualifiedGroup(a);
            return isValidGroupId(parsed.group);
          })
          .map((a) {
            final parsed = parseQualifiedGroup(a);
            return qualifyGroup(parsed.region, parsed.group);
          })
          .toList(),
    };

    final groupsMap = <String, List<String>>{};
    for (final key in orderedKeys) {
      final schedule = normalizedGroups[key]!;
      groupsMap[key] = [
        schedule.today.scheduleHash,
        schedule.tomorrow.scheduleHash,
      ];
    }

    final fullPayload = jsonEncode({...baseMap, 'groups': groupsMap});
    if (utf8.encode(fullPayload).length <= maxPayloadBytes) {
      return fullPayload;
    }

    // Trim strictly from the lowest-priority tail while keeping payload valid UTF-8 JSON.
    final fitted = <String, List<String>>{};
    String best = jsonEncode({...baseMap, 'groups': fitted});
    for (final key in orderedKeys) {
      fitted[key] = groupsMap[key]!;
      final candidate = jsonEncode({...baseMap, 'groups': fitted});
      if (utf8.encode(candidate).length > maxPayloadBytes) {
        fitted.remove(key);
        break;
      }
      best = candidate;
    }
    return best;
  }

  Future<void> updateWidget(
    Map<String, FullSchedule> allSchedules, {
    Set<String> prioritizedGroups = const {},
    List<String> alerts = const [],
  }) async {
    if (!Platform.isAndroid) return;

    AppLogger.d("Оновлення даних для віджетів...", tag: 'WidgetService');

    try {
      if (allSchedules.isEmpty) return;
      final payload = buildSnapshotPayload(
        allSchedules,
        prioritizedGroups: prioritizedGroups,
        alerts: alerts,
      );
      await LumenScheduleWidgets.applySnapshot(payload);
      AppLogger.i('Дані графіків атомарно передано Android-віджетам',
          tag: 'WidgetService');
      AndroidFetchDiagnostics.current?.event('widgets_updated', {
        'groups': allSchedules.length,
        'payloadBytes': utf8.encode(payload).length,
      });
    } catch (error) {
      AndroidFetchDiagnostics.current?.event(
          'widgets_update_error', AndroidFetchDiagnostics.errorFields(error),
          level: AppLogLevel.error);
      AppLogger.e('Помилка оновлення віджетів',
          tag: 'WidgetService', error: error);
      rethrow;
    }
  }
}
