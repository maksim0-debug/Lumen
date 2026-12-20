import 'dart:async';
import 'dart:io';
import 'android_outage_notifications.dart';

import 'package:flutter/foundation.dart';

import '../models/address_models.dart';
import '../models/dtek_region.dart';
import 'address_storage_service.dart';
import 'app_logger.dart';
import 'dtek_address_service.dart';
import 'dtek_house_parser.dart';
import 'notification_service.dart';
import 'preferences_helper.dart';
import 'schedule_clock.dart';

/// Evaluates house-level outage transitions and dispatches deduplicated OS
/// notifications including DTEK's estimated restoration time.
class AddressOutageNotificationService {
  static final AddressOutageNotificationService _instance =
      AddressOutageNotificationService._internal();
  factory AddressOutageNotificationService() => _instance;

  AddressOutageNotificationService._internal()
      : _storage = AddressStorageService(),
        _addressService = null,
        _show = null,
        _isGloballyEnabled = _defaultGlobalEnabled,
        _now = ScheduleClock.now;

  @visibleForTesting
  AddressOutageNotificationService.forTesting({
    required AddressStorageService storage,
    required DtekAddressService addressService,
    Future<void> Function({
      required int id,
      required String title,
      required String body,
    })? show,
    Future<bool> Function()? isGloballyEnabled,
    DateTime Function()? now,
  })  : _storage = storage,
        _addressService = addressService,
        _show = show,
        _isGloballyEnabled = isGloballyEnabled ?? _defaultGlobalEnabled,
        _now = now ?? ScheduleClock.now;

  /// Dedicated notification ID range isolated from schedule reminders (0..1199999)
  /// and group immediate notifications (9000000..9000013).
  static const int houseNotificationBaseId = 9100000;
  static const int kemHouseNotificationBaseId = 19200000;

  final AddressStorageService _storage;
  final DtekAddressService? _addressService;
  final Future<void> Function({
    required int id,
    required String title,
    required String body,
  })? _show;
  final Future<bool> Function() _isGloballyEnabled;
  final DateTime Function() _now;

  static Future<bool> _defaultGlobalEnabled() async {
    try {
      final prefs = await PreferencesHelper.getSafeInstance();
      await prefs.reload();
      return prefs.getBool(AddressStorageService.notifyHouseOutagesPrefKey) ??
          true;
    } catch (_) {
      return true;
    }
  }

  static Future<void> _defaultShowNotification({
    required int id,
    required String title,
    required String body,
  }) =>
      NotificationService().showImmediate(
        title,
        body,
        notificationId: id,
        rethrowOnError: true,
      );

  static int notificationIdForAddress(String addressId,
      {DtekRegion region = DtekRegion.krem}) {
    var hash = 0x811c9dc5;
    for (final unit in addressId.codeUnits) {
      hash ^= unit;
      hash = (hash * 0x01000193) & 0x7fffffff;
    }
    final base = region == DtekRegion.kem
        ? kemHouseNotificationBaseId
        : houseNotificationBaseId;
    return base + (hash % 50000);
  }

  /// Checks all saved addresses with `notifyOutages == true` (deduplicating street
  /// requests) and dispatches any new local outage or restoration notifications.
  Future<Map<String, HouseOutageStatus>> checkAllMonitoredAddresses({
    bool forceRefresh = false,
  }) async {
    final addresses = await _storage.getAllAddresses();
    final monitored = addresses.where((a) => a.notifyOutages).toList();
    if (monitored.isEmpty) return const {};
    return refreshAddresses(monitored, forceRefresh: forceRefresh);
  }

  /// Refreshes a list of [addresses], batching by unique `(city, street)` pair,
  /// updating persisted house status & queues, and evaluating alert transitions.
  Future<Map<String, HouseOutageStatus>> refreshAddresses(
    List<SavedAddress> addresses, {
    bool forceRefresh = false,
  }) async {
    if (addresses.isEmpty) return const {};

    final byStreet = <String, List<SavedAddress>>{};
    for (final address in addresses) {
      final key =
          '${address.region.id}|${address.city.trim().toLowerCase()}|${address.street.trim().toLowerCase()}';
      byStreet.putIfAbsent(key, () => []).add(address);
    }

    final results = <String, HouseOutageStatus>{};
    for (final group in byStreet.values) {
      final sample = group.first;
      try {
        final service =
            _addressService ?? DtekAddressService.forRegion(sample.region);
        final streetMap = await service.fetchHousesForStreet(
          city: sample.city,
          street: sample.street,
          forceRefresh: forceRefresh,
        );
        for (final address in group) {
          final status =
              DtekHouseParser.findHouseInStreetMap(streetMap, address.house);
          if (status == null) continue;
          results[address.id] = status;
          await observeAndNotify(address, status);
        }
      } catch (error) {
        AppLogger.w(
          'Cannot refresh house outage status for ${sample.city}, ${sample.street}',
          tag: 'HouseMonitor',
          error: error.runtimeType,
        );
      }
    }
    return results;
  }

  /// Persists [current] status for [address], updates queues if changed, and
  /// sends a deduplicated OS notification if a meaningful transition occurred.
  Future<bool> observeAndNotify(
    SavedAddress address,
    HouseOutageStatus current,
  ) async {
    final previous = await _storage.saveOutageStatus(address.id, current);
    if (current.groups.isNotEmpty) {
      await _storage.updateGroupsFromStatus(address.id, current.groups);
    }

    if (Platform.isAndroid &&
        _show == null &&
        current.isFreshAt(_now().millisecondsSinceEpoch)) {
      final qualifiedGroups = (current.groups.isEmpty
              ? address.groups
              : current.groups)
          .map((g) => qualifyGroup(address.region, g))
          .toList();
      await AndroidOutageNotifications.addressScope(address.id,
          region: address.region,
          observed: current.fetchedAt,
          until: current.kind.suspendsSchedule && address.notifyOutages
              ? current.fetchedAt + HouseOutageStatus.freshness.inMilliseconds
              : null,
          label: address.displayTitle,
          groups: qualifiedGroups);
    }

    if (!address.notifyOutages || !await _isGloballyEnabled()) {
      return false;
    }

    final notifState = await _storage.readNotificationState(address.id);
    final lastNotifiedKind = HouseOutageKind.fromName(notifState?.lastKind);
    final lastNotifiedFingerprint = notifState?.lastFingerprint ?? '';
    final lastNotifiedEndDate = notifState?.lastEndDate ?? '';

    final payload = _buildNotificationPayload(
      address: address,
      current: current,
      previous: previous,
      lastNotifiedKind: lastNotifiedKind,
      lastNotifiedFingerprint: lastNotifiedFingerprint,
      lastNotifiedEndDate: lastNotifiedEndDate,
    );

    if (payload == null) {
      if (Platform.isAndroid &&
          _show == null &&
          current.kind.isAlertWorthy &&
          current.outageFingerprint == lastNotifiedFingerprint &&
          current.fetchedAt > 0) {
        await AndroidOutageNotifications.extendVisible(
            notificationIdForAddress(address.id, region: address.region),
            AndroidOutageNotifications.houseTag(address.id,
                region: address.region),
            current.fetchedAt + HouseOutageStatus.freshness.inMilliseconds,
            fingerprint: current.outageFingerprint);
      }
      // Quietly establish initial powerOn/stabilization baseline so future outages alert cleanly.
      if (lastNotifiedFingerprint.isEmpty && !current.kind.isAlertWorthy) {
        await _storage.recordNotificationBaseline(address.id, current);
      }
      return false;
    }

    final claimed = await _storage.claimNotificationLease(
      addressId: address.id,
      fingerprint: current.outageFingerprint,
    );
    if (!claimed) return false;

    var delivered = false;
    try {
      if (Platform.isAndroid && _show == null) {
        await NotificationService().prepareAndroidCards();
        final saved = await _storage.getAddressById(address.id);
        final latest = await _storage.readOutageStatus(address.id);
        if (saved?.notifyOutages != true || latest?.outageFingerprint != current.outageFingerprint) {
          return false;
        }
        await AndroidOutageNotifications.info(
            kind: 'house',
            id: notificationIdForAddress(address.id, region: address.region),
            tag: AndroidOutageNotifications.houseTag(address.id,
                region: address.region),
            region: address.region.id,
            title: payload.title,
            body: payload.body,
            version: current.fetchedAt,
            fingerprint: current.outageFingerprint,
            limit: current.kind.isAlertWorthy && current.fetchedAt > 0
                ? current.fetchedAt + HouseOutageStatus.freshness.inMilliseconds
                : null);
      } else {
        await (_show ?? _defaultShowNotification)(
          id: notificationIdForAddress(address.id, region: address.region),
          title: payload.title,
          body: payload.body,
        ).timeout(const Duration(seconds: 10));
      }
      delivered = true;
      return true;
    } catch (error, stack) {
      AppLogger.e(
        'Cannot display house outage notification for ${address.displayTitle}',
        tag: 'HouseMonitor',
        error: error,
        stackTrace: stack,
      );
      return false;
    } finally {
      await _storage.completeNotificationLease(
        addressId: address.id,
        delivered: delivered,
        status: current,
      );
    }
  }

  ({String title, String body})? _buildNotificationPayload({
    required SavedAddress address,
    required HouseOutageStatus current,
    required HouseOutageStatus? previous,
    required HouseOutageKind lastNotifiedKind,
    required String lastNotifiedFingerprint,
    required String lastNotifiedEndDate,
  }) {
    if (current.outageFingerprint == lastNotifiedFingerprint) {
      return null;
    }

    final now = _now();
    final restorationShort = current.formatRestorationShort(now);
    final remaining = current.formatRemainingUntilRestoration(now);
    final restorationPhrase = restorationShort != null
        ? 'Орієнтовне відновлення: $restorationShort${remaining != null ? ' ($remaining)' : ''}.'
        : 'Орієнтовний час відновлення наразі не вказано.';

    // Case 1: Alert-worthy outage is active (emergency repair, unscheduled emergency, or planned repair).
    if (current.kind.isAlertWorthy) {
      // Subcase 1a: Same ongoing outage, only the estimated restoration time changed.
      final sameEventUpdatedEta = lastNotifiedKind == current.kind &&
          previous != null &&
          previous.outageEventKey == current.outageEventKey &&
          lastNotifiedEndDate.isNotEmpty &&
          current.endDate.trim().isNotEmpty &&
          lastNotifiedEndDate != current.endDate.trim();

      if (sameEventUpdatedEta) {
        final prevDt = HouseOutageStatus.parseDtekDateTime(lastNotifiedEndDate);
        final prevShort = prevDt != null
            ? '${prevDt.hour.toString().padLeft(2, '0')}:${prevDt.minute.toString().padLeft(2, '0')}'
            : lastNotifiedEndDate;
        return (
          title: 'Оновлено час відновлення — ${address.displayTitle}',
          body:
              '${current.reasonLabel}. Новий час: ${restorationShort ?? current.endDate} (було до $prevShort).',
        );
      }

      // Subcase 1b: Newly detected emergency / repair / planned outage for this house.
      final titlePrefix = switch (current.kind) {
        HouseOutageKind.emergencyUnscheduled => 'Екстрені відключення',
        HouseOutageKind.emergencyRepair => 'Аварійні роботи',
        HouseOutageKind.plannedRepair => 'Планові роботи',
        _ => 'Відключення за адресою',
      };
      final scheduleNote = current.kind.suspendsSchedule
          ? ' Графіки погодинних відключень не діють.'
          : '';
      return (
        title: '$titlePrefix — ${address.displayTitle}',
        body: '${current.reasonLabel}. $restorationPhrase$scheduleNote',
      );
    }

    // Case 2: Previously notified alert-worthy outage ended -> house returned to powerOn.
    if (current.kind == HouseOutageKind.powerOn &&
        lastNotifiedKind.isAlertWorthy) {
      final endedLabel = lastNotifiedKind == HouseOutageKind.plannedRepair
          ? 'Планові роботи завершено'
          : 'Аварійне відключення завершено';
      return (
        title: '$endedLabel — ${address.displayTitle}',
        body:
            'За даними ДТЕК відключень за адресою ${address.shortAddress} більше не зафіксовано.',
      );
    }

    return null;
  }
}
