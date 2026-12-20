import 'package:flutter_test/flutter_test.dart';
import 'package:lumen/models/dtek_region.dart';
import 'package:lumen/models/schedule_change_event.dart';
import 'package:lumen/services/address_outage_notification_service.dart';
import 'package:lumen/services/android_outage_notifications.dart';
import 'package:lumen/services/api/api_helpers.dart';
import 'package:lumen/services/fcm_service.dart';
import 'package:lumen/services/notification_service.dart';
import 'package:lumen/services/schedule_change_notification_service.dart';
import 'package:lumen/services/schedule_change_notification_store.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  sqfliteFfiInit();

  group('FCM multi-region topic isolation', () {
    test('Oblast-only users never subscribe to kem_* topics', () async {
      SharedPreferences.setMockInitialValues({
        'selected_group': 'GPV2.1',
        'notify_schedule_change': true,
        'notify_tomorrow_schedule': true,
        'notify_emergency_outages': true,
      });
      final prefs = await SharedPreferences.getInstance();
      final topics = FcmService.topicsForPreferences(prefs);
      expect(topics.any((t) => t.startsWith('kem_')), isFalse);
      expect(topics, contains('lumen_schedules_v1'));
      expect(topics, contains('emergency_alerts'));
      expect(topics, contains('group_gpv2_1_v2'));
      expect(topics, contains('group_gpv2_1_v2_tomorrow'));
      expect(topics, contains('lumen_diagnostics_v1'));
    });

    test('Kyiv-only users subscribe only to kem_* topics', () async {
      SharedPreferences.setMockInitialValues({
        'selected_region': 'kem',
        'notification_groups': ['kem:GPV18.1'],
        'notify_schedule_change': true,
        'notify_tomorrow_schedule': true,
        'notify_emergency_outages': true,
      });
      final prefs = await SharedPreferences.getInstance();
      final topics = FcmService.topicsForPreferences(prefs);
      expect(topics, contains('kem_lumen_schedules_v1'));
      expect(topics, contains('kem_emergency_alerts'));
      expect(topics, contains('kem_group_gpv18_1_v2'));
      expect(topics, contains('kem_group_gpv18_1_v2_tomorrow'));
      expect(topics, isNot(contains('lumen_schedules_v1')));
      expect(topics, isNot(contains('emergency_alerts')));
    });

    test('dual-region users get disjoint topics for GPV1.1 in both regions',
        () async {
      SharedPreferences.setMockInitialValues({
        'notification_groups': ['GPV1.1', 'kem:GPV1.1'],
        'notify_schedule_change': true,
        'notify_tomorrow_schedule': false,
        'notify_emergency_outages': true,
      });
      final prefs = await SharedPreferences.getInstance();
      final topics = FcmService.topicsForPreferences(prefs);
      expect(topics, contains('group_gpv1_1_v2'));
      expect(topics, contains('kem_group_gpv1_1_v2'));
      expect(topics, contains('lumen_schedules_v1'));
      expect(topics, contains('kem_lumen_schedules_v1'));
      expect(topics, contains('emergency_alerts'));
      expect(topics, contains('kem_emergency_alerts'));
    });

    test('pointer-only KEM snapshot push triggers recovery without error',
        () async {
      var recovered = false;
      final handled = await handleSnapshotPush(
        {
          'type': 'schedule_snapshot',
          'region': 'kem',
          'snapshotSequence': '42',
          'snapshotJournal': 'kem-j1',
        },
        recover: () async {
          recovered = true;
        },
      );
      expect(handled, isTrue);
      expect(recovered, isTrue);
    });
  });

  group('Notification IDs and tags match OutageGroupKey.java', () {
    test('KEM slots and ID ranges are completely disjoint from KREM', () {
      expect(NotificationService.kemSlotFor('GPV1.1'), 0);
      expect(NotificationService.kemSlotFor('GPV10.1'), 90);
      expect(NotificationService.kemSlotFor('kem:GPV18.1'), 170);
      expect(NotificationService.kemSlotFor('GPV60.1'), 590);

      expect(NotificationService.emergencyNotificationIdFor(DtekRegion.krem),
          9000012);
      expect(NotificationService.emergencyNotificationIdFor(DtekRegion.kem),
          19100000);

      expect(NotificationService.scheduleCardIdFor('GPV1.1'), 9000000);
      expect(NotificationService.scheduleCardIdFor('kem:GPV1.1'), 19000000);
      expect(NotificationService.reminderBaseIdFor('GPV1.1'), 0);
      expect(NotificationService.reminderBaseIdFor('kem:GPV1.1'), 20000000);
      expect(
        NotificationService.reminderBaseIdFor('kem:GPV60.1'),
        lessThan(NotificationService.kemAlarmMaxExclusive),
      );

      final kremHouseId = AddressOutageNotificationService.notificationIdForAddress(
          'addr-1',
          region: DtekRegion.krem);
      final kemHouseId = AddressOutageNotificationService.notificationIdForAddress(
          'addr-1',
          region: DtekRegion.kem);
      expect(kremHouseId, inInclusiveRange(9100000, 9149999));
      expect(kemHouseId, inInclusiveRange(19200000, 19249999));

      expect(AndroidOutageNotifications.emergencyTagFor(DtekRegion.krem),
          'emergency');
      expect(AndroidOutageNotifications.emergencyTagFor(DtekRegion.kem),
          'emergency_kem');
      expect(AndroidOutageNotifications.houseTag('a', region: DtekRegion.kem),
          'house/kem:a');

      expect(
        NotificationService.windowsScheduleIdFor('kem:GPV1.1', dayType: 'today'),
        isNot(equals(NotificationService.windowsScheduleIdFor('kem:GPV1.1',
            dayType: 'tomorrow'))),
      );
    });

    test('reminderTitlePrefix adds region badge only when both regions active',
        () {
      expect(
        NotificationService.reminderTitlePrefix(
            'GPV1.1', ['GPV1.1', 'GPV2.1']),
        'Група 1.1: ',
      );
      expect(
        NotificationService.reminderTitlePrefix(
            'kem:GPV1.1', ['GPV1.1', 'kem:GPV1.1']),
        'Київ · 1.1: ',
      );
      expect(
        NotificationService.reminderTitlePrefix(
            'GPV1.1', ['GPV1.1', 'kem:GPV1.1']),
        'Обл. · 1.1: ',
      );
    });

    test('topicFor keeps KREM legacy and prefixes KEM', () {
      expect(
        ScheduleChangeNotificationService.topicFor('GPV1.1',
            dayType: 'today', versioned: true),
        'group_gpv1_1_v2',
      );
      expect(
        ScheduleChangeNotificationService.topicFor('kem:GPV1.1',
            dayType: 'tomorrow', versioned: true),
        'kem_group_gpv1_1_v2_tomorrow',
      );
    });
  });

  group('SQLite notification state & API group resolution', () {
    test('store keeps KREM GPV1.1 and KEM GPV1.1 completely isolated', () async {
      final db = await databaseFactoryFfi.openDatabase(inMemoryDatabasePath);
      addTearDown(db.close);
      await ScheduleChangeNotificationStore.createSchema(db);
      final store =
          ScheduleChangeNotificationStore(database: () async => db);
      final nowMs = DateTime.utc(2026, 12, 20, 10, 0).millisecondsSinceEpoch;
      final kremEvent = ScheduleChangeEvent(
        region: DtekRegion.krem,
        group: 'GPV1.1',
        targetDate: '2026-12-20',
        sourceVersion: nowMs,
        hash: '0' * 24,
        dayType: 'today',
      );
      final kemEvent = ScheduleChangeEvent(
        region: DtekRegion.kem,
        group: 'GPV1.1',
        targetDate: '2026-12-20',
        sourceVersion: nowMs,
        hash: '1' * 24,
        dayType: 'today',
      );
      await store.observe(kremEvent, nowMs: nowMs, fromPush: true);
      await store.observe(kemEvent, nowMs: nowMs, fromPush: true);
      final rows = await db.query('schedule_notification_state',
          orderBy: 'group_key ASC');
      expect(rows.length, 2);
      expect(rows[0]['group_key'], 'GPV1.1');
      expect(rows[0]['schedule_hash'], '0' * 24);
      expect(rows[1]['group_key'], 'kem:GPV1.1');
      expect(rows[1]['schedule_hash'], '1' * 24);
    });

    test('ApiHelpers.parseGroupValue handles region and qualified keys safely',
        () {
      final krem = ApiHelpers.parseGroupValue('GPV2.1');
      expect(krem.isValid, isTrue);
      expect(krem.region, DtekRegion.krem);
      expect(krem.qualifiedGroup, 'GPV2.1');

      final kemParam = ApiHelpers.parseGroupValue('GPV18.1',
          explicitRegion: DtekRegion.kem);
      expect(kemParam.isValid, isTrue);
      expect(kemParam.region, DtekRegion.kem);
      expect(kemParam.qualifiedGroup, 'kem:GPV18.1');

      final kemPrefixed = ApiHelpers.parseGroupValue('kem:GPV60.1');
      expect(kemPrefixed.isValid, isTrue);
      expect(kemPrefixed.region, DtekRegion.kem);
      expect(kemPrefixed.group, 'GPV60.1');
      expect(kemPrefixed.qualifiedGroup, 'kem:GPV60.1');

      final conflict = ApiHelpers.parseGroupValue('kem:GPV18.1',
          explicitRegion: DtekRegion.krem);
      expect(conflict.isValid, isFalse);

      final invalidKrem = ApiHelpers.parseGroupValue('GPV60.1');
      expect(invalidKrem.isValid, isFalse);
    });
  });
}
