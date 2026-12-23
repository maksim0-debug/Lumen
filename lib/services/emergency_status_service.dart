import 'dart:async';
import 'dart:convert';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import '../models/dtek_region.dart';
import '../models/emergency_status.dart';
import 'history_service.dart';
import 'app_logger.dart';

/// SQLite transactions serialize foreground/background writers across isolates.
/// No SharedPreferences cache is used for operational state.
/// State is partitioned strictly per [DtekRegion] so Kyiv and Oblast never collide.
class EmergencyStatusService {
  static final _instance = EmergencyStatusService._();
  factory EmergencyStatusService() => _instance;
  EmergencyStatusService._() : _database = (() => HistoryService().database);
  EmergencyStatusService.forTesting(Future<Database> Function() database)
      : _database = database;
  final Future<Database> Function() _database;
  final _schemaInitializations = Expando<Future<void>>();
  final _changes = StreamController<EmergencyStatus>.broadcast();
  Stream<EmergencyStatus> get changes => _changes.stream;
  final Map<DtekRegion, EmergencyStatus> _latestByRegion = {};

  EmergencyStatus _latestFor(DtekRegion region) =>
      _latestByRegion[region] ?? EmergencyStatus(region: region);

  Future<Database> _open() async {
    final database = await _database();
    // Cache per connection, not per service: backup import replaces the DB.
    // Concurrent callers await the same migration, and failures remain retryable.
    final initialization =
        _schemaInitializations[database] ??= _initializeSchema(database);
    try {
      await initialization;
    } catch (_) {
      if (identical(_schemaInitializations[database], initialization)) {
        _schemaInitializations[database] = null;
      }
      rethrow;
    }
    return database;
  }

  Future<void> _initializeSchema(Database database) =>
      database.transaction((transaction) async {
        await ensureSchema(transaction);
      });

  static Future<void> ensureSchema(DatabaseExecutor executor) async {
    final table = await executor.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' AND name='emergency_status'");
    if (table.isEmpty) {
      await executor.execute('CREATE TABLE IF NOT EXISTS emergency_status ('
          'region TEXT PRIMARY KEY, payload TEXT NOT NULL, '
          'notified_at INTEGER NOT NULL DEFAULT 0, '
          'claim_version INTEGER NOT NULL DEFAULT 0, '
          'claim_until INTEGER NOT NULL DEFAULT 0)');
      return;
    }
    final columns =
        (await executor.rawQuery('PRAGMA table_info(emergency_status)'))
            .map((column) => column['name'])
            .toSet();
    if (!columns.contains('region')) {
      final hasClaimVersion = columns.contains('claim_version');
      final hasClaimUntil = columns.contains('claim_until');
      await executor.execute('CREATE TABLE emergency_status_new ('
          'region TEXT PRIMARY KEY, payload TEXT NOT NULL, '
          'notified_at INTEGER NOT NULL DEFAULT 0, '
          'claim_version INTEGER NOT NULL DEFAULT 0, '
          'claim_until INTEGER NOT NULL DEFAULT 0)');
      await executor.execute('INSERT OR REPLACE INTO emergency_status_new '
          '(region, payload, notified_at, claim_version, claim_until) '
          "SELECT 'krem', payload, notified_at, "
          '${hasClaimVersion ? 'claim_version' : '0'}, '
          '${hasClaimUntil ? 'claim_until' : '0'} '
          'FROM emergency_status');
      await executor.execute('DROP TABLE emergency_status');
      await executor.execute(
          'ALTER TABLE emergency_status_new RENAME TO emergency_status');
      return;
    }
    for (final name in ['claim_version', 'claim_until']) {
      if (!columns.contains(name)) {
        await executor.execute(
            'ALTER TABLE emergency_status ADD COLUMN $name INTEGER NOT NULL DEFAULT 0');
      }
    }
  }

  EmergencyStatus _decode(List<Map<String, Object?>> rows, DtekRegion region) {
    if (rows.isEmpty) return EmergencyStatus(region: region);
    try {
      final parsed = EmergencyStatus.fromJson(
          jsonDecode(rows.single['payload'] as String) as Map<String, dynamic>);
      if (parsed.region == region) return parsed;
      return EmergencyStatus(
        region: region,
        active: parsed.active,
        observedAt: parsed.observedAt,
        changedAt: parsed.changedAt,
        seenAt: parsed.seenAt,
        cancellationSince: parsed.cancellationSince,
        isPossible: parsed.isPossible,
        noticeText: parsed.noticeText,
        scope: parsed.scope,
        affectedRaions: parsed.affectedRaions,
      );
    } catch (error) {
      AppLogger.w(
          'Invalid cached emergency state; awaiting a fresh observation',
          tag: 'Emergency',
          error: error);
      return EmergencyStatus(region: region);
    }
  }

  Future<EmergencyStatus> read({DtekRegion region = DtekRegion.krem}) async {
    try {
      final database = await _open();
      final stored = _decode(
        await database.query('emergency_status',
            where: 'region = ?', whereArgs: [region.id]),
        region,
      );
      final current = _latestFor(region);
      if (stored.seenAt >= current.seenAt) {
        _latestByRegion[region] = stored;
      }
    } catch (error) {
      AppLogger.w('Cannot read emergency state; retaining the last observation',
          tag: 'Emergency', error: error);
    }
    return _latestFor(region);
  }

  Future<Map<DtekRegion, EmergencyStatus>> readAll() async {
    final result = <DtekRegion, EmergencyStatus>{};
    for (final region in DtekRegion.values) {
      result[region] = await read(region: region);
    }
    return Map.unmodifiable(result);
  }

  Future<EmergencyStatus> observe(EmergencyObservation observation,
      {int? now}) async {
    final region = observation.region;
    EmergencyStatus result;
    try {
      final database = await _open();
      result = await database.transaction((transaction) async {
        final rows = await transaction.query('emergency_status',
            where: 'region = ?', whereArgs: [region.id]);
        final stored = _decode(rows, region);
        final cached = _latestFor(region);
        final previous = stored.seenAt >= cached.seenAt ? stored : cached;
        final next = previous.accept(
            observation, now ?? DateTime.now().millisecondsSinceEpoch);
        if (!identical(previous, next)) {
          final values = <String, Object?>{
            'payload': jsonEncode(next.toJson())
          };
          if (previous.active == null && next.active == false) {
            // Establishing an inactive baseline is not a cancellation event.
            values['notified_at'] = next.changedAt;
          }
          if (rows.isEmpty) {
            await transaction
                .insert('emergency_status', {'region': region.id, ...values});
          } else {
            await transaction.update('emergency_status', values,
                where: 'region = ?', whereArgs: [region.id]);
          }
        }
        return next;
      });
    } catch (error) {
      AppLogger.w(
          'Cannot persist emergency state; retaining it for this session',
          tag: 'Emergency',
          error: error);
      result = _latestFor(region).accept(
          observation, now ?? DateTime.now().millisecondsSinceEpoch);
    }
    if (result.seenAt >= _latestFor(region).seenAt) {
      _latestByRegion[region] = result;
    }
    _changes.add(result);
    return result;
  }

  /// A short lease deduplicates isolates without holding a DB transaction while
  /// awaiting OS APIs. Failed displays release it; a crashed isolate expires it.
  Future<bool> deliverNotification(
      EmergencyStatus status, Future<void> Function() show,
      {DtekRegion? region}) async {
    final targetRegion = region ?? status.region;
    final database = await _open();
    final claimedUntil = DateTime.now().millisecondsSinceEpoch + 30000;
    final claimed = await database.transaction((transaction) async {
      final rows = await transaction.query('emergency_status',
          where: 'region = ?', whereArgs: [targetRegion.id]);
      final current = _decode(rows, targetRegion);
      if (rows.isEmpty ||
          current.active != status.active ||
          current.changedAt != status.changedAt ||
          !current.isFreshAt(DateTime.now().millisecondsSinceEpoch) ||
          status.changedAt <= (rows.single['notified_at'] as int) ||
          (rows.single['claim_until'] as int) >
              DateTime.now().millisecondsSinceEpoch) {
        return false;
      }
      await transaction.update('emergency_status',
          {'claim_version': status.changedAt, 'claim_until': claimedUntil},
          where: 'region = ?', whereArgs: [targetRegion.id]);
      return true;
    });
    if (!claimed) return false;
    var displayed = false;
    try {
      final current = await read(region: targetRegion);
      if (current.changedAt != status.changedAt ||
          current.active != status.active) {
        return false;
      }
      // UI may have rendered the same status after the claim was acquired.
      // Recheck its durable receipt before starting the external OS call.
      final receipts = await database.query('emergency_status',
          columns: ['notified_at'],
          where: 'region = ?',
          whereArgs: [targetRegion.id]);
      if (receipts.isEmpty ||
          status.changedAt <= (receipts.single['notified_at'] as int)) {
        return false;
      }
      await show().timeout(const Duration(seconds: 10));
      displayed = true;
      return true;
    } finally {
      // A newer banner can be acknowledged while an older display finishes.
      // Completing that older claim must never move the receipt backwards.
      await database.rawUpdate(
          'UPDATE emergency_status SET '
          'notified_at = MAX(notified_at, ?), claim_version = 0, claim_until = 0 '
          'WHERE region = ? AND claim_version = ? AND claim_until = ?',
          [
            displayed ? status.changedAt : 0,
            targetRegion.id,
            status.changedAt,
            claimedUntil
          ]);
    }
  }

  /// Acknowledges an emergency status that was already observed and displayed
  /// to the user (e.g. in active UI). Marks [notified_at] to prevent subsequent
  /// duplicate or delayed notifications for the same status transition.
  Future<bool> acknowledge(EmergencyStatus status,
      {DtekRegion? region}) async {
    if (status.changedAt <= 0) return false;
    final targetRegion = region ?? status.region;
    final database = await _open();
    return database.transaction((transaction) async {
      final rows = await transaction.query('emergency_status',
          where: 'region = ?', whereArgs: [targetRegion.id]);
      if (rows.isEmpty) return false;
      final current = _decode(rows, targetRegion);
      final now = DateTime.now().millisecondsSinceEpoch;
      if (current.changedAt != status.changedAt ||
          current.active != status.active ||
          current.isPossible != status.isPossible ||
          !current.isFreshAt(now)) {
        return false;
      }
      final currentNotified = rows.single['notified_at'] as int? ?? 0;
      if (status.changedAt <= currentNotified) return true;
      // A rendered banner is an independent successful display. Preserve any
      // OS claim, but record the receipt immediately even if that show fails.
      // Claim completion uses MAX, so it cannot erase this UI receipt.
      await transaction.update(
        'emergency_status',
        {'notified_at': status.changedAt},
        where: 'region = ?',
        whereArgs: [targetRegion.id],
      );
      return true;
    });
  }
}
