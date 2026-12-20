import 'dart:io';

import '../../models/data_source_mode.dart';
import '../../models/dtek_region.dart';
import '../../models/schedule_status.dart';
import '../../utils/app_formatters.dart';
import '../parser_service.dart';
import '../preferences_helper.dart';

/// Result object for region resolution with explicit validation error detection.
class RegionResolution {
  final DtekRegion region;
  final String? error;
  final bool isValid;

  const RegionResolution.success(this.region)
      : error = null,
        isValid = true;

  const RegionResolution.failure(this.error)
      : region = DtekRegion.krem,
        isValid = false;
}

/// Result object for group resolution with explicit validation error detection.
class GroupResolution {
  final DtekRegion region;
  final String? group;
  final String? error;
  final String errorCode;
  final bool isValid;

  const GroupResolution.success(
    this.group, {
    this.region = DtekRegion.krem,
  })  : error = null,
        errorCode = '',
        isValid = true;

  const GroupResolution.failure(
    this.error, {
    this.errorCode = 'INVALID_GROUP',
  })  : region = DtekRegion.krem,
        group = null,
        isValid = false;

  /// Canonical cross-region key (`GPV2.1` for KREM, `kem:GPV18.1` for KEM).
  String get qualifiedGroup =>
      group == null ? '' : qualifyGroup(region, group!);
}

/// Centralized helper utilities for request parameter normalization and structured data conversion.
class ApiHelpers {
  /// Resolves optional `?region=krem|kem` query parameter (defaults to KREM).
  static RegionResolution resolveRegion(HttpRequest request) {
    final raw = request.uri.queryParameters['region'];
    if (raw == null || raw.trim().isEmpty) {
      return const RegionResolution.success(DtekRegion.krem);
    }
    final parsed = DtekRegion.tryParse(raw);
    if (parsed == null) {
      return RegionResolution.failure(
        'Невідомий регіон "$raw". Доступні регіони: krem, kem',
      );
    }
    return RegionResolution.success(parsed);
  }

  /// Resolves a region and bare group from query parameter or raw value.
  static GroupResolution parseGroupValue(
    String rawGroup, {
    DtekRegion? explicitRegion,
  }) {
    final trimmed = rawGroup.trim();
    final hasKemPrefix = trimmed.toLowerCase().startsWith('kem:');
    final hasKremPrefix = trimmed.toLowerCase().startsWith('krem:');
    final parsed = parseQualifiedGroup(
      hasKemPrefix
          ? 'kem:${trimmed.substring(4)}'
          : hasKremPrefix
              ? 'krem:${trimmed.substring(5)}'
              : trimmed,
    );
    if ((hasKemPrefix || hasKremPrefix) &&
        explicitRegion != null &&
        explicitRegion != parsed.region) {
      return GroupResolution.failure(
        'Префікс групи "$rawGroup" не відповідає параметру region="${explicitRegion.id}".',
      );
    }
    final region = (hasKemPrefix || hasKremPrefix)
        ? parsed.region
        : (explicitRegion ?? DtekRegion.krem);
    final normalizedBare = parsed.group.trim().toUpperCase();
    final isValid = region == DtekRegion.kem
        ? isValidGroupId(normalizedBare)
        : ParserService.allGroups.contains(normalizedBare);
    if (isValid) {
      return GroupResolution.success(normalizedBare, region: region);
    }
    final hint = region == DtekRegion.kem
        ? 'Очікується формат GPV1.1..GPV60.1'
        : 'Доступні групи: ${ParserService.allGroups.join(", ")}';
    return GroupResolution.failure('Невідома група "$rawGroup". $hint');
  }

  /// Resolves the GPV group (and region) from query parameters or user preferences.
  /// If an invalid region or group query parameter is explicitly provided, returns a failure rather than silently defaulting.
  static Future<GroupResolution> resolveGroup(HttpRequest request) async {
    final rawRegion = request.uri.queryParameters['region'];
    DtekRegion? explicitRegion;
    if (rawRegion != null && rawRegion.trim().isNotEmpty) {
      final regionRes = resolveRegion(request);
      if (!regionRes.isValid) {
        return GroupResolution.failure(regionRes.error,
            errorCode: 'INVALID_REGION');
      }
      explicitRegion = regionRes.region;
    }

    final queryGroup = request.uri.queryParameters['group'];
    if (queryGroup != null && queryGroup.trim().isNotEmpty) {
      return parseGroupValue(queryGroup, explicitRegion: explicitRegion);
    }

    try {
      final prefs = await PreferencesHelper.getSafeInstance();
      final savedRegion = DtekRegion.fromId(prefs.getString('selected_region'));
      final targetRegion = explicitRegion ?? savedRegion;
      final saved = prefs.getString('selected_group');
      if (saved != null && saved.trim().isNotEmpty) {
        final parsed = parseQualifiedGroup(saved);
        if (explicitRegion == null || parsed.region == explicitRegion) {
          final valid = parsed.region == DtekRegion.kem
              ? isValidGroupId(parsed.group)
              : ParserService.allGroups.contains(parsed.group);
          if (valid) {
            return GroupResolution.success(parsed.group, region: parsed.region);
          }
        }
      }
      if (targetRegion == DtekRegion.kem) {
        return const GroupResolution.success('GPV1.1', region: DtekRegion.kem);
      }
    } catch (_) {}

    return const GroupResolution.success('GPV2.1', region: DtekRegion.krem);
  }

  /// Resolves data source mode (real vs predicted).
  static DataSourceMode resolveMode(HttpRequest request) {
    final modeStr = request.uri.queryParameters['mode']?.toLowerCase().trim();
    if (modeStr == 'predicted') {
      return DataSourceMode.predicted;
    }
    return DataSourceMode.real;
  }

  /// Converts a DailySchedule into combined machine-readable and UI-friendly interval representations.
  static List<Map<String, dynamic>> buildStructuredIntervals(
      DailySchedule schedule) {
    if (schedule.isEmpty) return [];

    final slots = schedule.toSlots();
    final List<Map<String, dynamic>> intervals = [];
    int i = 0;

    while (i < slots.length) {
      final currentStatus = slots[i];
      int j = i + 1;
      while (j < slots.length && slots[j] == currentStatus) {
        j++;
      }

      final start = AppFormatters.formatTime(i * 30);
      final end = AppFormatters.formatTime(j * 30);
      final durationMins = (j - i) * 30;

      String statusStr;
      String statusLabel;
      switch (currentStatus) {
        case SlotStatus.on:
          statusStr = 'on';
          statusLabel = 'ON';
          break;
        case SlotStatus.off:
          statusStr = 'off';
          statusLabel = 'OFF';
          break;
        case SlotStatus.maybe:
          statusStr = 'maybe';
          statusLabel = 'MAYBE';
          break;
        case SlotStatus.unknown:
          statusStr = 'unknown';
          statusLabel = '?';
          break;
      }

      intervals.add({
        'start': start,
        'end': end,
        'status': statusStr,
        'status_label': statusLabel,
        'duration_minutes': durationMins,
        'duration_formatted': AppFormatters.formatDuration(durationMins),
        'time_range': '$start - $end',
      });

      i = j;
    }

    return intervals;
  }
}
