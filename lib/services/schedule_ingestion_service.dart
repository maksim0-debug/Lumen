import 'dart:convert';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '../models/dtek_region.dart';
import '../models/schedule_change_event.dart';
import '../models/schedule_snapshot.dart';
import '../models/schedule_status.dart';
import 'history_service.dart';
import 'schedule_change_notification_service.dart';
import 'schedule_clock.dart';
import 'schedule_day_store.dart';

/// SQLite is authoritative across foreground and background isolates.
class ScheduleIngestionService {
  final HistoryService history;
  final ScheduleChangeNotificationService changes;
  final DateTime Function() now;

  ScheduleIngestionService(
      {HistoryService? history,
      ScheduleChangeNotificationService? changes,
      DateTime Function()? now})
      : history = history ?? HistoryService(),
        changes = changes ?? ScheduleChangeNotificationService(),
        now = now ?? ScheduleClock.now;

  static Future<void> createLocalWorkSchema(DatabaseExecutor db) async {
    final table = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' AND name='schedule_local_work'");
    if (table.isEmpty) {
      await db.execute('CREATE TABLE IF NOT EXISTS schedule_local_work ('
          'region TEXT PRIMARY KEY, identity TEXT NOT NULL, '
          'revision INTEGER NOT NULL, processed INTEGER NOT NULL DEFAULT 0, '
          'claim_until INTEGER NOT NULL DEFAULT 0)');
      return;
    }
    final columns = (await db.rawQuery('PRAGMA table_info(schedule_local_work)'))
        .map((c) => c['name'])
        .toSet();
    if (!columns.contains('region')) {
      await db.execute('CREATE TABLE schedule_local_work_new ('
          'region TEXT PRIMARY KEY, identity TEXT NOT NULL, '
          'revision INTEGER NOT NULL, processed INTEGER NOT NULL DEFAULT 0, '
          'claim_until INTEGER NOT NULL DEFAULT 0)');
      await db.execute('INSERT OR REPLACE INTO schedule_local_work_new '
          '(region, identity, revision, processed, claim_until) '
          "SELECT 'krem', identity, revision, processed, claim_until "
          'FROM schedule_local_work');
      await db.execute('DROP TABLE schedule_local_work');
      await db.execute(
          'ALTER TABLE schedule_local_work_new RENAME TO schedule_local_work');
    }
  }

  static Future<void> createCursorSchema(DatabaseExecutor db) async {
    final table = await db.rawQuery(
        "SELECT name FROM sqlite_master WHERE type='table' AND name='schedule_journal_cursor'");
    if (table.isEmpty) {
      await db.execute('CREATE TABLE IF NOT EXISTS schedule_journal_cursor ('
          "endpoint TEXT NOT NULL, region TEXT NOT NULL DEFAULT 'krem', "
          'journal_id TEXT NOT NULL, sequence INTEGER NOT NULL, '
          'PRIMARY KEY (endpoint, region))');
      return;
    }
    final columns =
        (await db.rawQuery('PRAGMA table_info(schedule_journal_cursor)'))
            .map((c) => c['name'])
            .toSet();
    if (!columns.contains('region')) {
      await db.execute('CREATE TABLE schedule_journal_cursor_new ('
          "endpoint TEXT NOT NULL, region TEXT NOT NULL DEFAULT 'krem', "
          'journal_id TEXT NOT NULL, sequence INTEGER NOT NULL, '
          'PRIMARY KEY (endpoint, region))');
      await db.execute('INSERT OR REPLACE INTO schedule_journal_cursor_new '
          '(endpoint, region, journal_id, sequence) '
          "SELECT endpoint, 'krem', journal_id, sequence "
          'FROM schedule_journal_cursor');
      await db.execute('DROP TABLE schedule_journal_cursor');
      await db.execute(
          'ALTER TABLE schedule_journal_cursor_new RENAME TO schedule_journal_cursor');
    }
  }

  /// Backfill is append-only: it cannot move current pointers or delivery state.
  Future<void> archivePage(List<ScheduleSnapshot> publications,
      {required String endpoint,
      required String journalId,
      required int previous,
      required int next,
      String? expectedJournalId,
      DtekRegion region = DtekRegion.krem}) async {
    final db = await history.database;
    await createCursorSchema(db);
    await db.transaction((txn) async {
      await ScheduleDayStore.createSchema(txn);
      final cursor = await txn.query('schedule_journal_cursor',
          where: 'endpoint=? AND region=?', whereArgs: [endpoint, region.id]);
      if ((cursor.isNotEmpty &&
              (cursor.single['journal_id'] != expectedJournalId ||
                  cursor.single['sequence'] != previous)) ||
          (cursor.isEmpty && previous != 0)) {
        return;
      }

      if (publications.isNotEmpty) {
        // Bulk-load existing history rows and observations to eliminate N+1 SELECTs.
        final targetDates = <String>{};
        final snapshotDates = <String>{};
        final groupKeys = <String>{};
        for (final snapshot in publications) {
          targetDates.add(snapshot.todayDate);
          targetDates.add(snapshot.tomorrowDate);
          snapshotDates.add(snapshot.todayDate);
          for (final key in snapshot.schedules.keys) {
            groupKeys.add(qualifyGroup(snapshot.region, key));
          }
        }

        final historyByKeyDate = <String, List<Map<String, Object?>>>{};
        final dateList = targetDates.toList();
        final datePlaceholders = List.filled(dateList.length, '?').join(',');
        final historyRows = await txn.query('schedule_history',
            where: 'target_date IN ($datePlaceholders)', whereArgs: dateList);
        for (final row in historyRows) {
          final gk = row['group_key'] as String?;
          final td = row['target_date'] as String?;
          if (gk == null || td == null || !groupKeys.contains(gk)) continue;
          historyByKeyDate.putIfAbsent('$gk|$td', () => []).add(row);
        }

        final obsByTuple = <String, Map<String, Object?>>{};
        final snapList = snapshotDates.toList();
        final snapPlaceholders = List.filled(snapList.length, '?').join(',');
        final obsRows = await txn.query('dtek_day_observations',
            where: 'snapshot_date IN ($snapPlaceholders)', whereArgs: snapList);
        for (final row in obsRows) {
          final gk = row['group_key'] as String?;
          final td = row['target_date'] as String?;
          final sd = row['snapshot_date'] as String?;
          final sv = row['source_version'] as int?;
          if (gk == null ||
              td == null ||
              sd == null ||
              sv == null ||
              !groupKeys.contains(gk)) {
            continue;
          }
          obsByTuple['$gk|$td|$sd|$sv'] = row;
        }

        for (final snapshot in publications) {
          for (final e in snapshot.schedules.entries) {
            final qualifiedGroup = qualifyGroup(snapshot.region, e.key);
            for (final day in [
              (snapshot.todayDate, e.value.today),
              (snapshot.tomorrowDate, e.value.tomorrow)
            ]) {
              final histKey = '$qualifiedGroup|${day.$1}';
              final obsKey =
                  '$qualifiedGroup|${day.$1}|${snapshot.todayDate}|${snapshot.sourceVersion}';
              final list = historyByKeyDate.putIfAbsent(histKey, () => []);
              final prevLength = list.length;
              final historyId = await ScheduleDayStore.record(txn,
                  group: qualifiedGroup,
                  targetDate: day.$1,
                  snapshotDate: snapshot.todayDate,
                  version: snapshot.sourceVersion,
                  updatedAt: snapshot.sourceUpdatedAt,
                  schedule: day.$2,
                  historyRows: list,
                  preloadedObservation: true,
                  existingObservation: obsByTuple[obsKey]);
              obsByTuple.putIfAbsent(
                  obsKey,
                  () => {
                        'group_key': qualifiedGroup,
                        'target_date': day.$1,
                        'snapshot_date': snapshot.todayDate,
                        'source_version': snapshot.sourceVersion,
                        'schedule_code': day.$2.scheduleHash,
                        'dtek_updated_at': snapshot.sourceUpdatedAt,
                        'history_id': historyId,
                      });
              if (historyId != null &&
                  list.length == prevLength &&
                  list.every((r) => r['id'] != historyId)) {
                list.add({
                  'id': historyId,
                  'group_key': qualifiedGroup,
                  'target_date': day.$1,
                  'schedule_code': day.$2.scheduleHash,
                  'dtek_updated_at': snapshot.sourceUpdatedAt,
                });
              }
            }
          }
        }
      }

      await txn.insert(
          'schedule_journal_cursor',
          {
            'endpoint': endpoint,
            'region': region.id,
            'journal_id': journalId,
            'sequence': next,
          },
          conflictAlgorithm: ConflictAlgorithm.replace);
    });
  }

  Future<void> ingest(ScheduleSnapshot snapshot,
      {bool fromPush = false,
      ScheduleChangeEvent? trigger,
      bool alreadyDisplayed = false}) async {
    if (!snapshot.isCurrent(now())) {
      throw const FormatException('Snapshot is not for current Kyiv date');
    }
    if (trigger != null &&
        (trigger.sourceVersion != snapshot.sourceVersion ||
            trigger.region != snapshot.region ||
            trigger.targetDate !=
                (trigger.dayType == 'today'
                    ? snapshot.todayDate
                    : snapshot.tomorrowDate) ||
            trigger.hash !=
                (trigger.dayType == 'today'
                    ? snapshot.schedules[trigger.group]?.today.scheduleHash
                    : snapshot
                        .schedules[trigger.group]?.tomorrow.scheduleHash))) {
      throw const FormatException('Push event does not match snapshot');
    }
    final region = snapshot.region;
    await history.persistSnapshot(
        schedules: snapshot.schedules,
        todayDate: snapshot.todayDate,
        tomorrowDate: snapshot.tomorrowDate,
        dtekUpdatedAt: snapshot.sourceUpdatedAt,
        region: region,
        afterPersist: (txn) async {
          await changes.stageSnapshot(txn, snapshot,
              fromPush: fromPush,
              trigger: trigger,
              alreadyDisplayed: alreadyDisplayed);
          await createLocalWorkSchema(txn);
          final identity = jsonEncode([
            region.id,
            snapshot.todayDate,
            snapshot.sourceVersion,
            for (final e in snapshot.schedules.entries)
              [
                qualifyGroup(region, e.key),
                e.value.today.scheduleHash,
                e.value.tomorrow.scheduleHash
              ]
          ]);
          final rows = await txn.query('schedule_local_work',
              where: 'region=?', whereArgs: [region.id]);
          if (rows.isEmpty) {
            await txn.insert('schedule_local_work',
                {'region': region.id, 'identity': identity, 'revision': 1});
          } else if (rows.single['identity'] != identity) {
            await txn.update(
                'schedule_local_work',
                {
                  'identity': identity,
                  'revision': (rows.single['revision'] as int) + 1,
                },
                where: 'region=?',
                whereArgs: [region.id]);
          }
        });
  }

  /// A bounded lease serializes local effects per region. A newer revision remains
  /// pending even if an earlier worker finishes, and failures never consume the work.
  Future<bool> applyPending(
    Future<void> Function(Map<String, FullSchedule>) apply, {
    DtekRegion? region,
  }) async {
    final db = await history.database;
    await createLocalWorkSchema(db);
    for (var pass = 0; pass < 4; pass++) {
      final stamp = now().millisecondsSinceEpoch;
      final lease = stamp + const Duration(minutes: 2).inMilliseconds;
      final claimed = await db.transaction<({bool busy, Map<String, int> revisions})>(
          (txn) async {
        final rows = region != null
            ? await txn.query('schedule_local_work',
                where: 'region=?', whereArgs: [region.id])
            : await txn.query('schedule_local_work');
        final revisions = <String, int>{};
        var busy = false;
        for (final row in rows) {
          if (row['revision'] == row['processed']) continue;
          if ((row['claim_until'] as int) > stamp) {
            busy = true;
            continue;
          }
          final rowRegion = row['region'] as String;
          await txn.update('schedule_local_work', {'claim_until': lease},
              where: 'region=?', whereArgs: [rowRegion]);
          revisions[rowRegion] = row['revision'] as int;
        }
        return (busy: busy, revisions: revisions);
      });
      if (claimed.revisions.isEmpty) {
        return !claimed.busy;
      }
      var success = false;
      try {
        final schedules = await history.getLastKnownSchedules(region: region);
        if (schedules.isNotEmpty) await apply(schedules);
        success = true;
      } finally {
        await db.transaction((txn) async {
          for (final entry in claimed.revisions.entries) {
            await txn.update(
                'schedule_local_work',
                {
                  'claim_until': 0,
                  if (success) 'processed': entry.value,
                },
                where: 'region=? AND claim_until=?',
                whereArgs: [entry.key, lease]);
          }
        });
      }
    }
    return false;
  }
}
