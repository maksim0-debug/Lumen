import 'dart:io';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' show join;
import '../models/address_models.dart';
import '../models/dtek_region.dart';
import 'address_storage_service.dart';
import 'app_logger.dart';

class PreferencesHelper {
  static const hideUnchangedScheduleVersionsKey =
      'hide_unchanged_schedule_versions';
  static const hideHouseStatusCardKey = 'hide_house_status_card';
  static const alwaysShowHouseStatusCardKey = 'always_show_house_status_card';
  static const hideEmergencyAlertBannerKey = 'hide_emergency_alert_banner';

  static Future<bool> readHideUnchangedScheduleVersions() async {
    final prefs = await getSafeInstance();
    return prefs.getBool(hideUnchangedScheduleVersionsKey) ?? true;
  }

  static Future<void> writeHideUnchangedScheduleVersions(bool value) async {
    final prefs = await getSafeInstance();
    try {
      if (!await prefs.setBool(hideUnchangedScheduleVersionsKey, value)) {
        throw StateError('Cannot persist schedule version preference');
      }
    } catch (error) {
      // Legacy SharedPreferences updates its cache before the platform write.
      try {
        await prefs.reload();
      } catch (reloadError) {
        AppLogger.w('Cannot reload preferences after failed write',
            tag: 'ScheduleVersions',
            error: reloadError,
            persistToHistory: false);
      }
      rethrow;
    }
  }

  /// Отримати список активних груп сповіщень з безпечним значенням за замовчуванням.
  /// Preserves legacy KREM bare keys (`'GPV2.1'`) and accepts qualified KEM keys (`'kem:GPV18.1'`).
  static List<String> getActiveNotificationGroups(SharedPreferences prefs) {
    final groups = (prefs.getStringList('notification_groups') ?? [])
        .map((g) => g.trim())
        .where((g) => g.isNotEmpty)
        .toList();
    if (groups.isNotEmpty) return groups;
    final selected = prefs.getString('selected_group')?.trim();
    if (selected != null && selected.isNotEmpty) {
      final explicitRegion =
          DtekRegion.tryParse(prefs.getString('selected_region'));
      if (explicitRegion != null) {
        return [qualifyGroup(explicitRegion, selected)];
      }
      return [selected];
    }
    return const ['GPV2.1'];
  }

  /// Returns the set of [DtekRegion]s actively tracked by the user.
  ///
  /// For Oblast-only users this returns `{DtekRegion.krem}` so background/sync
  /// loops incur zero network or battery overhead for Kyiv city.
  static Set<DtekRegion> getActiveRegions(
    SharedPreferences prefs, {
    Iterable<SavedAddress> savedAddresses = const [],
    String? currentGroup,
  }) {
    final regions = <DtekRegion>{};
    for (final group in getActiveNotificationGroups(prefs)) {
      regions.add(parseQualifiedGroup(group).region);
    }
    for (final address in savedAddresses) {
      regions.add(address.region);
    }
    final explicitRegion =
        DtekRegion.tryParse(prefs.getString('selected_region'));
    if (explicitRegion != null) {
      regions.add(explicitRegion);
    }
    final selectedGroup = prefs.getString('selected_group')?.trim();
    if (selectedGroup != null && selectedGroup.isNotEmpty) {
      regions.add(parseQualifiedGroup(selectedGroup).region);
    }
    if (currentGroup != null && currentGroup.trim().isNotEmpty) {
      regions.add(parseQualifiedGroup(currentGroup).region);
    }
    if (regions.isEmpty) {
      regions.add(DtekRegion.krem);
    }
    return regions;
  }

  /// Convenience async resolver combining preferences and saved SQLite addresses.
  static Future<Set<DtekRegion>> resolveActiveRegions({
    SharedPreferences? prefs,
    Iterable<SavedAddress>? savedAddresses,
    String? currentGroup,
  }) async {
    final resolvedPrefs = prefs ?? await getSafeInstance();
    var addresses = savedAddresses;
    if (addresses == null) {
      try {
        addresses = await AddressStorageService().getAllAddresses();
      } catch (error) {
        AppLogger.w('Cannot read saved addresses for active regions',
            tag: 'PreferencesHelper', error: error, persistToHistory: false);
        addresses = const [];
      }
    }
    return getActiveRegions(
      resolvedPrefs,
      savedAddresses: addresses,
      currentGroup: currentGroup,
    );
  }

  /// Otrimaty ekzemplyar SharedPreferences bezpechno.
  /// Yakshcho fayl poshkodzhenyi (FormatException), vin bude vydalenyj,
  /// i povernetsya novyj chystyj ekzemplyar.
  static Future<SharedPreferences> getSafeInstance() async {
    try {
      return await SharedPreferences.getInstance();
    } catch (e) {
      AppLogger.w(
        "Error loading SharedPreferences: $e",
        tag: 'PreferencesHelper',
      );
      if (e.toString().contains("FormatException") ||
          e.toString().contains("Unexpected character")) {
        AppLogger.w(
          "Detected corruption. Attempting to repair...",
          tag: 'PreferencesHelper',
        );
        await _deletePreferencesFile();

        // Try again after deletion
        try {
          return await SharedPreferences.getInstance();
        } catch (e2) {
          AppLogger.e(
            "Failed to recover SharedPreferences",
            tag: 'PreferencesHelper',
            error: e2,
            persistToHistory: false,
          );
          // Rethrow or return a mock/empty if feasible?
          // For now, rethrow because app might depend on it.
          rethrow;
        }
      }
      rethrow;
    }
  }

  static Future<void> _deletePreferencesFile() async {
    try {
      if (Platform.isWindows || Platform.isLinux) {
        final supportDir = await getApplicationSupportDirectory();
        final prefsFile =
            File(join(supportDir.path, 'shared_preferences.json'));

        if (await prefsFile.exists()) {
          await prefsFile.delete();
          AppLogger.i(
            "Deleted corrupted preferences file at: ${prefsFile.path}",
            tag: 'PreferencesHelper',
          );
        } else {
          AppLogger.w(
            "Preferences file not found at: ${prefsFile.path}",
            tag: 'PreferencesHelper',
          );
        }
      } else if (Platform.isAndroid) {
        AppLogger.w(
          "Cannot auto-delete prefs file on Android safely without access.",
          tag: 'PreferencesHelper',
        );
      }
    } catch (e) {
      AppLogger.e(
        "Failed to delete corrupted file",
        tag: 'PreferencesHelper',
        error: e,
        persistToHistory: false,
      );
    }
  }
}
