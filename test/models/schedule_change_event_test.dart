import 'package:flutter_test/flutter_test.dart';
import 'package:lumen/models/schedule_change_event.dart';
import 'package:lumen/services/schedule_clock.dart';

void main() {
  ScheduleChangeEvent event(String hash, String dayType) => ScheduleChangeEvent(
        group: 'GPV2.1',
        targetDate: dayType == 'today' ? '2026-10-09' : '2026-10-10',
        sourceVersion:
            ScheduleClock.calendar(2026, 10, 9, 12).millisecondsSinceEpoch,
        hash: hash,
        dayType: dayType,
      );

  const durations = <int, String>{
    0: 'Відключень не заплановано.',
    30: 'Без світла (0.5 год):\n00:00–00:30',
    60: 'Без світла (1 год):\n00:00–01:00',
    90: 'Без світла (1.5 год):\n00:00–01:30',
    180: 'Без світла (3 год):\n00:00–03:00',
    240: 'Без світла (4 год):\n00:00–04:00',
    1440: 'Без світла (24 год):\n00:00–24:00',
  };

  for (final dayType in ['today', 'tomorrow']) {
    for (final previousHash in <String?>[null, '9' * 24]) {
      for (final duration in durations.entries) {
        test(
            '$dayType initial publication of ${duration.key} minutes with ${previousHash == null ? 'no baseline' : 'withdrawn baseline'} formats outage hours and intervals',
            () {
          final hours = duration.key ~/ 60;
          final halfHour = duration.key % 60 == 0 ? '' : '2';
          final hash = ('1' * hours + halfHour).padRight(24, '0');
          final publication = event(hash, dayType);
          expect(publication.schedule.totalOutageMinutes, duration.key);
          expect(publication.body(previousHash), duration.value);
        });
      }
    }
  }

  test('half-hour in the second part of an hour formats exact half-hour interval',
      () {
    expect(
      event('3${'0' * 23}', 'today').body(null),
      'Без світла (0.5 год):\n00:30–01:00',
    );
  });

  test('known schedules format exact interval deltas and shifts', () {
    final six = '111111${'0' * 18}';
    final eight = '11111111${'0' * 16}';
    final shiftedSix = '0111111${'0' * 17}';
    expect(
      event(eight, 'today').body(six),
      'Змінено: 00:00–06:00 → 00:00–08:00\nУсього без світла: 8 год (було 6 год)',
    );
    expect(
      event(six, 'today').body(eight),
      'Змінено: 00:00–08:00 → 00:00–06:00\nУсього без світла: 6 год (було 8 год)',
    );
    expect(
      event(shiftedSix, 'today').body(six),
      'Змінено: 00:00–06:00 → 01:00–07:00\nУсього без світла: 6 год (без змін)',
    );
    expect(
      event(shiftedSix, 'tomorrow').body(six),
      'Змінено: 00:00–06:00 → 01:00–07:00\nУсього без світла: 6 год (без змін)',
    );
  });

  test('publication and change titles distinguish today, tomorrow, and delta verdict', () {
    final hash = '1${'0' * 23}';
    final twoHours = '11${'0' * 22}';
    expect(event(hash, 'today').title(published: true),
        'Опубліковано графік на сьогодні (Група 2.1)');
    expect(event(hash, 'tomorrow').title(published: true),
        'Опубліковано графік на завтра (Група 2.1)');
    expect(event(hash, 'today').title(), 'Графік змінено (Група 2.1)');
    expect(event(hash, 'tomorrow').title(),
        'Графік на завтра змінено (Група 2.1)');

    expect(event(hash, 'today').title(published: true, includeGroup: false),
        'Опубліковано графік на сьогодні');
    expect(
        event(hash, 'tomorrow')
            .title(published: true, absoluteDate: true, includeGroup: false),
        'Опубліковано графік на 10.10.2026');
    expect(event(hash, 'today').title(includeGroup: false), 'Графік змінено');
    expect(
        event(hash, 'tomorrow').title(absoluteDate: true, includeGroup: false),
        'Графік на 10.10.2026 змінено');

    expect(
      event(twoHours, 'today')
          .title(previousHash: hash, includeGroup: false),
      'Сьогодні: світла −1 год',
    );
    expect(
      event(twoHours, 'tomorrow')
          .title(previousHash: hash, absoluteDate: true, includeGroup: false),
      '10.10.2026: світла −1 год',
    );
  });
}
