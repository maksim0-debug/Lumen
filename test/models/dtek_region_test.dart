import 'package:flutter_test/flutter_test.dart';
import 'package:lumen/models/address_models.dart';
import 'package:lumen/models/dtek_region.dart';
import 'package:lumen/utils/app_formatters.dart';

void main() {
  group('DtekRegion and DtekRegionConfig', () {
    test('fromId defaults missing and unknown values to krem without inferring from city', () {
      expect(DtekRegion.fromId(null), DtekRegion.krem);
      expect(DtekRegion.fromId(''), DtekRegion.krem);
      expect(DtekRegion.fromId('unknown'), DtekRegion.krem);
      expect(DtekRegion.fromId('м. Київ'), DtekRegion.krem);
      expect(DtekRegion.fromId('krem'), DtekRegion.krem);
      expect(DtekRegion.fromId('KEM'), DtekRegion.kem);

      expect(DtekRegion.tryParse('krem'), DtekRegion.krem);
      expect(DtekRegion.tryParse('kem'), DtekRegion.kem);
      expect(DtekRegion.tryParse('invalid'), isNull);
    });

    test('region configs expose frozen URLs, cache files, topics, and defaults', () {
      expect(DtekRegionConfig.krem.origin, 'https://www.dtek-krem.com.ua');
      expect(DtekRegionConfig.krem.shutdownsUri.toString(),
          'https://www.dtek-krem.com.ua/ua/shutdowns');
      expect(DtekRegionConfig.krem.streetsCacheFile, 'dtek_streets_cache_v1.json');
      expect(DtekRegionConfig.krem.streetsFormat, StreetsCatalogFormat.nestedByCity);
      expect(DtekRegionConfig.krem.defaultGroup, 'GPV2.1');
      expect(DtekRegionConfig.krem.snapshotTopic, 'lumen_schedules_v1');
      expect(DtekRegionConfig.krem.emergencyTopic, 'emergency_alerts');
      expect(DtekRegionConfig.krem.staticGroups, hasLength(12));

      expect(DtekRegionConfig.kem.origin, 'https://www.dtek-kem.com.ua');
      expect(DtekRegionConfig.kem.shutdownsUri.toString(),
          'https://www.dtek-kem.com.ua/ua/shutdowns');
      expect(DtekRegionConfig.kem.streetsCacheFile, 'dtek_streets_kem_cache_v1.json');
      expect(DtekRegionConfig.kem.streetsFormat, StreetsCatalogFormat.flatArray);
      expect(DtekRegionConfig.kem.fixedCityName, 'м. Київ');
      expect(DtekRegionConfig.kem.defaultGroup, isNull);
      expect(DtekRegionConfig.kem.snapshotTopic, 'kem_lumen_schedules_v1');
      expect(DtekRegionConfig.kem.emergencyTopic, 'kem_emergency_alerts');
      expect(DtekRegionConfig.kem.staticGroups, isNull);
    });
  });

  group('Group ID validation, qualification, and numeric sorting', () {
    test('validates bare group identifiers across 1..999 major and 1..99 minor', () {
      for (final valid in ['GPV1.1', 'GPV6.2', 'GPV10.1', 'GPV60.1', 'GPV100.12']) {
        expect(isValidGroupId(valid), isTrue, reason: valid);
      }
      for (final invalid in [
        null,
        '',
        'GPV0.1',
        'GPV1.0',
        'GPV1000.1',
        '1.1',
        'kem:GPV1.1',
        'GPV1',
        'GPV1.100',
      ]) {
        expect(isValidGroupId(invalid), isFalse, reason: '$invalid');
      }
    });

    test('qualifyGroup and parseQualifiedGroup avoid underscores and keep krem bare', () {
      expect(qualifyGroup(DtekRegion.krem, 'GPV2.1'), 'GPV2.1');
      expect(qualifyGroup(DtekRegion.krem, 'krem:GPV2.1'), 'GPV2.1');
      expect(qualifyGroup(DtekRegion.kem, 'GPV18.1'), 'kem:GPV18.1');
      expect(qualifyGroup(DtekRegion.kem, 'kem:GPV18.1'), 'kem:GPV18.1');
      expect(qualifyGroup(DtekRegion.kem, 'GPV18.1'), isNot(contains('_')));

      final parsedKem = parseQualifiedGroup('kem:GPV60.1');
      expect(parsedKem.region, DtekRegion.kem);
      expect(parsedKem.group, 'GPV60.1');

      final parsedKrem = parseQualifiedGroup('GPV2.1');
      expect(parsedKrem.region, DtekRegion.krem);
      expect(parsedKrem.group, 'GPV2.1');
    });

    test('compareGroupIds sorts numerically and orders krem before kem', () {
      final groups = ['GPV60.1', 'GPV10.1', 'GPV2.1', 'GPV9.1', 'GPV1.1', 'GPV2.2'];
      groups.sort(compareGroupIds);
      expect(groups, ['GPV1.1', 'GPV2.1', 'GPV2.2', 'GPV9.1', 'GPV10.1', 'GPV60.1']);

      final mixed = ['kem:GPV1.1', 'GPV6.2', 'kem:GPV10.1', 'GPV1.1', 'kem:GPV2.1'];
      mixed.sort(compareGroupIds);
      expect(mixed, ['GPV1.1', 'GPV6.2', 'kem:GPV1.1', 'kem:GPV2.1', 'kem:GPV10.1']);
    });
  });

  group('SavedAddress region compatibility and formatters', () {
    test('legacy KREM row without region column defaults to krem and preserves addressKey', () {
      final address = SavedAddress.fromDbRow({
        'id': 'a1',
        'city': 'м. Київ',
        'street': 'вул. Хрещатик',
        'house': '1',
        'label': 'Legacy',
        'groups_json': '["GPV2.1"]',
        'preferred_group': 'GPV2.1',
        'is_favorite': 1,
        'notify_outages': 1,
        'sort_order': 0,
        'created_at': 100,
      });
      expect(address.region, DtekRegion.krem);
      expect(address.addressKey, 'м. київ|вул. хрещатик|1');
      expect(address.qualifiedPrimaryGroup, 'GPV2.1');
      expect(address.toDbRow().containsKey('region'), isFalse);
      expect(address.toDbRow(includeRegion: true)['region'], 'krem');
    });

    test('KEM address namespaces addressKey and does not force KREM GPV2.1 default', () {
      const address = SavedAddress(
        id: 'k1',
        region: DtekRegion.kem,
        city: 'м. Київ',
        street: 'вул. Хрещатик',
        house: '1',
        groups: [],
        preferredGroup: '',
      );
      expect(address.addressKey, 'kem|м. київ|вул. хрещатик|1');
      expect(address.primaryGroup, '');
      expect(address.qualifiedPrimaryGroup, '');
      expect(address.toDbRow(includeRegion: true)['region'], 'kem');

      final withGroup = address.copyWith(groups: const ['GPV18.1'], preferredGroup: 'GPV18.1');
      expect(withGroup.qualifiedPrimaryGroup, 'kem:GPV18.1');
      expect(withGroup.qualifiedGroups, ['kem:GPV18.1']);
    });

    test('AppFormatters formats bare and qualified groups with region badges', () {
      expect(AppFormatters.formatGroupName('GPV2.1'), 'Група 2.1');
      expect(AppFormatters.formatGroupName('kem:GPV18.1'), 'Група 18.1');
      expect(AppFormatters.formatGroupBadge('kem:GPV18.1'), 'Київ · Група 18.1');
      expect(AppFormatters.formatGroupBadge('kem:GPV18.1', short: true), 'Київ · 18.1');
      expect(AppFormatters.formatGroupBadge('GPV2.1', short: true), 'Обл. · 2.1');
      expect(
        AppFormatters.formatGroupBadge('GPV18.1', region: DtekRegion.kem, short: true),
        'Київ · 18.1',
      );
    });
  });
}
