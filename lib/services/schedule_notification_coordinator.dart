import 'dart:async';
import 'dart:io';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/schedule_status.dart';
import '../services/app_logger.dart';
import '../services/notification_service.dart';
import '../services/preferences_helper.dart';
import '../services/widget_service.dart';
import '../utils/app_formatters.dart';
import 'schedule_clock.dart';
import 'schedule_change_notification_service.dart';
import 'schedule_diff_formatter.dart';

class ScheduleNotificationCoordinator {
  final NotificationService _notifier;
  final WidgetService _widgetService;
  final bool? _isPlatformSupported;
  final DateTime Function() _now;

  ScheduleNotificationCoordinator({
    NotificationService? notifier,
    WidgetService? widgetService,
    bool? isPlatformSupported,
    DateTime Function()? now,
  })  : _notifier = notifier ?? NotificationService(),
        _widgetService = widgetService ?? WidgetService(),
        _isPlatformSupported = isPlatformSupported,
        _now = now ?? ScheduleClock.now;

  NotificationService get notifier => _notifier;
  WidgetService get widgetService => _widgetService;

  bool get isSupported =>
      _isPlatformSupported ?? (Platform.isAndroid || Platform.isWindows);

  String _formatDateKey(DateTime dt) => AppFormatters.formatDateKey(dt);

  static Future<void> _updateTail = Future.value();

  Future<void> _enqueue(Future<void> Function() operation) {
    final result = _updateTail.then((_) => operation());
    _updateTail =
        result.then<void>((_) {}, onError: (Object error, StackTrace stack) {
      AppLogger.w(
          'Notification update failed; subsequent updates remain runnable',
          tag: 'ScheduleNotificationCoordinator',
          error: error);
    });
    return result;
  }

  Future<void> handleScheduleUpdate({
    required Map<String, FullSchedule> allSchedules,
    required String currentGroup,
  }) {
    return _enqueue(() => _handleScheduleUpdate(
        allSchedules: allSchedules, currentGroup: currentGroup));
  }

  Future<void> _handleScheduleUpdate({
    required Map<String, FullSchedule> allSchedules,
    required String currentGroup,
  }) async {
    if (Platform.isAndroid) {
      await ScheduleChangeNotificationService()
          .observeSchedules(allSchedules, deliver: false);
      await _updateNotificationsOnly(
          allSchedules: allSchedules, currentGroup: currentGroup);
      await _widgetService.updateWidget(allSchedules);
      return;
    }
    try {
      final prefs = await PreferencesHelper.getSafeInstance();
      final notifyChange = prefs.getBool('notify_schedule_change') ?? true;
      final notifyTomorrow = prefs.getBool('notify_tomorrow_schedule') ?? true;
      final notifyPastChanges = prefs.getBool(
              ScheduleChangeNotificationService.notifyPastChangesPrefKey) ??
          false;
      final now = _now();
      final todayStr = _formatDateKey(now);
      final tomorrowStr = _formatDateKey(ScheduleClock.day(now, 1));

      final groupsToCheck =
          PreferencesHelper.getActiveNotificationGroups(prefs).toSet();

      for (final group in groupsToCheck) {
        if (!allSchedules.containsKey(group)) continue;

        final schedule = allSchedules[group]!;
        final keyHash = "prev_hash_${group}_today";
        final keyDate = "prev_date_${group}_today";

        final oldHash = prefs.getString(keyHash);
        final savedDate = prefs.getString(keyDate);
        final newHash = schedule.today.scheduleHash;
        int? sourceVersion;
        if (schedule.lastUpdatedSource.isNotEmpty) {
          try {
            sourceVersion =
                ScheduleClock.parseVersion(schedule.lastUpdatedSource);
          } on FormatException {
            sourceVersion = null;
          }
        }

        if (notifyChange &&
            savedDate == todayStr &&
            oldHash != null &&
            oldHash != newHash) {
          if (Platform.isWindows) {
            final suppressPastOnly = !notifyPastChanges &&
                ScheduleDiffFormatter.isPastOnlyChange(
                  previousHash: oldHash,
                  currentHash: newHash,
                  targetDate: todayStr,
                  now: now,
                );
            if (!suppressPastOnly) {
              final content = ScheduleDiffFormatter.format(
                currentSchedule: schedule.today,
                previousHash: oldHash,
                group: group,
                dayType: 'today',
                targetDate: todayStr,
                absoluteDate: false,
                includeGroup: false,
                sourceVersion: sourceVersion,
                now: now,
              );
              await _notifier.showImmediate(
                content.title,
                content.expandedBody,
                groupName: group,
              );
            }
          }
        }

        await prefs.setString(keyHash, newHash);
        await prefs.setString(keyDate, todayStr);

        // Track and notify tomorrow publication / updates on Windows as well.
        final keyTomorrowHash = "prev_hash_${group}_tomorrow";
        final keyTomorrowDate = "prev_date_${group}_tomorrow";
        final oldTomorrowHash = prefs.getString(keyTomorrowHash);
        final savedTomorrowDate = prefs.getString(keyTomorrowDate);
        final newTomorrowHash = schedule.tomorrow.scheduleHash;
        final hasTomorrow = !schedule.tomorrow.isEmpty &&
            newTomorrowHash != DailySchedule.emptyCode;

        if (Platform.isWindows && notifyTomorrow && hasTomorrow) {
          final isSameTomorrow = savedTomorrowDate == tomorrowStr;
          final isPublication = isSameTomorrow
              ? oldTomorrowHash == DailySchedule.emptyCode
              : savedDate == todayStr;
          final isChange = isSameTomorrow &&
              oldTomorrowHash != null &&
              oldTomorrowHash != DailySchedule.emptyCode &&
              oldTomorrowHash != newTomorrowHash;
          if (isPublication || isChange) {
            final content = ScheduleDiffFormatter.format(
              currentSchedule: schedule.tomorrow,
              previousHash: isPublication ? null : oldTomorrowHash,
              group: group,
              dayType: 'tomorrow',
              targetDate: tomorrowStr,
              published: isPublication,
              absoluteDate: false,
              includeGroup: false,
              sourceVersion: sourceVersion,
              now: now,
            );
            await _notifier.showImmediate(
              content.title,
              content.expandedBody,
              groupName: group,
              notificationId:
                  NotificationService.immediateGroupNotificationBaseId +
                      NotificationService.getGroupIndex(group) +
                      100,
            );
          }
        }

        if (hasTomorrow || savedTomorrowDate == tomorrowStr) {
          await prefs.setString(keyTomorrowHash, newTomorrowHash);
          await prefs.setString(keyTomorrowDate, tomorrowStr);
        }
      }
    } catch (e) {
      AppLogger.e("Error syncing hash", tag: 'Main', error: e);
    }

    await _updateNotificationsOnly(
      allSchedules: allSchedules,
      currentGroup: currentGroup,
    );
    if (Platform.isAndroid) await _widgetService.updateWidget(allSchedules);
  }

  Future<void> updateNotificationsOnly({
    required Map<String, FullSchedule> allSchedules,
    required String currentGroup,
  }) =>
      _enqueue(() => _updateNotificationsOnly(
          allSchedules: allSchedules, currentGroup: currentGroup));

  Future<void> _updateNotificationsOnly({
    required Map<String, FullSchedule> allSchedules,
    required String currentGroup,
  }) async {
    if (!isSupported) return;

    SharedPreferences? prefs;
    try {
      prefs = await PreferencesHelper.getSafeInstance();
    } catch (e) {
      AppLogger.w(
          "Error loading SharedPreferences in _updateNotificationsOnly: $e",
          tag: 'Main');
      return;
    }

    final notificationGroups =
        PreferencesHelper.getActiveNotificationGroups(prefs);

    bool first = true;
    for (String group in notificationGroups) {
      final schedule = allSchedules[group];
      if (schedule != null) {
        await _notifier.scheduleNotificationsForToday(schedule,
            groupName: group, cancelExisting: first);
        first = false;
      }
    }
  }
}
