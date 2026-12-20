import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/dtek_region.dart';
import '../models/schedule_change_event.dart';
import '../utils/app_formatters.dart';
import 'address_storage_service.dart';
import 'parser_service.dart';
import 'preferences_helper.dart';
import 'schedule_clock.dart';
import 'schedule_reminder_plan.dart';

class AndroidOutageNotifications {
  static const _channel = MethodChannel('lumen/outage_notifications');
  static const mergeKey = 'merge_outage_reminders';
  static const graceKey = 'outage_card_grace_minutes';
  static const hoursKey = 'outage_info_retention_hours';
  static const graceChoices = [0, 15, 30, 60, 120];
  static const hoursChoices = [1, 6, 12, 24];

  static int grace(SharedPreferences prefs) {
    final value = prefs.getInt(graceKey);
    return graceChoices.contains(value) ? value! : 60;
  }

  static int hours(SharedPreferences prefs) {
    final value = prefs.getInt(hoursKey);
    return hoursChoices.contains(value) ? value! : 24;
  }

  static Future<void> syncPolicy(SharedPreferences prefs) async {
    await prefs.reload();
    final activeKeys = PreferencesHelper.getActiveNotificationGroups(prefs);
    final kremIndices = <int>[];
    final qualifiedKeys = <String>[];
    for (final raw in activeKeys) {
      final parsed = parseQualifiedGroup(raw);
      qualifiedKeys.add(qualifyGroup(parsed.region, parsed.group));
      if (parsed.region == DtekRegion.krem) {
        final idx = ParserService.allGroups.indexOf(parsed.group);
        if (idx >= 0) kremIndices.add(idx);
      }
    }
    await _channel.invokeMethod<void>('policy', {
      'merge': prefs.getBool(mergeKey) ?? true,
      'grace': grace(prefs),
      'hours': hours(prefs),
      'groups': kremIndices,
      'groupKeys': qualifiedKeys,
      'today': AppFormatters.formatDateKey(ScheduleClock.now()),
      'notifyToday': prefs.getBool('notify_schedule_change') ?? true,
      'notifyTomorrow': prefs.getBool('notify_tomorrow_schedule') ?? true,
      'emergency': prefs.getBool('notify_emergency_outages') ?? true,
      'houses':
          prefs.getBool(AddressStorageService.notifyHouseOutagesPrefKey) ??
              true,
    });
  }

  static Map<String, Object> signals(List<ScheduleReminder> reminders) {
    final latest = <int, int>{};
    for (final reminder in reminders) {
      final event = reminder.eventTime.millisecondsSinceEpoch;
      final fire = reminder.time.millisecondsSinceEpoch;
      if (fire > (latest[event] ?? 0)) latest[event] = fire;
    }
    return {
      for (final reminder in reminders)
        '${reminder.id}': {
          'event': reminder.eventTime.millisecondsSinceEpoch,
          'fire': reminder.time.millisecondsSinceEpoch,
          'title': reminder.cardTitle,
          'body': reminder.cardBody,
          'last': latest[reminder.eventTime.millisecondsSinceEpoch] ==
              reminder.time.millisecondsSinceEpoch,
        },
    };
  }

  static Future<void> plan(
      int group, DateTime now, String source, List<ScheduleReminder> reminders,
      {String? scheduleHash,
      DtekRegion region = DtekRegion.krem,
      String? groupKey}) async {
    int version = 0;
    try {
      version = ScheduleClock.parseVersion(source);
    } on FormatException {
      // Manual and legacy schedules have no source publication timestamp.
    }
    await _channel.invokeMethod<void>('plan', {
      if (region == DtekRegion.krem) 'group': group,
      'region': region.id,
      if (groupKey != null) 'groupKey': groupKey,
      'day': ScheduleClock.day(now).millisecondsSinceEpoch,
      'version': version,
      if (scheduleHash != null) 'hash': scheduleHash,
      'signals': signals(reminders),
    });
  }

  static Future<void> clearPlans() =>
      _channel.invokeMethod<void>('clearPlans', {});

  static String scheduleTag(ScheduleChangeEvent e) =>
      'schedule/${e.qualifiedGroup}/${e.targetDate}';
  static const emergencyTag = 'emergency';
  static const kemEmergencyTag = 'emergency_kem';
  static String emergencyTagFor(DtekRegion region) =>
      region == DtekRegion.kem ? kemEmergencyTag : emergencyTag;
  static String houseTag(String id, {DtekRegion region = DtekRegion.krem}) =>
      region == DtekRegion.kem ? 'house/kem:$id' : 'house/$id';

  static Future<({int time, bool restoration})?> visibleReminder(
      int group) async {
    final value = await _channel
        .invokeMapMethod<String, Object?>('visibleReminder', {'group': group});
    return value == null
        ? null
        : (
            time: value['event'] as int,
            restoration: value['restoration'] as bool
          );
  }

  static Future<({int time, bool restoration})?> visibleReminderFor(
      String qualifiedGroup) async {
    final parsed = parseQualifiedGroup(qualifiedGroup);
    if (parsed.region == DtekRegion.krem) {
      final index = ParserService.allGroups.indexOf(parsed.group);
      return index >= 0 ? visibleReminder(index) : null;
    }
    final value = await _channel.invokeMapMethod<String, Object?>(
      'visibleReminder',
      {
        'region': parsed.region.id,
        'groupKey': qualifyGroup(parsed.region, parsed.group),
      },
    );
    return value == null
        ? null
        : (
            time: value['event'] as int,
            restoration: value['restoration'] as bool
          );
  }

  static Future<void> addressScope(String id,
      {int? observed,
      int? until,
      String? label,
      DtekRegion region = DtekRegion.krem,
      List<String> groups = const []}) {
    final kremIndices = <int>[];
    final qualifiedKeys = <String>[];
    for (final raw in groups) {
      final parsed = parseQualifiedGroup(raw);
      final effectiveRegion =
          raw.contains(':') ? parsed.region : region;
      final qualified = qualifyGroup(effectiveRegion, parsed.group);
      qualifiedKeys.add(qualified);
      if (effectiveRegion == DtekRegion.krem) {
        final idx = ParserService.allGroups.indexOf(parsed.group);
        if (idx >= 0) kremIndices.add(idx);
      }
    }
    return _channel.invokeMethod<void>('addressScope', {
      'id': region == DtekRegion.kem ? 'kem:$id' : id,
      'region': region.id,
      if (observed != null) 'observed': observed,
      if (until != null) 'until': until,
      if (label != null) 'label': label,
      'groups': kremIndices,
      'groupKeys': qualifiedKeys,
    });
  }

  static Future<void> extendVisible(int id, String tag, int limit,
          {int? version, String? fingerprint}) =>
      _channel.invokeMethod<void>('refresh', {
        'card': id,
        'tag': tag,
        'limit': limit,
        if (version != null) 'version': version,
        if (fingerprint != null) 'fingerprint': fingerprint
      });

  static Future<void> info(
      {required String kind,
      required int id,
      required String tag,
      required String title,
      required String body,
      String? bigBody,
      String? subText,
      required int version,
      int? limit,
      int? group,
      String? groupKey,
      String? region,
      String? date,
      String? fingerprint,
      bool activeEmergency = false}) async {
    await _channel.invokeMethod<void>('info', {
      'kind': kind,
      'card': id,
      'tag': tag,
      'title': title,
      'body': body,
      if (bigBody != null) 'bigBody': bigBody,
      if (subText != null) 'subText': subText,
      'version': version,
      'when': DateTime.now().millisecondsSinceEpoch,
      if (limit != null) 'limit': limit,
      if (group != null) 'group': group,
      if (groupKey != null) 'groupKey': groupKey,
      if (region != null) 'region': region,
      if (date != null) 'date': date,
      'activeEmergency': activeEmergency,
      if (fingerprint != null) 'fingerprint': fingerprint,
    });
  }

  static Future<void> dismiss(int id, String tag, {int? version}) async {
    await _channel.invokeMethod<void>('dismiss', {
      'card': id,
      'tag': tag,
      if (version != null) 'version': version,
    });
  }
}
