import 'dart:io';
import 'android_outage_notifications.dart';
import '../models/address_models.dart';
import '../models/dtek_region.dart';
import '../models/emergency_status.dart';
import 'address_storage_service.dart';
import 'app_logger.dart';
import 'emergency_relevance_evaluator.dart';
import 'emergency_status_service.dart';
import 'notification_service.dart';
import 'preferences_helper.dart';

class EmergencyNotificationService {
  final EmergencyStatusService statusService;
  final AddressStorageService? addressStorage;
  final DtekRegion region;
  final Future<void> Function(bool active)? _show;
  final Future<void> Function(EmergencyNotificationDecision decision)?
      _showDecision;
  final Future<bool> Function() _enabled;
  final Future<List<SavedAddress>> Function()? _loadAddresses;
  final Future<SavedAddress?> Function()? _loadActiveAddress;

  EmergencyNotificationService({
    EmergencyStatusService? statusService,
    this.addressStorage,
    this.region = DtekRegion.krem,
    Future<void> Function(bool)? show,
    Future<void> Function(EmergencyNotificationDecision)? showDecision,
    Future<bool> Function()? enabled,
    Future<List<SavedAddress>> Function()? loadAddresses,
    Future<SavedAddress?> Function()? loadActiveAddress,
  })  : statusService = statusService ?? EmergencyStatusService(),
        _show = show,
        _showDecision = showDecision,
        _enabled = enabled ?? _notificationsEnabled,
        _loadAddresses = loadAddresses,
        _loadActiveAddress = loadActiveAddress;

  static Future<bool> _notificationsEnabled() async {
    final prefs = await PreferencesHelper.getSafeInstance();
    // The background isolate may have an older preferences cache.
    await prefs.reload();
    return prefs.getBool('notify_emergency_outages') ?? true;
  }

  Future<({List<SavedAddress> saved, SavedAddress? active})>
      _readUserAddresses() async {
    try {
      if (_loadAddresses != null) {
        final saved = await _loadAddresses!();
        final active =
            _loadActiveAddress != null ? await _loadActiveAddress!() : null;
        return (saved: saved, active: active);
      }
      final storage = addressStorage ?? AddressStorageService();
      final saved = await storage.getAllAddresses();
      final activeId = await storage.getActiveAddressId();
      SavedAddress? active;
      if (activeId != null) {
        for (final item in saved) {
          if (item.id == activeId) {
            active = item;
            break;
          }
        }
      }
      return (saved: saved, active: active);
    } catch (_) {
      // Fail-open when address storage is unavailable (e.g. isolated tests
      // or before DB bootstrap): behave like a queue-only user.
      return (saved: const <SavedAddress>[], active: null);
    }
  }

  static Future<void> _showNotification(
    EmergencyStatus status,
    EmergencyNotificationDecision decision,
  ) async {
    final targetRegion = status.region;
    final activeForUser = decision.isActiveForUser;
    final notificationId =
        NotificationService.emergencyNotificationIdFor(targetRegion);
    if (Platform.isAndroid) {
      await NotificationService().prepareAndroidCards();
      return AndroidOutageNotifications.info(
        kind: 'emergency',
        id: notificationId,
        tag: AndroidOutageNotifications.emergencyTagFor(targetRegion),
        region: targetRegion.id,
        title: decision.title,
        body: decision.body,
        version: status.changedAt,
        activeEmergency: activeForUser,
        limit: activeForUser
            ? status.observedAt + EmergencyStatus.freshness.inMilliseconds
            : null,
      );
    }
    return NotificationService().showImmediate(
      decision.title,
      decision.body,
      notificationId: notificationId,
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
    final previous = await statusService.read(region: push.region);
    final status = await statusService.observe(push.observation);
    if (notify &&
        status.active == push.observation.active &&
        status.seenAt == push.observation.observedAt) {
      await _notifyStatusInternal(status, previousStatus: previous);
    }
    return true;
  }

  Future<void> notifyLatest({
    bool rethrowOnError = false,
    DtekRegion? region,
  }) async =>
      notifyStatus(
        await statusService.read(region: region ?? this.region),
        rethrowOnError: rethrowOnError,
      );

  Future<void> notifyStatus(
    EmergencyStatus status, {
    bool rethrowOnError = false,
  }) =>
      _notifyStatusInternal(status, rethrowOnError: rethrowOnError);

  Future<void> _notifyStatusInternal(
    EmergencyStatus status, {
    bool rethrowOnError = false,
    EmergencyStatus? previousStatus,
  }) async {
    try {
      if (status.active == null ||
          !status.isFreshAt(DateTime.now().millisecondsSinceEpoch) ||
          !await _enabled()) {
        return;
      }
      final addresses = await _readUserAddresses();
      final decision = EmergencyRelevanceEvaluator.evaluateForNotification(
        status: status,
        savedAddresses: addresses.saved,
        activeAddress: addresses.active,
        previousStatus: previousStatus,
      );
      if (!decision.shouldNotify) {
        return;
      }
      await statusService.deliverNotification(
        status,
        () =>
            _showDecision?.call(decision) ??
            _show?.call(decision.isActiveForUser) ??
            _showNotification(status, decision),
      );
      if (Platform.isAndroid && decision.isActiveForUser) {
        final targetRegion = status.region;
        await AndroidOutageNotifications.extendVisible(
          NotificationService.emergencyNotificationIdFor(targetRegion),
          AndroidOutageNotifications.emergencyTagFor(targetRegion),
          status.observedAt + EmergencyStatus.freshness.inMilliseconds,
          version: status.changedAt,
        );
      }
      final latest = await statusService.read(region: status.region);
      if (latest.changedAt > status.changedAt) {
        await _notifyStatusInternal(
          latest,
          rethrowOnError: rethrowOnError,
          previousStatus: status,
        );
      }
    } catch (error, stack) {
      AppLogger.e('Cannot display emergency notification',
          tag: 'Emergency', error: error, stackTrace: stack);
      if (rethrowOnError) rethrow;
    }
  }
}
