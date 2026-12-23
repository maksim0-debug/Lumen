import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../models/address_models.dart';
import '../models/dtek_region.dart';
import '../models/kyiv_oblast_raion.dart';
import 'app_logger.dart';
import 'history_service.dart';
import 'preferences_helper.dart';

/// Resolved city pre-selection and quick-access list for the Add Address wizard.
@immutable
class AddressCityDefaults {
  final String? initialCity;
  final DtekRegion? initialRegion;
  final List<String> recentCities;
  final List<({DtekRegion region, String city})> recentEntries;
  final bool hasSavedCities;

  const AddressCityDefaults({
    this.initialCity,
    this.initialRegion,
    this.recentCities = const [],
    this.recentEntries = const [],
    this.hasSavedCities = false,
  });
}

/// Persists user-saved addresses and their latest observed DTEK house outage state in SQLite.
class AddressStorageService {
  static final AddressStorageService _instance = AddressStorageService._();
  factory AddressStorageService() => _instance;

  AddressStorageService._()
      : _database = (() => HistoryService().database),
        _now = (() => DateTime.now().millisecondsSinceEpoch);

  @visibleForTesting
  AddressStorageService.forTesting(
    Future<Database> Function() database, {
    int Function()? now,
  })  : _database = database,
        _now = now ?? (() => DateTime.now().millisecondsSinceEpoch);

  static const String activeAddressPrefKey = 'active_address_id';
  static const String lastSelectedCityPrefKey = 'last_selected_city';
  static const String notifyHouseOutagesPrefKey = 'notify_house_outages';

  final Future<Database> Function() _database;
  final int Function() _now;
  final _schemaInitializations = Expando<Future<void>>();

  final _addressesController =
      StreamController<List<SavedAddress>>.broadcast();
  final _statusesController =
      StreamController<Map<String, HouseOutageStatus>>.broadcast();

  Stream<List<SavedAddress>> get addressesStream =>
      _addressesController.stream;
  Stream<Map<String, HouseOutageStatus>> get statusesStream =>
      _statusesController.stream;

  static Future<void> createSchema(DatabaseExecutor db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS saved_addresses (
        id TEXT PRIMARY KEY,
        region TEXT NOT NULL DEFAULT 'krem',
        city TEXT NOT NULL,
        street TEXT NOT NULL DEFAULT '',
        house TEXT NOT NULL DEFAULT '',
        label TEXT NOT NULL DEFAULT '',
        groups_json TEXT NOT NULL DEFAULT '[]',
        preferred_group TEXT NOT NULL DEFAULT 'GPV2.1',
        is_favorite INTEGER NOT NULL DEFAULT 0,
        notify_outages INTEGER NOT NULL DEFAULT 1,
        sort_order INTEGER NOT NULL DEFAULT 0,
        created_at INTEGER NOT NULL DEFAULT 0,
        raion_override TEXT
      )
    ''');
    // Additive migration: legacy rows (even city='м. Київ') stay strictly 'krem'.
    final columns = (await db.rawQuery('PRAGMA table_info(saved_addresses)'))
        .map((column) => column['name'])
        .toSet();
    if (!columns.contains('region')) {
      await db.execute(
        "ALTER TABLE saved_addresses ADD COLUMN region TEXT NOT NULL DEFAULT 'krem'",
      );
    }
    if (!columns.contains('raion_override')) {
      await db.execute(
        'ALTER TABLE saved_addresses ADD COLUMN raion_override TEXT',
      );
    }
    await db.execute('''
      CREATE TABLE IF NOT EXISTS address_outage_state (
        address_id TEXT PRIMARY KEY,
        payload TEXT NOT NULL,
        last_notified_kind TEXT NOT NULL DEFAULT '',
        last_notified_fingerprint TEXT NOT NULL DEFAULT '',
        last_notified_end_date TEXT NOT NULL DEFAULT '',
        last_notified_at INTEGER NOT NULL DEFAULT 0,
        claim_until INTEGER NOT NULL DEFAULT 0
      )
    ''');
  }

  Future<Database> _open() async {
    final db = await _database();
    final init = _schemaInitializations[db] ??= createSchema(db);
    try {
      await init;
    } catch (_) {
      if (identical(_schemaInitializations[db], init)) {
        _schemaInitializations[db] = null;
      }
      rethrow;
    }
    return db;
  }

  Future<List<SavedAddress>> getAllAddresses() async {
    final db = await _open();
    final rows = await db.query(
      'saved_addresses',
      orderBy: 'is_favorite DESC, sort_order ASC, created_at ASC',
    );
    final result = <SavedAddress>[];
    for (final row in rows) {
      try {
        result.add(SavedAddress.fromDbRow(row));
      } catch (error) {
        AppLogger.w('Skipping malformed saved_addresses row',
            tag: 'AddressStorage', error: error);
      }
    }
    return List.unmodifiable(result);
  }

  Future<SavedAddress?> getAddressById(String id) async {
    final db = await _open();
    final rows = await db.query(
      'saved_addresses',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    try {
      return SavedAddress.fromDbRow(rows.single);
    } catch (_) {
      return null;
    }
  }

  /// Returns distinct regions present across all persisted saved addresses.
  Future<Set<DtekRegion>> getActiveRegions() async {
    final db = await _open();
    final rows = await db.rawQuery('SELECT DISTINCT region FROM saved_addresses');
    return {
      for (final row in rows) DtekRegion.fromId(row['region'] as String?),
    };
  }

  /// Saves a new or updated address. If an address with the same physical
  /// `(region, city, street, house)` already exists, updates it in place instead of duplicating.
  Future<SavedAddress> saveAddress(SavedAddress address) async {
    final db = await _open();
    final saved = await db.transaction<SavedAddress>((txn) async {
      final existingRows = await txn.query('saved_addresses');
      SavedAddress? duplicate;
      for (final row in existingRows) {
        try {
          final parsed = SavedAddress.fromDbRow(row);
          if (parsed.id == address.id ||
              parsed.addressKey == address.addressKey) {
            duplicate = parsed;
            break;
          }
        } catch (_) {}
      }

      final isFirst = existingRows.isEmpty;
      final effectiveFavorite = address.isFavorite || isFirst;

      if (effectiveFavorite) {
        await txn.update('saved_addresses', {'is_favorite': 0});
      }

      final effective = duplicate != null
          ? address.copyWith(
              id: duplicate.id,
              isFavorite: effectiveFavorite || duplicate.isFavorite,
              sortOrder: duplicate.sortOrder,
              createdAt:
                  duplicate.createdAt > 0 ? duplicate.createdAt : _now(),
            )
          : address.copyWith(
              isFavorite: effectiveFavorite,
              sortOrder: existingRows.length,
              createdAt: address.createdAt > 0 ? address.createdAt : _now(),
            );

      await txn.insert(
        'saved_addresses',
        effective.toDbRow(includeRegion: true, includeRaionOverride: true),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      return effective;
    });

    if (saved.city.trim().isNotEmpty) {
      await setLastSelectedCity(saved.city);
    }
    await _emitAddresses();
    return saved;
  }

  Future<void> deleteAddress(String id) async {
    final db = await _open();
    await db.transaction((txn) async {
      await txn.delete('saved_addresses', where: 'id = ?', whereArgs: [id]);
      await txn.delete('address_outage_state',
          where: 'address_id = ?', whereArgs: [id]);
      final remaining = await txn.query(
        'saved_addresses',
        orderBy: 'is_favorite DESC, sort_order ASC, created_at ASC',
      );
      if (remaining.isNotEmpty &&
          remaining.every((r) => (r['is_favorite'] as int? ?? 0) == 0)) {
        await txn.update(
          'saved_addresses',
          {'is_favorite': 1},
          where: 'id = ?',
          whereArgs: [remaining.first['id']],
        );
      }
    });

    try {
      final prefs = await PreferencesHelper.getSafeInstance();
      if (prefs.getString(activeAddressPrefKey) == id) {
        final next = await getAllAddresses();
        if (next.isNotEmpty) {
          await prefs.setString(activeAddressPrefKey, next.first.id);
        } else {
          await prefs.remove(activeAddressPrefKey);
        }
      }
    } catch (error) {
      AppLogger.w('Cannot reconcile active_address_id after delete',
          tag: 'AddressStorage', error: error);
    }

    await _emitAddresses();
    await _emitStatuses();
  }

  Future<void> setFavorite(String id) async {
    final db = await _open();
    await db.transaction((txn) async {
      await txn.update('saved_addresses', {'is_favorite': 0});
      await txn.update(
        'saved_addresses',
        {'is_favorite': 1},
        where: 'id = ?',
        whereArgs: [id],
      );
    });
    await _emitAddresses();
  }

  Future<void> setNotifyOutages(String id, bool enabled) async {
    final db = await _open();
    await db.update(
      'saved_addresses',
      {'notify_outages': enabled ? 1 : 0},
      where: 'id = ?',
      whereArgs: [id],
    );
    await _emitAddresses();
  }

  Future<void> updateLabel(String id, String label) async {
    final db = await _open();
    await db.update(
      'saved_addresses',
      {'label': label.trim()},
      where: 'id = ?',
      whereArgs: [id],
    );
    await _emitAddresses();
  }

  Future<void> updateRaionOverride(String id, KyivOblastRaion? raion) async {
    final db = await _open();
    await db.update(
      'saved_addresses',
      {'raion_override': raion?.id},
      where: 'id = ?',
      whereArgs: [id],
    );
    await _emitAddresses();
  }

  Future<void> updatePreferredGroup(String id, String group) async {
    final db = await _open();
    await db.update(
      'saved_addresses',
      {'preferred_group': group},
      where: 'id = ?',
      whereArgs: [id],
    );
    await _emitAddresses();
  }

  /// Synchronizes an address's stored group list if DTEK reassigned its queue(s).
  Future<SavedAddress?> updateGroupsFromStatus(
    String id,
    List<String> freshGroups,
  ) async {
    if (freshGroups.isEmpty) return getAddressById(id);
    final existing = await getAddressById(id);
    if (existing == null) return null;
    if (listEquals(existing.groups, freshGroups) &&
        freshGroups.contains(existing.preferredGroup)) {
      return existing;
    }
    final nextPreferred = freshGroups.contains(existing.preferredGroup)
        ? existing.preferredGroup
        : freshGroups.first;
    final db = await _open();
    await db.update(
      'saved_addresses',
      {
        'groups_json': jsonEncode(freshGroups),
        'preferred_group': nextPreferred,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
    await _emitAddresses();
    return existing.copyWith(
      groups: List.unmodifiable(freshGroups),
      preferredGroup: nextPreferred,
    );
  }

  Future<String?> getActiveAddressId() async {
    try {
      final prefs = await PreferencesHelper.getSafeInstance();
      final value = prefs.getString(activeAddressPrefKey);
      if (value == null || value.isEmpty) return null;
      return value;
    } catch (_) {
      return null;
    }
  }

  Future<void> setActiveAddressId(String? id) async {
    try {
      final prefs = await PreferencesHelper.getSafeInstance();
      if (id == null || id.isEmpty) {
        await prefs.remove(activeAddressPrefKey);
      } else {
        await prefs.setString(activeAddressPrefKey, id);
      }
    } catch (error) {
      AppLogger.w('Cannot save active_address_id',
          tag: 'AddressStorage', error: error);
    }
  }

  Future<SavedAddress?> getActiveAddress() async {
    final id = await getActiveAddressId();
    if (id == null) return null;
    return getAddressById(id);
  }

  Future<String?> getLastSelectedCity() async {
    try {
      final prefs = await PreferencesHelper.getSafeInstance();
      final value = prefs.getString(lastSelectedCityPrefKey)?.trim();
      if (value == null || value.isEmpty) return null;
      return value;
    } catch (_) {
      return null;
    }
  }

  Future<void> setLastSelectedCity(String? city) async {
    try {
      final prefs = await PreferencesHelper.getSafeInstance();
      final trimmed = city?.trim();
      if (trimmed == null || trimmed.isEmpty) {
        await prefs.remove(lastSelectedCityPrefKey);
      } else {
        await prefs.setString(lastSelectedCityPrefKey, trimmed);
      }
    } catch (error) {
      AppLogger.w('Cannot save last_selected_city',
          tag: 'AddressStorage', error: error);
    }
  }

  /// Computes the default initial city and quick-access city chips from
  /// [savedAddresses], optional [activeAddress], and persisted [lastSelectedCity].
  ///
  /// - Exactly one unique saved city: auto-selects that city directly.
  /// - Two or more unique saved cities: opens the city picker with saved cities
  ///   pinned at the top (last-selected / active first).
  /// - No saved cities: falls back to [lastSelectedCity] when present.
  static AddressCityDefaults resolveCityDefaults({
    required Iterable<SavedAddress> savedAddresses,
    SavedAddress? activeAddress,
    String? lastSelectedCity,
    DtekRegion? lastSelectedRegion,
  }) {
    final seenCities = <String>{};
    final savedCities = <String>[];
    final seenEntries = <String>{};
    final savedEntries = <({DtekRegion region, String city})>[];

    void addCandidate(DtekRegion region, String? raw) {
      final trimmed = raw?.trim();
      if (trimmed == null || trimmed.isEmpty) return;
      final lower = trimmed.toLowerCase();
      if (seenCities.add(lower)) {
        savedCities.add(trimmed);
      }
      if (seenEntries.add('${region.id}|$lower')) {
        savedEntries.add((region: region, city: trimmed));
      }
    }

    if (activeAddress != null) {
      addCandidate(activeAddress.region, activeAddress.city);
    }
    for (final address in savedAddresses) {
      addCandidate(address.region, address.city);
    }

    final normalizedLast = lastSelectedCity?.trim();
    final hasLast = normalizedLast != null && normalizedLast.isNotEmpty;

    if (savedCities.isNotEmpty) {
      final orderedCities = List<String>.from(savedCities);
      final orderedEntries =
          List<({DtekRegion region, String city})>.from(savedEntries);
      if (hasLast) {
        final targetKey = normalizedLast.toLowerCase();
        final cityIndex =
            orderedCities.indexWhere((c) => c.toLowerCase() == targetKey);
        if (cityIndex > 0) {
          final match = orderedCities.removeAt(cityIndex);
          orderedCities.insert(0, match);
        }
        final entryIndex = orderedEntries.indexWhere((e) =>
            e.city.toLowerCase() == targetKey &&
            (lastSelectedRegion == null || e.region == lastSelectedRegion));
        if (entryIndex > 0) {
          final match = orderedEntries.removeAt(entryIndex);
          orderedEntries.insert(0, match);
        }
      }
      final singleEntry =
          orderedEntries.length == 1 ? orderedEntries.single : null;
      return AddressCityDefaults(
        initialCity: orderedCities.length == 1 ? orderedCities.single : null,
        initialRegion: singleEntry?.region,
        recentCities: List.unmodifiable(orderedCities),
        recentEntries: List.unmodifiable(orderedEntries),
        hasSavedCities: true,
      );
    }

    if (hasLast) {
      final fallbackRegion = lastSelectedRegion ?? DtekRegion.krem;
      return AddressCityDefaults(
        initialCity: normalizedLast,
        initialRegion: lastSelectedRegion,
        recentCities: List.unmodifiable([normalizedLast]),
        recentEntries:
            List.unmodifiable([(region: fallbackRegion, city: normalizedLast)]),
        hasSavedCities: false,
      );
    }

    return const AddressCityDefaults();
  }

  /// Persists the latest observed [HouseOutageStatus] for [addressId] and returns
  /// the previously stored status (if any) for transition detection.
  Future<HouseOutageStatus?> saveOutageStatus(
    String addressId,
    HouseOutageStatus status,
  ) async {
    final db = await _open();
    final previous = await db.transaction<HouseOutageStatus?>((txn) async {
      final rows = await txn.query(
        'address_outage_state',
        where: 'address_id = ?',
        whereArgs: [addressId],
      );
      HouseOutageStatus? prev;
      if (rows.isNotEmpty) {
        prev = _decodeStatus(rows.single['payload'] as String?);
        await txn.update(
          'address_outage_state',
          {'payload': jsonEncode(status.toJson())},
          where: 'address_id = ?',
          whereArgs: [addressId],
        );
      } else {
        await txn.insert('address_outage_state', {
          'address_id': addressId,
          'payload': jsonEncode(status.toJson()),
        });
      }
      return prev;
    });
    await _emitStatuses();
    return previous;
  }

  Future<HouseOutageStatus?> readOutageStatus(String addressId) async {
    final db = await _open();
    final rows = await db.query(
      'address_outage_state',
      where: 'address_id = ?',
      whereArgs: [addressId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return _decodeStatus(rows.single['payload'] as String?);
  }

  Future<Map<String, HouseOutageStatus>> readAllOutageStatuses() async {
    final db = await _open();
    final rows = await db.query('address_outage_state');
    final map = <String, HouseOutageStatus>{};
    for (final row in rows) {
      final id = row['address_id'] as String?;
      final status = _decodeStatus(row['payload'] as String?);
      if (id != null && status != null) {
        map[id] = status;
      }
    }
    return Map.unmodifiable(map);
  }

  /// Reads the notification state row for [addressId].
  Future<({
    String lastKind,
    String lastFingerprint,
    String lastEndDate,
    int lastNotifiedAt,
    int claimUntil,
  })?> readNotificationState(String addressId) async {
    final db = await _open();
    final rows = await db.query(
      'address_outage_state',
      where: 'address_id = ?',
      whereArgs: [addressId],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final row = rows.single;
    return (
      lastKind: row['last_notified_kind'] as String? ?? '',
      lastFingerprint: row['last_notified_fingerprint'] as String? ?? '',
      lastEndDate: row['last_notified_end_date'] as String? ?? '',
      lastNotifiedAt: row['last_notified_at'] as int? ?? 0,
      claimUntil: row['claim_until'] as int? ?? 0,
    );
  }

  /// Atomically claims a short notification lease for [addressId] if [fingerprint]
  /// has not yet been notified and no active lease holds it.
  Future<bool> claimNotificationLease({
    required String addressId,
    required String fingerprint,
    Duration leaseDuration = const Duration(seconds: 30),
  }) async {
    final db = await _open();
    final nowMs = _now();
    return db.transaction<bool>((txn) async {
      final rows = await txn.query(
        'address_outage_state',
        where: 'address_id = ?',
        whereArgs: [addressId],
        limit: 1,
      );
      if (rows.isEmpty) return false;
      final row = rows.single;
      if ((row['last_notified_fingerprint'] as String? ?? '') == fingerprint) {
        return false;
      }
      if ((row['claim_until'] as int? ?? 0) > nowMs) {
        return false;
      }
      await txn.update(
        'address_outage_state',
        {'claim_until': nowMs + leaseDuration.inMilliseconds},
        where: 'address_id = ?',
        whereArgs: [addressId],
      );
      return true;
    });
  }

  Future<void> completeNotificationLease({
    required String addressId,
    required bool delivered,
    required HouseOutageStatus status,
  }) async {
    final db = await _open();
    if (delivered) {
      await db.update(
        'address_outage_state',
        {
          'last_notified_kind': status.kind.name,
          'last_notified_fingerprint': status.outageFingerprint,
          'last_notified_end_date': status.endDate.trim(),
          'last_notified_at': _now(),
          'claim_until': 0,
        },
        where: 'address_id = ?',
        whereArgs: [addressId],
      );
    } else {
      await db.update(
        'address_outage_state',
        {'claim_until': 0},
        where: 'address_id = ?',
        whereArgs: [addressId],
      );
    }
  }

  /// Records the initial baseline state without sending a notification
  /// (e.g., right when an address is first added with powerOn).
  Future<void> recordNotificationBaseline(
    String addressId,
    HouseOutageStatus status,
  ) async {
    final db = await _open();
    await db.update(
      'address_outage_state',
      {
        'last_notified_kind': status.kind.name,
        'last_notified_fingerprint': status.outageFingerprint,
        'last_notified_end_date': status.endDate.trim(),
        'last_notified_at': _now(),
        'claim_until': 0,
      },
      where: 'address_id = ?',
      whereArgs: [addressId],
    );
  }

  static String generateAddressId(String city, String street, String house) {
    final raw = '${city.trim()}|${street.trim()}|${house.trim()}|'
        '${DateTime.now().microsecondsSinceEpoch}|$pid';
    final hash = raw.codeUnits.fold<int>(0x811c9dc5, (h, c) {
      h ^= c;
      return (h * 0x01000193) & 0x7fffffff;
    });
    return 'addr_${hash.toRadixString(16)}_${DateTime.now().millisecondsSinceEpoch.toRadixString(36)}';
  }

  HouseOutageStatus? _decodeStatus(String? payload) {
    if (payload == null || payload.isEmpty) return null;
    try {
      final decoded = jsonDecode(payload);
      if (decoded is! Map<String, dynamic>) return null;
      return HouseOutageStatus.fromJson(decoded);
    } catch (_) {
      return null;
    }
  }

  Future<void> _emitAddresses() async {
    if (_addressesController.isClosed) return;
    try {
      _addressesController.add(await getAllAddresses());
    } catch (_) {}
  }

  Future<void> _emitStatuses() async {
    if (_statusesController.isClosed) return;
    try {
      _statusesController.add(await readAllOutageStatuses());
    } catch (_) {}
  }
}
