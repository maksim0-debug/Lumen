import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:lumen/models/dtek_region.dart';
import 'package:lumen/models/emergency_status.dart';
import 'package:lumen/models/schedule_change_event.dart';
import 'package:lumen/models/schedule_snapshot.dart';
import 'package:lumen/services/parser_service.dart';
import 'package:lumen/services/schedule_clock.dart';

void main() {
  final now = DateTime.utc(2026, 11, 13, 12);
  final sourceVersion =
      ScheduleClock.parseVersion('13.11.2026 09:37');

  group('ScheduleSnapshot v1 and v2', () {
    test('legacy v1 KREM snapshot parses unchanged with 24-bit alerts mask', () {
      final raw = jsonEncode({
        'v': 1,
        'journalId': 'krem-journal-1',
        'sequence': 1,
        'todayDate': '2026-11-13',
        'tomorrowDate': '2026-11-14',
        'sourceVersion': sourceVersion,
        'sourceUpdatedAt': '13.11.2026 09:37',
        'alerts': 1 << 4, // GPV2.1 (index 2) today = bit 2*2
        'groups': {
          for (final g in ParserService.allGroups) g: ['0' * 24, null],
        },
      });
      final snapshot = ScheduleSnapshot.parse(raw, now: now);
      expect(snapshot.schemaVersion, 1);
      expect(snapshot.region, DtekRegion.krem);
      expect(snapshot.schedules, hasLength(12));
      expect(snapshot.alertsFor('GPV2.1', 'today'), isTrue);
      expect(snapshot.alertsFor('GPV2.1', 'tomorrow'), isFalse);
      expect(snapshot.alertsFor('GPV60.1', 'today'), isFalse);
      expect(snapshot.toJson()['v'], 1);
      expect(snapshot.toJson().containsKey('region'), isFalse);
    });

    test('v2 KEM snapshot supports 60 and 160 groups beyond 4096 bytes and string alerts', () {
      for (final count in [60, 160]) {
        final groups = {
          for (var i = 1; i <= count; i++)
            'GPV$i.1': ['0' * 24, i.isEven ? '1' * 24 : '9' * 24],
        };
        final raw = jsonEncode({
          'v': 2,
          'region': 'kem',
          'journalId': 'kem-journal-1',
          'sequence': 7,
          'todayDate': '2026-11-13',
          'tomorrowDate': '2026-11-14',
          'sourceVersion': sourceVersion,
          'sourceUpdatedAt': '13.11.2026 09:37',
          'alerts': ['GPV18.1', 'GPV60.1:tomorrow'],
          'groups': groups,
        });
        if (count == 160) {
          expect(utf8.encode(raw).length, greaterThan(4096));
        }
        final snapshot = ScheduleSnapshot.parse(raw, now: now);
        expect(snapshot.schemaVersion, 2);
        expect(snapshot.region, DtekRegion.kem);
        expect(snapshot.schedules, hasLength(count));
        expect(snapshot.schedules.keys.take(3).toList(),
            ['GPV1.1', 'GPV2.1', 'GPV3.1']);
        expect(snapshot.schedules['GPV1.1']!.tomorrow.isEmpty, isTrue);
        expect(snapshot.schedules['GPV2.1']!.tomorrow.isEmpty, isFalse);
        expect(snapshot.alertsFor('GPV18.1', 'today'), isTrue);
        expect(snapshot.alertsFor('kem:GPV18.1', 'tomorrow'), isTrue);
        expect(snapshot.alertsFor('GPV60.1', 'today'), isFalse);
        expect(snapshot.alertsFor('GPV60.1', 'tomorrow'), isTrue);
        expect(snapshot.qualifiedSchedules.containsKey('kem:GPV18.1'), isTrue);

        final roundTrip = ScheduleSnapshot.parse(
          jsonEncode(snapshot.toJson()),
          now: now,
        );
        expect(roundTrip.schedules, hasLength(count));
        expect(roundTrip.region, DtekRegion.kem);
        expect(roundTrip.alertedGroups, {'GPV18.1', 'GPV60.1:tomorrow'});
      }
    });

    test('v2 rejects unknown region, invalid group key, and >65536 bytes', () {
      final base = {
        'v': 2,
        'region': 'kem',
        'journalId': 'j1',
        'sequence': 1,
        'todayDate': '2026-11-13',
        'tomorrowDate': '2026-11-14',
        'sourceVersion': sourceVersion,
        'sourceUpdatedAt': '13.11.2026 09:37',
        'alerts': <String>[],
        'groups': {'GPV18.1': ['0' * 24, '9' * 24]},
      };
      expect(
        () => ScheduleSnapshot.parse({...base, 'region': 'other'}, now: now),
        throwsFormatException,
      );
      expect(
        () => ScheduleSnapshot.parse(
          {...base, 'groups': {'BAD': ['0' * 24, '9' * 24]}},
          now: now,
        ),
        throwsFormatException,
      );
      expect(
        () => ScheduleSnapshot.parse(' ' * (ScheduleSnapshot.maxV2Bytes + 1), now: now),
        throwsFormatException,
      );
    });
  });

  group('ScheduleChangeEvent regional isolation', () {
    final hash = '1${'0' * 23}';
    final version = ScheduleClock.calendar(2026, 11, 13, 10).millisecondsSinceEpoch;

    test('KEM event uses 5-part kem: eventId and accepts multi-digit queues', () {
      final event = ScheduleChangeEvent(
        region: DtekRegion.kem,
        group: 'GPV60.1',
        targetDate: '2026-11-13',
        sourceVersion: version,
        hash: hash,
        dayType: 'today',
      );
      expect(event.id, 'kem:GPV60.1:2026-11-13:$version:$hash');
      expect(event.qualifiedGroup, 'kem:GPV60.1');

      final parsed = ScheduleChangeEvent.fromPush({
        'type': 'schedule_updated',
        'schemaVersion': '3',
        'region': 'kem',
        'group': 'GPV60.1',
        'targetDate': '2026-11-13',
        'sourceVersion': '$version',
        'scheduleHash': hash,
        'dayType': 'today',
        'eventId': event.id,
      }, now);
      expect(parsed.region, DtekRegion.kem);
      expect(parsed.group, 'GPV60.1');
      expect(parsed.id, event.id);
    });

    test('KREM remains strictly 12-group and 4-part eventId', () {
      expect(
        () => ScheduleChangeEvent(
          region: DtekRegion.krem,
          group: 'GPV7.1',
          targetDate: '2026-11-13',
          sourceVersion: version,
          hash: hash,
          dayType: 'today',
        ),
        throwsFormatException,
      );
      final kremEvent = ScheduleChangeEvent(
        group: 'GPV1.1',
        targetDate: '2026-11-13',
        sourceVersion: version,
        hash: hash,
        dayType: 'today',
      );
      expect(kremEvent.id, 'GPV1.1:2026-11-13:$version:$hash');
    });
  });

  group('EmergencyStatus region metadata', () {
    test('legacy JSON defaults to krem while KEM preserves region across serialization', () {
      final nowMs = now.millisecondsSinceEpoch;
      final kemObs = EmergencyObservation(
        true,
        nowMs,
        region: DtekRegion.kem,
        confirmed: true,
        noticeText: 'У всьому Києві екстрені відключення.',
      );
      expect(kemObs.toTransport()['region'], 'kem');
      final status = const EmergencyStatus(region: DtekRegion.kem).accept(kemObs, nowMs);
      expect(status.region, DtekRegion.kem);
      expect(EmergencyStatus.fromJson(status.toJson()).region, DtekRegion.kem);

      final push = EmergencyPush.parse({
        'type': 'emergency_started',
        'region': 'kem',
        'isEmergency': 'true',
        'observedAt': '$nowMs',
        'expiresAt': '${nowMs + 60000}',
        'noticeText': 'Екстрені відключення у Києві',
      }, nowMs);
      expect(push, isNotNull);
      expect(push!.region, DtekRegion.kem);
    });
  });
}
