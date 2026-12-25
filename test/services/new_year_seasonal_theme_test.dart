import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:lumen/services/darkness_theme_service.dart';
import 'package:lumen/services/schedule_clock.dart';
import 'package:lumen/services/seasonal_theme_schedule.dart';
import 'package:lumen/theme/darkness_stage_style.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SeasonalThemeSchedule', () {
    test('activates strictly from December 25 through January 2 inclusive', () {
      expect(
        SeasonalThemeSchedule.isNewYearEventActive(DateTime(2026, 12, 24, 23, 59)),
        isFalse,
      );
      expect(
        SeasonalThemeSchedule.activeNewYearSeasonId(DateTime(2026, 12, 24, 23, 59)),
        isNull,
      );

      for (final date in [
        DateTime(2026, 12, 25, 0, 0),
        DateTime(2026, 12, 25, 12, 0),
        DateTime(2026, 12, 31, 23, 59),
        DateTime(2027, 1, 1, 0, 0),
        DateTime(2027, 1, 2, 23, 59),
      ]) {
        expect(SeasonalThemeSchedule.isNewYearEventActive(date), isTrue,
            reason: 'Expected active on $date');
        expect(SeasonalThemeSchedule.activeNewYearSeasonId(date), '2026-2027',
            reason: 'Expected 2026-2027 season on $date');
      }

      expect(
        SeasonalThemeSchedule.isNewYearEventActive(DateTime(2027, 1, 3, 0, 0)),
        isFalse,
      );
      expect(
        SeasonalThemeSchedule.activeNewYearSeasonId(DateTime(2027, 1, 3, 0, 0)),
        isNull,
      );
    });

    test('produces context-aware Ukrainian greetings and countdown subtitles', () {
      final christmas = DateTime(2026, 12, 25, 8, 30);
      expect(SeasonalThemeSchedule.holidayGreeting(christmas), 'З Різдвом!');
      expect(
        SeasonalThemeSchedule.holidayCountdownSubtitle(christmas),
        contains('До Нового року: 6 дн.'),
      );

      final nye = DateTime(2026, 12, 31, 23, 15);
      expect(SeasonalThemeSchedule.holidayGreeting(nye), 'З наступаючим!');
      expect(
        SeasonalThemeSchedule.holidayCountdownSubtitle(nye),
        'До Нового року: 45 хв.',
      );

      final newYearDay = DateTime(2027, 1, 1, 10, 0);
      expect(
        SeasonalThemeSchedule.holidayGreeting(newYearDay),
        'З Новим 2027 роком!',
      );
      expect(
        SeasonalThemeSchedule.holidayCountdownSubtitle(newYearDay),
        contains('2027'),
      );
    });

    test('computes timeUntilNewYear by wall-clock independent of device timezone',
        () {
      final kyivNye = ScheduleClock.calendar(2026, 12, 31, 23, 15);
      final utcNye = DateTime.utc(2026, 12, 31, 23, 15);
      expect(
        SeasonalThemeSchedule.timeUntilNewYear(kyivNye),
        const Duration(minutes: 45),
      );
      expect(
        SeasonalThemeSchedule.timeUntilNewYear(utcNye),
        const Duration(minutes: 45),
      );
    });

    test('identifies January 1 strictly as New Year Day', () {
      expect(
        SeasonalThemeSchedule.isNewYearDay(DateTime(2026, 12, 31, 23, 59)),
        isFalse,
      );
      expect(
        SeasonalThemeSchedule.isNewYearDay(DateTime(2027, 1, 1, 0, 0)),
        isTrue,
      );
      expect(
        SeasonalThemeSchedule.isNewYearDay(DateTime(2027, 1, 1, 23, 59)),
        isTrue,
      );
      expect(
        SeasonalThemeSchedule.isNewYearDay(DateTime(2027, 1, 2, 0, 0)),
        isFalse,
      );
    });

    test('splits wishes into Christmas (Dec 25-27) and New Year (Dec 28-Jan 2) pools',
        () {
      for (final day in [25, 26, 27]) {
        final date = DateTime(2026, 12, day, 12, 0);
        expect(SeasonalThemeSchedule.isChristmasWishPeriod(date), isTrue);
        expect(
          SeasonalThemeSchedule.wishesForDate(date),
          same(SeasonalThemeSchedule.christmasWishes),
        );
        for (int offset = 0; offset < SeasonalThemeSchedule.christmasWishes.length; offset++) {
          expect(
            SeasonalThemeSchedule.christmasWishes,
            contains(SeasonalThemeSchedule.dailyFestiveWish(date, offset: offset)),
          );
        }
      }

      for (final date in [
        DateTime(2026, 12, 28, 0, 0),
        DateTime(2026, 12, 31, 23, 59),
        DateTime(2027, 1, 1, 0, 0),
        DateTime(2027, 1, 2, 23, 59),
      ]) {
        expect(SeasonalThemeSchedule.isChristmasWishPeriod(date), isFalse);
        expect(
          SeasonalThemeSchedule.wishesForDate(date),
          same(SeasonalThemeSchedule.newYearWishes),
        );
        for (int offset = 0; offset < SeasonalThemeSchedule.newYearWishes.length; offset++) {
          expect(
            SeasonalThemeSchedule.newYearWishes,
            contains(SeasonalThemeSchedule.dailyFestiveWish(date, offset: offset)),
          );
        }
      }
    });

    test('cycles through deterministic festive wishes', () {
      final now = DateTime(2026, 12, 25);
      final w0 = SeasonalThemeSchedule.dailyFestiveWish(now, offset: 0);
      final w1 = SeasonalThemeSchedule.dailyFestiveWish(now, offset: 1);
      expect(w0, isNotEmpty);
      expect(w1, isNot(equals(w0)));
    });
  });

  group('DarknessThemeService New Year Seasonal Event', () {
    late DarknessThemeService service;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      service = DarknessThemeService();
      service.resetForTesting();
    });

    tearDown(() {
      service.resetForTesting();
    });

    test('auto-activates on Dec 25 and preserves underlying saved mode for Jan 3',
        () async {
      SharedPreferences.setMockInitialValues({
        'darkness_theme_mode': 'cyberpunk',
      });
      DateTime fakeNow = DateTime(2026, 12, 25, 8, 30);
      service.setNowProviderForTesting(() => fakeNow);

      await service.init();

      expect(service.isInNewYearSeason, isTrue);
      expect(service.isNewYearAutoActive, isTrue);
      expect(service.isNewYearThemeActive, isTrue);
      expect(service.isEnabled, isTrue);
      expect(service.mode, 'newYear');
      expect(service.savedBaseMode, 'cyberpunk');
      expect(service.currentStage, DarknessStage.newYear);

      // Advance clock past Jan 2 -> midnight rollover automatically restores cyberpunk.
      final received = <DarknessStage>[];
      void listener(DarknessStage stage) => received.add(stage);
      service.addStageListener(listener);
      addTearDown(() => service.removeStageListener(listener));

      fakeNow = DateTime(2027, 1, 3, 0, 1);
      final changed = service.checkSeasonalEvent();

      expect(changed, isTrue);
      expect(service.isInNewYearSeason, isFalse);
      expect(service.isNewYearAutoActive, isFalse);
      expect(service.mode, 'cyberpunk');
      expect(service.currentStage, DarknessStage.cyberpunk);
      expect(received, [DarknessStage.cyberpunk]);
    });

    test('auto-activates at midnight rollover from Dec 24 to Dec 25', () async {
      DateTime fakeNow = DateTime(2026, 12, 24, 23, 59);
      service.setNowProviderForTesting(() => fakeNow);

      await service.init();
      expect(service.isEnabled, isFalse);
      expect(service.mode, 'off');

      fakeNow = DateTime(2026, 12, 25, 0, 0);
      expect(service.checkSeasonalEvent(), isTrue);
      expect(service.isNewYearAutoActive, isTrue);
      expect(service.mode, 'newYear');
      expect(service.currentStage, DarknessStage.newYear);
    });

    test('user can dismiss New Year event and it stays dismissed until next year',
        () async {
      DateTime fakeNow = DateTime(2026, 12, 25, 10, 0);
      service.setNowProviderForTesting(() => fakeNow);

      await service.init();
      expect(service.mode, 'newYear');

      await service.dismissNewYearEvent();
      expect(service.isEnabled, isFalse);
      expect(service.mode, 'off');
      expect(service.isNewYearAutoActive, isFalse);

      // Re-init on Dec 28 in the same season: remains dismissed.
      fakeNow = DateTime(2026, 12, 28, 12, 0);
      await service.init();
      expect(service.mode, 'off');
      expect(service.isNewYearAutoActive, isFalse);

      // Re-init next Christmas (Dec 25, 2027): new season greets the user again!
      fakeNow = DateTime(2027, 12, 25, 9, 0);
      await service.init();
      expect(service.mode, 'newYear');
      expect(service.isNewYearAutoActive, isTrue);
      expect(service.currentStage, DarknessStage.newYear);
    });

    test('switching to another theme during season dismisses event and can be re-enabled',
        () async {
      DateTime fakeNow = DateTime(2026, 12, 26, 14, 0);
      service.setNowProviderForTesting(() => fakeNow);

      await service.init();
      expect(service.mode, 'newYear');

      await service.setMode('solarpunk');
      expect(service.mode, 'solarpunk');
      expect(service.currentStage, DarknessStage.solarpunk);
      expect(service.isNewYearAutoActive, isFalse);

      // Re-selecting New Year during the holiday window re-enables seasonal event
      // while preserving solarpunk as the post-holiday fallback.
      await service.setMode('newYear');
      expect(service.mode, 'newYear');
      expect(service.currentStage, DarknessStage.newYear);
      expect(service.savedBaseMode, 'solarpunk');

      fakeNow = DateTime(2027, 1, 3, 8, 0);
      expect(service.checkSeasonalEvent(), isTrue);
      expect(service.mode, 'solarpunk');
      expect(service.currentStage, DarknessStage.solarpunk);
    });

    test('persists snowfall intensity, garland mode, and hide-banner flag',
        () async {
      service.setNowProviderForTesting(() => DateTime(2026, 12, 25, 10, 0));
      await service.init();

      expect(service.snowfallIntensity, SnowfallIntensity.gentle);
      expect(service.garlandMode, FestiveGarlandMode.wave);
      expect(service.hideNewYearBanner, isFalse);

      await service.setSnowfallIntensity(SnowfallIntensity.snowfall);
      final cycled = await service.cycleGarlandMode();
      expect(cycled, FestiveGarlandMode.twinkle);
      await service.setHideNewYearBanner(true);

      // Reload from SharedPreferences
      service.resetForTesting();
      service.setNowProviderForTesting(() => DateTime(2026, 12, 25, 10, 0));
      await service.init();

      expect(service.snowfallIntensity, SnowfallIntensity.snowfall);
      expect(service.garlandMode, FestiveGarlandMode.twinkle);
      expect(service.hideNewYearBanner, isTrue);
    });

    test('falls back safely to wave if legacy powerbank garland pref exists',
        () async {
      SharedPreferences.setMockInitialValues({
        'new_year_garland_mode': 'powerbank',
      });
      service.setNowProviderForTesting(() => DateTime(2026, 12, 25, 10, 0));
      await service.init();

      expect(service.garlandMode, FestiveGarlandMode.wave);
    });

    test('auto mode rollover on Jan 3 immediately exits newYear stage',
        () async {
      SharedPreferences.setMockInitialValues({
        'darkness_theme_mode': 'auto',
      });
      DateTime fakeNow = DateTime(2027, 1, 2, 23, 59);
      service.setNowProviderForTesting(() => fakeNow);

      await service.init();
      expect(service.currentStage, DarknessStage.newYear);

      final received = <DarknessStage>[];
      void listener(DarknessStage stage) => received.add(stage);
      service.addStageListener(listener);
      addTearDown(() => service.removeStageListener(listener));

      fakeNow = DateTime(2027, 1, 3, 0, 1);
      expect(service.checkSeasonalEvent(), isTrue);
      expect(service.mode, 'auto');
      // Must NOT remain stuck on DarknessStage.newYear synchronously before refresh completes.
      expect(service.currentStage, isNot(DarknessStage.newYear));
      expect(received.first, isNot(DarknessStage.newYear));
    });

    test('init clears stale persisted newYear mode outside holiday season',
        () async {
      SharedPreferences.setMockInitialValues({
        'darkness_theme_mode': 'newYear',
      });
      service.setNowProviderForTesting(() => DateTime(2027, 1, 5, 10, 0));

      await service.init();
      expect(service.mode, 'off');
      expect(service.isEnabled, isFalse);
    });

    test('triggers Jan 1 midnight firework once per season and persists flag',
        () async {
      DateTime fakeNow = DateTime(2026, 12, 31, 23, 59);
      service.setNowProviderForTesting(() => fakeNow);
      await service.init();

      // Not Jan 1 yet
      expect(service.shouldTriggerNewYearFirework, isFalse);
      expect(await service.consumeNewYearFirework(), isFalse);

      // Midnight rollover 31.12 -> 01.01
      fakeNow = DateTime(2027, 1, 1, 0, 0);
      expect(service.shouldTriggerNewYearFirework, isTrue);
      expect(await service.consumeNewYearFirework(), isTrue);

      // Same season: does not repeat immediately or after reload
      expect(service.shouldTriggerNewYearFirework, isFalse);
      expect(await service.consumeNewYearFirework(), isFalse);

      service.resetForTesting();
      service.setNowProviderForTesting(() => DateTime(2027, 1, 1, 12, 0));
      await service.init();
      expect(service.shouldTriggerNewYearFirework, isFalse);

      // Next New Year season (2027-2028) triggers fresh!
      service.resetForTesting();
      service.setNowProviderForTesting(() => DateTime(2028, 1, 1, 0, 1));
      await service.init();
      expect(service.shouldTriggerNewYearFirework, isTrue);
      expect(await service.consumeNewYearFirework(), isTrue);
    });

    test('skips Jan 1 firework when animations or snowfall are disabled or theme dismissed',
        () async {
      service.setNowProviderForTesting(() => DateTime(2027, 1, 1, 9, 0));
      await service.init();

      await service.setAnimationsEnabled(false);
      expect(service.shouldTriggerNewYearFirework, isFalse);
      await service.setAnimationsEnabled(true);
      expect(service.shouldTriggerNewYearFirework, isTrue);

      await service.setSnowfallIntensity(SnowfallIntensity.off);
      expect(service.shouldTriggerNewYearFirework, isFalse);
      await service.setSnowfallIntensity(SnowfallIntensity.gentle);
      expect(service.shouldTriggerNewYearFirework, isTrue);

      await service.dismissNewYearEvent();
      expect(service.shouldTriggerNewYearFirework, isFalse);
    });

    test('New Year stage has symmetric arrows and complete visual style',
        () async {
      service.setNowProviderForTesting(() => DateTime(2026, 12, 25, 10, 0));
      await service.init();

      expect(service.getArrowIcon(forward: true), Icons.chevron_right_rounded);
      expect(service.getArrowIcon(forward: false), Icons.chevron_left_rounded);

      final style = DarknessStageStyle.of(DarknessStage.newYear);
      expect(style.onColor, isNot(equals(style.offColor)));
      expect(style.borderRadius, 12.0);
      expect(style.currentHourStyle().dotIcon, Icons.auto_awesome);
      expect(style.countdownStyle(true).border, isNotNull);

      final futureSeg = style.segmentDecoration(
        isFuture: true,
        isSegmentOn: true,
        themeColor: style.onColor,
        seed: 42,
      );
      expect(futureSeg.overlay, isNotNull);

      // Past maybe/unknown segments preserve neutral grey instead of turning red.
      final unknownSeg = style.segmentDecoration(
        isFuture: false,
        isSegmentOn: false,
        themeColor: Colors.grey.shade700,
        seed: 1,
      );
      final unknownBox = unknownSeg.decoration as BoxDecoration;
      expect(unknownBox.color, Colors.grey.shade700);
      expect(unknownBox.gradient, isNull);
    });
  });
}
