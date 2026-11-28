import 'dart:io';
import 'android_outage_notifications.dart';
import '../models/emergency_status.dart';
import 'app_logger.dart';
import 'emergency_status_service.dart';
import 'notification_service.dart';
import 'preferences_helper.dart';

class EmergencyNotificationService {
  final EmergencyStatusService statusService;
  final Future<void> Function(bool active)? _show;
  final Future<bool> Function() _enabled;

  EmergencyNotificationService(
      {EmergencyStatusService? statusService,
      Future<void> Function(bool)? show,
      Future<bool> Function()? enabled})
      : statusService = statusService ?? EmergencyStatusService(),
        _show = show,
        _enabled = enabled ?? _notificationsEnabled;

  static Future<bool> _notificationsEnabled() async {
    final prefs = await PreferencesHelper.getSafeInstance();
    // The background isolate may have an older preferences cache.
    await prefs.reload();
    return prefs.getBool('notify_emergency_outages') ?? true;
  }

  static Future<void> _showNotification(EmergencyStatus status) async {
    final active = status.active!;
    final isPossible = status.isPossible;
    final title = active
        ? (isPossible ? 'Можливі екстрені відключення' : 'Екстрені відключення')
        : 'Екстрені відключення скасовано';
    final body = active
        ? (isPossible
            ? 'ДТЕК повідомляє про можливі або локальні відключення. Перевірте повідомлення ДТЕК.'
            : 'ДТЕК повідомляє про екстрені відключення. Можливі відхилення від графіків.')
        : 'ДТЕК повідомляє про скасування екстрених відключень.';
    if (Platform.isAndroid) {
      await NotificationService().prepareAndroidCards();
      return AndroidOutageNotifications.info(
          kind: 'emergency',
          id: NotificationService.emergencyNotificationId,
          tag: AndroidOutageNotifications.emergencyTag,
          title: title,
          body: body,
          version: status.changedAt,
          activeEmergency: active,
          limit: active
              ? status.observedAt + EmergencyStatus.freshness.inMilliseconds
              : null);
    }
    return NotificationService().showImmediate(
      title,
      body,
      notificationId: NotificationService.emergencyNotificationId,
      rethrowOnError: true,
    );
  }

  Future<bool> handlePush(Map<String, dynamic> data,
      {bool notify = true}) async {
    final push =
        EmergencyPush.parse(data, DateTime.now().millisecondsSinceEpoch);
    if (push == null) {
      AppLogger.w('Ignoring expired or incomplete emergency push',
          tag: 'Emergency');
      return false;
    }
    final status = await statusService.observe(push.observation);
    if (notify &&
        status.active == push.observation.active &&
        status.seenAt == push.observation.observedAt) {
      await notifyStatus(status);
    }
    return true;
  }

  Future<void> notifyLatest({bool rethrowOnError = false}) async =>
      notifyStatus(await statusService.read(), rethrowOnError: rethrowOnError);

  Future<void> notifyStatus(EmergencyStatus status,
      {bool rethrowOnError = false}) async {
    try {
      if (status.active == null ||
          !status.isFreshAt(DateTime.now().millisecondsSinceEpoch) ||
          !await _enabled()) {
        return;
      }
      await statusService.deliverNotification(status,
          () => _show?.call(status.active!) ?? _showNotification(status));
      if (Platform.isAndroid && status.active == true) {
        await AndroidOutageNotifications.extendVisible(
            NotificationService.emergencyNotificationId,
            AndroidOutageNotifications.emergencyTag,
            status.observedAt + EmergencyStatus.freshness.inMilliseconds,
            version: status.changedAt);
      }
      final latest = await statusService.read();
      if (latest.changedAt > status.changedAt) {
        await notifyStatus(latest, rethrowOnError: rethrowOnError);
      }
    } catch (error, stack) {
      AppLogger.e('Cannot display emergency notification',
          tag: 'Emergency', error: error, stackTrace: stack);
      if (rethrowOnError) rethrow;
    }
  }
}
