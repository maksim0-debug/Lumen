import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:lumen/models/schedule_status.dart';
import 'package:lumen/services/schedule_clock.dart';
import 'package:lumen/services/schedule_diff_formatter.dart';

/// Builds a 24-character schedule code from 48 half-hour slot characters
/// ('0' = on, '1' = off, '4' = maybe).
String codeFromHalfHours(List<int> offSlots, {List<int> maybeSlots = const []}) {
  final slots = List<SlotStatus>.filled(48, SlotStatus.on);
  for (final s in maybeSlots) {
    slots[s] = SlotStatus.maybe;
  }
  for (final s in offSlots) {
    slots[s] = SlotStatus.off;
  }
  final buf = StringBuffer();
  for (var h = 0; h < 24; h++) {
    final a = slots[h * 2];
    final b = slots[h * 2 + 1];
    if (a == SlotStatus.off && b == SlotStatus.off) {
      buf.write('1');
    } else if (a == SlotStatus.off && b == SlotStatus.on) {
      buf.write('2');
    } else if (a == SlotStatus.on && b == SlotStatus.off) {
      buf.write('3');
    } else if (a == SlotStatus.maybe || b == SlotStatus.maybe) {
      buf.write('4');
    } else {
      buf.write('0');
    }
  }
  return buf.toString();
}

List<int> rangeSlots(int startHalfHour, int endHalfHour) =>
    [for (var i = startHalfHour; i < endHalfHour; i++) i];

final _emojiRegex = RegExp(
  r'[\u{1F300}-\u{1FAFF}\u{2600}-\u{27BF}]',
  unicode: true,
);

void main() {
  const targetDate = '2026-10-09';
  final morningNow = ScheduleClock.calendar(2026, 10, 9, 6, 0);
  final sourceVersion =
      ScheduleClock.calendar(2026, 10, 9, 14, 15).millisecondsSinceEpoch;

  ScheduleNotificationContent fmt({
    required String current,
    String? previous,
    String dayType = 'today',
    String date = targetDate,
    bool published = false,
    bool absoluteDate = false,
    bool includeGroup = false,
    DateTime? now,
    String? reminderCorrection,
    int? version,
  }) =>
      ScheduleDiffFormatter.format(
        currentSchedule: DailySchedule.fromEncodedString(current),
        previousHash: previous,
        group: 'GPV2.1',
        dayType: dayType,
        targetDate: date,
        published: published,
        absoluteDate: absoluteDate,
        includeGroup: includeGroup,
        sourceVersion: version ?? sourceVersion,
        now: now ?? morningNow,
        reminderCorrection: reminderCorrection,
      );

  group('Tier A — BDD scenario coverage', () {
    test('Given 14:00-18:00 outage shortened to 14:00-16:00, shows exact diff and +2h verdict', () {
      final oldCode = codeFromHalfHours([
        ...rangeSlots(16, 20), // 08:00-10:00
        ...rangeSlots(28, 36), // 14:00-18:00
      ]);
      final newCode = codeFromHalfHours([
        ...rangeSlots(16, 20), // 08:00-10:00 (unchanged)
        ...rangeSlots(28, 32), // 14:00-16:00
      ]);

      final result = fmt(previous: oldCode, current: newCode);

      expect(result.title, 'Сьогодні: світла +2 год');
      expect(result.shortBody, '14:00–18:00 → 14:00–16:00');
      expect(
        result.expandedBody,
        'Змінено: 14:00–18:00 → 14:00–16:00\nУсього без світла: 4 год (було 6 год)',
      );
      expect(result.subText, 'Оновлено о 14:15');
      expect(result.isPastOnly, isFalse);
    });

    test('Given single outage extended by 1.5h with half-hour slot, formats decimal hours cleanly', () {
      final oldCode = codeFromHalfHours(rangeSlots(28, 32)); // 14:00-16:00
      final newCode = codeFromHalfHours(rangeSlots(28, 35)); // 14:00-17:30

      final result = fmt(previous: oldCode, current: newCode);

      expect(result.title, 'Сьогодні: світла −1.5 год');
      expect(result.shortBody, '14:00–16:00 → 14:00–17:30');
      expect(result.expandedBody, contains('Усього без світла: 3.5 год (було 2 год)'));
    });

    test('Given all outages cancelled, shows clear outage-free verdict without listing old slots', () {
      final oldCode = codeFromHalfHours([
        ...rangeSlots(16, 22), // 08:00-11:00
        ...rangeSlots(32, 38), // 16:00-19:00
      ]);
      final newCode = '0' * 24;

      final result = fmt(previous: oldCode, current: newCode);

      expect(result.title, 'Сьогодні: усі відключення скасовано');
      expect(result.shortBody, 'Світло весь день (було 6 год без світла)');
      expect(result.expandedBody, contains('Усі відключення скасовано.'));
      expect(result.expandedBody, contains('було 6 год без світла'));
    });

    test('Given first outages added on outage-free day, lists added intervals', () {
      final oldCode = '0' * 24;
      final newCode = codeFromHalfHours(rangeSlots(28, 35)); // 14:00-17:30

      final result = fmt(previous: oldCode, current: newCode);

      expect(result.title, 'Сьогодні: додано відключення (3.5 год)');
      expect(result.shortBody, 'Без світла: 14:00–17:30');
      expect(result.expandedBody, contains('Додано відключення: 14:00–17:30'));
    });

    test('Given 1 outage cancelled while others remain, shows cancelled and remaining intervals', () {
      final oldCode = codeFromHalfHours([
        ...rangeSlots(16, 22), // 08:00-11:00
        ...rangeSlots(28, 36), // 14:00-18:00
      ]);
      final newCode = codeFromHalfHours(rangeSlots(16, 22)); // 08:00-11:00

      final result = fmt(previous: oldCode, current: newCode);

      expect(result.title, 'Сьогодні: світла +4 год');
      expect(result.shortBody, 'Скасовано: 14:00–18:00');
      expect(result.expandedBody, contains('Скасовано: 14:00–18:00'));
      expect(result.expandedBody, contains('Залишилось: 08:00–11:00 (3 год)'));
    });

    test('Given 1 outage shifted with equal duration, formats as Перенесено', () {
      final oldCode = codeFromHalfHours(rangeSlots(28, 32)); // 14:00-16:00
      final newCode = codeFromHalfHours(rangeSlots(32, 36)); // 16:00-18:00

      final result = fmt(previous: oldCode, current: newCode);

      expect(result.title, 'Сьогодні: змінено час відключень');
      expect(result.shortBody, 'Перенесено: 14:00–16:00 → 16:00–18:00');
      expect(result.expandedBody, contains('Усього без світла: 2 год (без змін)'));
    });

    test('Given 1 outage split into two, formats split intervals clearly', () {
      final oldCode = codeFromHalfHours(rangeSlots(20, 36)); // 10:00-18:00
      final newCode = codeFromHalfHours([
        ...rangeSlots(20, 26), // 10:00-13:00
        ...rangeSlots(30, 36), // 15:00-18:00
      ]);

      final result = fmt(previous: oldCode, current: newCode);

      expect(result.title, 'Сьогодні: світла +2 год');
      expect(result.shortBody, '10:00–18:00 → 10:00–13:00, 15:00–18:00');
      expect(result.expandedBody, contains('Розділено: 10:00–18:00 → 10:00–13:00, 15:00–18:00'));
    });

    test('Given 2 outages merged into one, formats merge clearly', () {
      final oldCode = codeFromHalfHours([
        ...rangeSlots(20, 26), // 10:00-13:00
        ...rangeSlots(30, 36), // 15:00-18:00
      ]);
      final newCode = codeFromHalfHours(rangeSlots(20, 36)); // 10:00-18:00

      final result = fmt(previous: oldCode, current: newCode);

      expect(result.title, 'Сьогодні: світла −2 год');
      expect(result.shortBody, '10:00–13:00, 15:00–18:00 → 10:00–18:00');
      expect(result.expandedBody, contains("Об'єднано: 10:00–13:00, 15:00–18:00 → 10:00–18:00"));
    });

    test('Given 2-3 independent changes, formats compact short summary and bullet list', () {
      final oldCode = codeFromHalfHours([
        ...rangeSlots(28, 36), // 14:00-18:00
      ]);
      final newCode = codeFromHalfHours([
        ...rangeSlots(28, 32), // 14:00-16:00
        ...rangeSlots(42, 48), // 21:00-24:00
      ]);

      final result = fmt(previous: oldCode, current: newCode);

      expect(result.title, 'Сьогодні: світла −1 год');
      expect(result.shortBody, '2 зміни: 14:00–18:00 → 14:00–16:00 та ще 1');
      expect(result.expandedBody, contains('• 14:00–18:00 → 14:00–16:00'));
      expect(result.expandedBody, contains('• Додано: 21:00–24:00'));
      expect(result.expandedBody, contains('Усього без світла: 5 год (було 4 год)'));
    });

    test('Given 4+ changes (mass rewrite), switches to New Schedule Summary mode', () {
      final oldCode = codeFromHalfHours([
        ...rangeSlots(14, 16), // 07:00-08:00
        ...rangeSlots(20, 22), // 10:00-11:00
        ...rangeSlots(26, 28), // 13:00-14:00
        ...rangeSlots(32, 34), // 16:00-17:00
      ]);
      final newCode = codeFromHalfHours([
        ...rangeSlots(14, 18), // 07:00-09:00
        ...rangeSlots(20, 24), // 10:00-12:00
        ...rangeSlots(26, 30), // 13:00-15:00
        ...rangeSlots(32, 38), // 16:00-19:00
      ]);

      final result = fmt(previous: oldCode, current: newCode);

      expect(result.title, 'Сьогодні: світла −5 год');
      expect(result.shortBody, 'Оновлено 4 інтервали · без світла 9 год');
      expect(result.expandedBody, contains('Новий графік (9 год, було 4 год):'));
      expect(
        result.expandedBody,
        contains('07:00–09:00, 10:00–12:00, 13:00–15:00, 16:00–19:00'),
      );
    });

    test('Given currently active outage extended or shortened, prioritizes human-centric active phrasing', () {
      final oldCode = codeFromHalfHours(rangeSlots(28, 32)); // 14:00-16:00
      final extended = codeFromHalfHours(rangeSlots(28, 36)); // 14:00-18:00
      final shortened = codeFromHalfHours(rangeSlots(28, 31)); // 14:00-15:30
      final cancelledNow = '0' * 24;
      final at1430 = ScheduleClock.calendar(2026, 10, 9, 14, 30);

      final extResult = fmt(previous: oldCode, current: extended, now: at1430);
      expect(extResult.shortBody, 'Поточне продовжено до 18:00 (було до 16:00)');
      expect(
        extResult.expandedBody,
        contains('Поточне відключення продовжено до 18:00 (було до 16:00).'),
      );

      final shortResult = fmt(previous: oldCode, current: shortened, now: at1430);
      expect(shortResult.shortBody, 'Світло раніше: о 15:30 (було о 16:00)');
      expect(
        shortResult.expandedBody,
        contains('Поточне відключення скорочено до 15:30 (було до 16:00).'),
      );

      // Cancel active outage while another outage later still exists
      final oldWithEvening = codeFromHalfHours([
        ...rangeSlots(28, 32), // 14:00-16:00
        ...rangeSlots(40, 44), // 20:00-22:00
      ]);
      final onlyEvening = codeFromHalfHours(rangeSlots(40, 44));
      final cancelResult = fmt(
          previous: oldWithEvening, current: onlyEvening, now: at1430);
      expect(cancelResult.shortBody, 'Поточне відключення скасовано');
      expect(
        cancelResult.expandedBody,
        contains('Поточне відключення скасовано (мало тривати до 16:00).'),
      );

      // Newly active outage now includes trailing period in expandedBody
      final laterOnly = codeFromHalfHours(rangeSlots(32, 36)); // 16:00-18:00
      final pulledEarlier =
          codeFromHalfHours(rangeSlots(28, 36)); // 14:00-18:00
      final activeNowResult =
          fmt(previous: laterOnly, current: pulledEarlier, now: at1430);
      expect(activeNowResult.shortBody, 'Відключення зараз: до 18:00');
      expect(
        activeNowResult.expandedBody,
        contains('Зараз відключення: 14:00–18:00.'),
      );

      // All cancelled takes precedence over active cancel
      final allCancelResult =
          fmt(previous: oldCode, current: cancelledNow, now: at1430);
      expect(allCancelResult.title, 'Сьогодні: усі відключення скасовано');
    });

    test('Given active outage start postponed past now with same end, reports postponement instead of cancellation', () {
      // Exact real-world scenario: 06:30-09:30 moved to 08:00-09:30 at 06:58 (total 8.5h -> 7h).
      final oldCode = codeFromHalfHours([
        ...rangeSlots(13, 19), // 06:30-09:30 (3h)
        ...rangeSlots(28, 39), // 14:00-19:30 (5.5h)
      ]);
      final newCode = codeFromHalfHours([
        ...rangeSlots(16, 19), // 08:00-09:30 (1.5h)
        ...rangeSlots(28, 39), // 14:00-19:30 (5.5h)
      ]);
      final at0658 = ScheduleClock.calendar(2026, 10, 9, 6, 58);

      final result = fmt(previous: oldCode, current: newCode, now: at0658);

      expect(result.title, 'Сьогодні: світла +1.5 год');
      expect(result.shortBody, 'Початок перенесено на 08:00 (було з 06:30)');
      expect(
        result.expandedBody,
        'Поточне відключення перенесено на 08:00–09:30 (було 06:30–09:30).\n'
        'Усього без світла: 7 год (було 8.5 год)',
      );
      expect(result.expandedBody.toLowerCase(), isNot(contains('скасовано')));
      expect(result.shortBody.toLowerCase(), isNot(contains('скасовано')));
    });

    test('Given active outage start postponed past now and end also changed, shows full interval transition', () {
      final oldCode = codeFromHalfHours(rangeSlots(13, 19)); // 06:30-09:30
      final extendedTail =
          codeFromHalfHours(rangeSlots(16, 21)); // 08:00-10:30
      final shortenedTail =
          codeFromHalfHours(rangeSlots(16, 18)); // 08:00-09:00
      final at0658 = ScheduleClock.calendar(2026, 10, 9, 6, 58);

      final extResult =
          fmt(previous: oldCode, current: extendedTail, now: at0658);
      expect(
        extResult.shortBody,
        'Початок перенесено: 06:30–09:30 → 08:00–10:30',
      );
      expect(
        extResult.expandedBody,
        contains(
          'Поточне відключення перенесено на 08:00–10:30 (було 06:30–09:30).',
        ),
      );
      expect(extResult.expandedBody.toLowerCase(), isNot(contains('скасовано')));

      final shortResult =
          fmt(previous: oldCode, current: shortenedTail, now: at0658);
      expect(
        shortResult.shortBody,
        'Початок перенесено: 06:30–09:30 → 08:00–09:00',
      );
      expect(
        shortResult.expandedBody,
        contains(
          'Поточне відключення перенесено на 08:00–09:00 (було 06:30–09:30).',
        ),
      );
      expect(
          shortResult.expandedBody.toLowerCase(), isNot(contains('скасовано')));
    });

    test('Given active outage shortened so it already ended before now, reports shortening instead of cancellation', () {
      final oldCode = codeFromHalfHours(rangeSlots(12, 18)); // 06:00-09:00
      final newCode = codeFromHalfHours(rangeSlots(12, 13)); // 06:00-06:30
      final at0658 = ScheduleClock.calendar(2026, 10, 9, 6, 58);

      final result = fmt(previous: oldCode, current: newCode, now: at0658);

      expect(result.shortBody, 'Світло раніше: о 06:30 (було о 09:00)');
      expect(
        result.expandedBody,
        contains('Поточне відключення скорочено до 06:30 (було до 09:00).'),
      );
      expect(result.expandedBody.toLowerCase(), isNot(contains('скасовано')));
    });

    test('Given active outage shifted forward or backward without overlap, reports shift instead of cancellation', () {
      final at0658 = ScheduleClock.calendar(2026, 10, 9, 6, 58);
      final oldCode = codeFromHalfHours(rangeSlots(13, 16)); // 06:30-08:00
      final shiftedForward =
          codeFromHalfHours(rangeSlots(17, 20)); // 08:30-10:00
      final shiftedBackward =
          codeFromHalfHours(rangeSlots(8, 11)); // 04:00-05:30

      final fwdChanges = ScheduleDiffFormatter.diffIntervals(
        oldIntervals: ScheduleDiffFormatter.extractIntervals(
            DailySchedule.fromEncodedString(oldCode)),
        newIntervals: ScheduleDiffFormatter.extractIntervals(
            DailySchedule.fromEncodedString(shiftedForward)),
        nowMinutes: 6 * 60 + 58,
      );
      expect(fwdChanges.single.kind, ScheduleDiffChangeKind.shifted);
      expect(fwdChanges.single.timing, ScheduleChangeTiming.active);

      final fwdResult =
          fmt(previous: oldCode, current: shiftedForward, now: at0658);
      expect(fwdResult.shortBody, 'Перенесено: 06:30–08:00 → 08:30–10:00');
      expect(
        fwdResult.expandedBody,
        contains('Перенесено: 06:30–08:00 → 08:30–10:00'),
      );
      expect(fwdResult.expandedBody.toLowerCase(), isNot(contains('скасовано')));

      final bwdResult =
          fmt(previous: oldCode, current: shiftedBackward, now: at0658);
      expect(bwdResult.shortBody, 'Перенесено: 06:30–08:00 → 04:00–05:30');
      expect(
        bwdResult.expandedBody,
        contains('Перенесено: 06:30–08:00 → 04:00–05:30'),
      );
      expect(bwdResult.expandedBody.toLowerCase(), isNot(contains('скасовано')));
    });

    test('Given active outage split or merged leaving now uncovered, keeps split/merged wording instead of cancellation', () {
      final at0658 = ScheduleClock.calendar(2026, 10, 9, 6, 58);

      final oldSplit = codeFromHalfHours(rangeSlots(13, 24)); // 06:30-12:00
      final newSplit = codeFromHalfHours([
        ...rangeSlots(16, 19), // 08:00-09:30
        ...rangeSlots(21, 24), // 10:30-12:00
      ]);
      final splitChanges = ScheduleDiffFormatter.diffIntervals(
        oldIntervals: ScheduleDiffFormatter.extractIntervals(
            DailySchedule.fromEncodedString(oldSplit)),
        newIntervals: ScheduleDiffFormatter.extractIntervals(
            DailySchedule.fromEncodedString(newSplit)),
        nowMinutes: 6 * 60 + 58,
      );
      expect(splitChanges.single.kind, ScheduleDiffChangeKind.split);
      expect(splitChanges.single.timing, ScheduleChangeTiming.active);

      final splitResult =
          fmt(previous: oldSplit, current: newSplit, now: at0658);
      expect(
        splitResult.shortBody,
        '06:30–12:00 → 08:00–09:30, 10:30–12:00',
      );
      expect(
        splitResult.expandedBody,
        contains('Розділено: 06:30–12:00 → 08:00–09:30, 10:30–12:00'),
      );
      expect(
          splitResult.expandedBody.toLowerCase(), isNot(contains('скасовано')));

      final oldMerged = codeFromHalfHours([
        ...rangeSlots(13, 16), // 06:30-08:00
        ...rangeSlots(18, 20), // 09:00-10:00
      ]);
      final newMerged = codeFromHalfHours(rangeSlots(15, 20)); // 07:30-10:00
      final mergedChanges = ScheduleDiffFormatter.diffIntervals(
        oldIntervals: ScheduleDiffFormatter.extractIntervals(
            DailySchedule.fromEncodedString(oldMerged)),
        newIntervals: ScheduleDiffFormatter.extractIntervals(
            DailySchedule.fromEncodedString(newMerged)),
        nowMinutes: 6 * 60 + 58,
      );
      expect(mergedChanges.single.kind, ScheduleDiffChangeKind.merged);
      expect(mergedChanges.single.timing, ScheduleChangeTiming.active);

      final mergedResult =
          fmt(previous: oldMerged, current: newMerged, now: at0658);
      expect(
        mergedResult.shortBody,
        '06:30–08:00, 09:00–10:00 → 07:30–10:00',
      );
      expect(
        mergedResult.expandedBody,
        contains("Об'єднано: 06:30–08:00, 09:00–10:00 → 07:30–10:00"),
      );
      expect(
          mergedResult.expandedBody.toLowerCase(), isNot(contains('скасовано')));
    });

    test('Given reminderCorrection and postponed active outage, expandedBody stays consistent without cancellation', () {
      final oldCode = codeFromHalfHours(rangeSlots(13, 19)); // 06:30-09:30
      final newCode = codeFromHalfHours(rangeSlots(16, 19)); // 08:00-09:30
      final at0658 = ScheduleClock.calendar(2026, 10, 9, 6, 58);

      final result = fmt(
        previous: oldCode,
        current: newCode,
        now: at0658,
        reminderCorrection: 'Відключення перенесено з 06:30 на 08:00.',
      );

      expect(result.shortBody, 'Відключення перенесено з 06:30 на 08:00.');
      expect(
        result.expandedBody,
        'Відключення перенесено з 06:30 на 08:00.\n'
        'Поточне відключення перенесено на 08:00–09:30 (було 06:30–09:30).\n'
        'Усього без світла: 1.5 год (було 3 год)',
      );
      expect(result.expandedBody.toLowerCase(), isNot(contains('скасовано')));
    });

    test('Given mass rewrite with postponed active outage, neither shortBody nor expandedBody claims cancellation', () {
      final oldCode = codeFromHalfHours([
        ...rangeSlots(13, 19), // 06:30-09:30
        ...rangeSlots(22, 24), // 11:00-12:00
        ...rangeSlots(28, 30), // 14:00-15:00
        ...rangeSlots(36, 38), // 18:00-19:00
      ]);
      final newCode = codeFromHalfHours([
        ...rangeSlots(16, 19), // 08:00-09:30 (postponed)
        ...rangeSlots(22, 26), // 11:00-13:00
        ...rangeSlots(28, 32), // 14:00-16:00
        ...rangeSlots(36, 40), // 18:00-20:00
      ]);
      final at0658 = ScheduleClock.calendar(2026, 10, 9, 6, 58);

      final result = fmt(previous: oldCode, current: newCode, now: at0658);

      expect(result.shortBody, 'Початок перенесено на 08:00 (було з 06:30)');
      expect(
        result.expandedBody,
        startsWith(
          'Поточне відключення перенесено на 08:00–09:30 (було 06:30–09:30).\n',
        ),
      );
      expect(result.expandedBody.toLowerCase(), isNot(contains('скасовано')));
    });

    test('Given mixed past and upcoming changes, surfaces upcoming first and notes past', () {
      final oldCode = codeFromHalfHours([
        ...rangeSlots(16, 20), // 08:00-10:00 (past at 15:00)
        ...rangeSlots(36, 40), // 18:00-20:00 (upcoming at 15:00)
      ]);
      final newCode = codeFromHalfHours([
        ...rangeSlots(16, 18), // 08:00-09:00 (past changed)
        ...rangeSlots(36, 42), // 18:00-21:00 (upcoming changed)
      ]);

      final result = fmt(
        previous: oldCode,
        current: newCode,
        now: ScheduleClock.calendar(2026, 10, 9, 15, 0),
      );

      expect(result.isPastOnly, isFalse);
      expect(result.shortBody, '18:00–20:00 → 18:00–21:00');
      expect(result.expandedBody, contains('18:00–20:00 → 18:00–21:00'));
      expect(result.expandedBody, contains('Також оновлено минулі години.'));
    });

    test('Given past-only change when formatted explicitly, flags isPastOnly and explains no upcoming impact', () {
      final oldCode = codeFromHalfHours([
        ...rangeSlots(16, 20), // 08:00-10:00
        ...rangeSlots(36, 40), // 18:00-20:00
      ]);
      final newCode = codeFromHalfHours([
        ...rangeSlots(16, 18), // 08:00-09:00
        ...rangeSlots(36, 40), // 18:00-20:00 unchanged
      ]);

      final result = fmt(
        previous: oldCode,
        current: newCode,
        now: ScheduleClock.calendar(2026, 10, 9, 15, 0),
      );

      expect(result.isPastOnly, isTrue);
      expect(result.title, 'Сьогодні: зміни у минулих годинах');
      expect(result.shortBody, '08:00–10:00 → 08:00–09:00 (надалі без змін)');
      expect(result.expandedBody, contains('Надалі графік без змін.'));
    });

    test('Given tomorrow publication, lists planned intervals or outage-free status', () {
      final withOutages = codeFromHalfHours([
        ...rangeSlots(12, 18), // 06:00-09:00
        ...rangeSlots(30, 36), // 15:00-18:00
      ]);
      final pub = fmt(
        current: withOutages,
        dayType: 'tomorrow',
        date: '2026-10-10',
        published: true,
        absoluteDate: true,
      );
      expect(pub.title, 'Опубліковано графік на 10.10.2026');
      expect(pub.title.toLowerCase(), isNot(contains('завтра')));
      expect(pub.shortBody, 'Без світла (6 год): 06:00–09:00, 15:00–18:00');
      expect(pub.expandedBody, 'Без світла (6 год):\n06:00–09:00, 15:00–18:00');

      final clearPub = fmt(
        current: '0' * 24,
        dayType: 'tomorrow',
        date: '2026-10-10',
        published: true,
        absoluteDate: false,
      );
      expect(clearPub.title, 'Графік на завтра: без відключень');
      expect(clearPub.shortBody, 'Відключень не заплановано.');
    });

    test('Given grey-zone maybe-only change, describes possible outages explicitly', () {
      final oldCode = '0' * 24;
      final newCode = codeFromHalfHours(const [], maybeSlots: rangeSlots(28, 32));

      final result = fmt(previous: oldCode, current: newCode);

      expect(result.title, 'Сьогодні: оновлено можливі відключення');
      expect(result.shortBody, 'Можливі: 14:00–16:00');
      expect(result.expandedBody, 'Можливі відключення: 14:00–16:00');
    });

    test('Given reminderCorrection, places it as shortBody and top line while keeping remaining context', () {
      final oldCode = codeFromHalfHours(rangeSlots(30, 34)); // 15:00-17:00
      final newCode = codeFromHalfHours(rangeSlots(36, 40)); // 18:00-20:00

      final result = fmt(
        previous: oldCode,
        current: newCode,
        reminderCorrection: 'Відключення перенесено з 15:00 на 18:00.',
      );

      expect(result.shortBody, 'Відключення перенесено з 15:00 на 18:00.');
      expect(
        result.expandedBody,
        startsWith('Відключення перенесено з 15:00 на 18:00.\n'),
      );
      expect(result.expandedBody, contains('15:00–17:00 → 18:00–20:00'));
    });

    test('Given includeGroup=true, appends formatted group name to title', () {
      final oldCode = codeFromHalfHours(rangeSlots(28, 36));
      final newCode = codeFromHalfHours(rangeSlots(28, 32));

      final result =
          fmt(previous: oldCode, current: newCode, includeGroup: true);

      expect(result.title, 'Сьогодні: світла +2 год (Група 2.1)');
    });
  });

  group('Tier C — isPastOnlyChange exact boundary semantics', () {
    test('slot ending exactly at now is past; active slot ending after now is NOT past', () {
      // Slot 27 = 13:30-14:00, slot 28 = 14:00-14:30.
      final base = '0' * 24;
      final changed1330 = codeFromHalfHours([27]); // 13:30-14:00
      final changed1400 = codeFromHalfHours([28]); // 14:00-14:30

      final at1359 = ScheduleClock.calendar(2026, 10, 9, 13, 59);
      final at1400 = ScheduleClock.calendar(2026, 10, 9, 14, 0);
      final at1429 = ScheduleClock.calendar(2026, 10, 9, 14, 29);
      final at1430 = ScheduleClock.calendar(2026, 10, 9, 14, 30);

      expect(
        ScheduleDiffFormatter.isPastOnlyChange(
          previousHash: base,
          currentHash: changed1330,
          targetDate: targetDate,
          now: at1359,
        ),
        isFalse,
      );
      expect(
        ScheduleDiffFormatter.isPastOnlyChange(
          previousHash: base,
          currentHash: changed1330,
          targetDate: targetDate,
          now: at1400,
        ),
        isTrue,
      );
      expect(
        ScheduleDiffFormatter.isPastOnlyChange(
          previousHash: base,
          currentHash: changed1400,
          targetDate: targetDate,
          now: at1429,
        ),
        isFalse,
      );
      expect(
        ScheduleDiffFormatter.isPastOnlyChange(
          previousHash: base,
          currentHash: changed1400,
          targetDate: targetDate,
          now: at1430,
        ),
        isTrue,
      );
    });

    test('tomorrow or first publication is never past-only', () {
      final oldCode = codeFromHalfHours(rangeSlots(0, 4));
      final newCode = codeFromHalfHours(rangeSlots(0, 6));
      final lateEvening = ScheduleClock.calendar(2026, 10, 9, 23, 55);

      expect(
        ScheduleDiffFormatter.isPastOnlyChange(
          previousHash: oldCode,
          currentHash: newCode,
          targetDate: '2026-10-10',
          now: lateEvening,
        ),
        isFalse,
      );
      expect(
        ScheduleDiffFormatter.isPastOnlyChange(
          previousHash: null,
          currentHash: newCode,
          targetDate: targetDate,
          now: lateEvening,
        ),
        isFalse,
      );
      expect(
        ScheduleDiffFormatter.isPastOnlyChange(
          previousHash: DailySchedule.emptyCode,
          currentHash: newCode,
          targetDate: targetDate,
          now: lateEvening,
        ),
        isFalse,
      );
    });

    test('postponed active start boundary transitions cleanly at 06:29, 06:30, 07:59, and 08:00', () {
      final oldCode = codeFromHalfHours(rangeSlots(13, 19)); // 06:30-09:30
      final newCode = codeFromHalfHours(rangeSlots(16, 19)); // 08:00-09:30

      final at0629 = ScheduleClock.calendar(2026, 10, 9, 6, 29);
      final at0630 = ScheduleClock.calendar(2026, 10, 9, 6, 30);
      final at0759 = ScheduleClock.calendar(2026, 10, 9, 7, 59);
      final at0800 = ScheduleClock.calendar(2026, 10, 9, 8, 0);

      final at0629Result =
          fmt(previous: oldCode, current: newCode, now: at0629);
      final at0630Result =
          fmt(previous: oldCode, current: newCode, now: at0630);
      final at0759Result =
          fmt(previous: oldCode, current: newCode, now: at0759);
      final at0800Result =
          fmt(previous: oldCode, current: newCode, now: at0800);

      expect(at0629Result.isPastOnly, isFalse);
      expect(at0629Result.shortBody, '06:30–09:30 → 08:00–09:30');
      expect(at0630Result.isPastOnly, isFalse);
      expect(at0630Result.shortBody, 'Початок перенесено на 08:00 (було з 06:30)');
      expect(at0759Result.isPastOnly, isFalse);
      expect(at0759Result.shortBody, 'Початок перенесено на 08:00 (було з 06:30)');
      expect(at0800Result.isPastOnly, isTrue);
      expect(
        at0800Result.shortBody,
        '06:30–09:30 → 08:00–09:30 (надалі без змін)',
      );
    });
  });

  group('Tier B — Property-based fuzzing invariants', () {
    test('active cancellation label is emitted only for removed intervals and active details end with period', () {
      final rng = Random(1337);
      const chars = ['0', '1', '2', '3', '4'];
      String randomHash() =>
          List.generate(24, (_) => chars[rng.nextInt(chars.length)]).join();

      for (var i = 0; i < 500; i++) {
        final prev = randomHash();
        final curr = randomHash();
        if (prev == curr) continue;
        final hour = rng.nextInt(24);
        final minute = rng.nextInt(60);
        final nowMinutes = hour * 60 + minute;
        final oldIntervals = ScheduleDiffFormatter.extractIntervals(
            DailySchedule.fromEncodedString(prev));
        final newIntervals = ScheduleDiffFormatter.extractIntervals(
            DailySchedule.fromEncodedString(curr));
        final changes = ScheduleDiffFormatter.diffIntervals(
          oldIntervals: oldIntervals,
          newIntervals: newIntervals,
          nowMinutes: nowMinutes,
        );
        for (final change in changes) {
          if (change.activeShortLabel == 'Поточне відключення скасовано') {
            expect(change.kind, ScheduleDiffChangeKind.removed,
                reason:
                    'False active cancellation for ${change.kind}: ${change.oldIntervals} -> ${change.newIntervals} at $hour:$minute');
            expect(change.newIntervals, isEmpty);
          }
          if (change.activeDetailLabel != null) {
            expect(change.activeDetailLabel, endsWith('.'),
                reason:
                    'activeDetailLabel missing trailing period: ${change.activeDetailLabel}');
          }
        }
      }
    });

    test('300 random schedule transitions stay concise, emoji-free, single-line shortBody', () {
      final rng = Random(42);
      const chars = ['0', '1', '2', '3', '4'];
      String randomHash() =>
          List.generate(24, (_) => chars[rng.nextInt(chars.length)]).join();

      for (var i = 0; i < 300; i++) {
        final prev = randomHash();
        final curr = randomHash();
        if (prev == curr) continue;
        final hour = rng.nextInt(24);
        final minute = rng.nextInt(60);
        final content = fmt(
          previous: prev,
          current: curr,
          now: ScheduleClock.calendar(2026, 10, 9, hour, minute),
          includeGroup: i.isEven,
          dayType: i % 5 == 0 ? 'tomorrow' : 'today',
          date: i % 5 == 0 ? '2026-10-10' : targetDate,
          absoluteDate: i % 3 == 0,
        );

        expect(content.title.trim(), isNotEmpty);
        expect(content.shortBody.trim(), isNotEmpty);
        expect(content.expandedBody.trim(), isNotEmpty);
        expect(content.shortBody, isNot(contains('\n')),
            reason: 'shortBody must be single-line for collapsed Android view');
        expect(_emojiRegex.hasMatch(content.title), isFalse,
            reason: 'Business style forbids decorative emojis in title');
        expect(_emojiRegex.hasMatch(content.shortBody), isFalse,
            reason: 'Business style forbids decorative emojis in shortBody');
        expect(_emojiRegex.hasMatch(content.expandedBody), isFalse,
            reason: 'Business style forbids decorative emojis in expandedBody');
        expect(content.title.length, lessThanOrEqualTo(65),
            reason: 'Title too long: ${content.title}');
        expect(content.shortBody.length, lessThanOrEqualTo(115),
            reason: 'shortBody too long: ${content.shortBody}');
        expect(content.expandedBody.length, lessThanOrEqualTo(320),
            reason: 'expandedBody too long: ${content.expandedBody}');
      }
    });
  });
}
