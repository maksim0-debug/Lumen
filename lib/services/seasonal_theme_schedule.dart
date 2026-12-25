import 'package:flutter/foundation.dart';

/// Calendar schedule, greetings, countdown, and festive wishes for the
/// seasonal Christmas / New Year event (December 25 through January 2).
class SeasonalThemeSchedule {
  const SeasonalThemeSchedule._();

  static const int startMonth = DateTime.december;
  static const int startDay = 25;
  static const int endMonth = DateTime.january;
  static const int endDay = 2;

  /// Curated Ukrainian Christmas wishes (Dec 25 – Dec 27): starlight, coziness,
  /// warmth, and home light.
  static const List<String> christmasWishes = [
    'Бажаємо 24/7 світла, затишку в оселі та найтепліших святкових вечорів.',
    'Нехай гірлянда на вікні світить від розетки, а серце зігріває радість поруч із близькими.',
    'Світлого Різдва та переможного Нового року! Нехай темрява завжди відступає перед світлом.',
    'Навіть у найдовшу зимову ніч світло перемагає. Нехай воно завжди буде поруч із тобою!',
    'Нехай різдвяна зірка освітить твій дім теплом, спокоєм і щирою радістю поруч із найріднішими.',
    'Затишного Різдва! Нехай в оселі пахне хвоєю й кутею, а світло в домі й на душі не згасає ні на мить.',
    'Нехай цього Різдва єдиними іскрами будуть вогники гірлянди, а в домі панують тепло, мир і світло.',
  ];

  /// Curated Ukrainian New Year wishes (Dec 28 – Jan 2): green schedules,
  /// stable voltage, and a bright year ahead.
  static const List<String> newYearWishes = [
    'Нехай у новому році графіки будуть лише зеленими, а павербанки — тільки для подорожей!',
    'Нехай кожна година у твоєму графіку буде світлою, теплою й спокійною.',
    'Затишних свят! Нехай новий рік принесе стабільну напругу, мир і здійснення мрій.',
    'Бажаємо, щоб у новому році застосунок нагадував про себе лише добрими новинами й суцільно зеленим графіком!',
    'Нехай у новому році 230 В тримаються як скеля, акумулятори відпочивають на поличці, а кожен вечір буде світлим!',
    'Нехай із першою хвилиною нового року всі відключення залишаться в минулому, а попереду буде лише світло, тепло й перемога.',
    'Бажаємо у новому році яскравих ідей, стабільної напруги та безперебійного щастя 24 години на добу!',
  ];

  /// Combined pool of all seasonal festive wishes.
  static const List<String> festiveWishes = [
    ...christmasWishes,
    ...newYearWishes,
  ];

  /// Returns true when [now] falls within December 25 .. January 2 (inclusive).
  static bool isNewYearEventActive(DateTime now) {
    return (now.month == startMonth && now.day >= startDay) ||
        (now.month == endMonth && now.day <= endDay);
  }

  /// Returns true when [now] falls on January 1 (New Year's Day).
  static bool isNewYearDay(DateTime now) {
    return now.month == DateTime.january && now.day == 1;
  }

  /// Returns a stable season identifier (e.g. `"2026-2027"`) during the active
  /// holiday window, or `null` outside the window.
  static String? activeNewYearSeasonId(DateTime now) {
    if (!isNewYearEventActive(now)) return null;
    final startYear = now.month == DateTime.december ? now.year : now.year - 1;
    return '$startYear-${startYear + 1}';
  }

  /// Returns the duration remaining until January 1 00:00 of the upcoming year
  /// using wall-clock components (independent of the device's local timezone),
  /// or `null` once January 1 has arrived or outside December.
  static Duration? timeUntilNewYear(DateTime now) {
    if (now.month != DateTime.december) return null;
    final nextYearStart = DateTime.utc(now.year + 1, 1, 1);
    final currentWall = DateTime.utc(
      now.year,
      now.month,
      now.day,
      now.hour,
      now.minute,
      now.second,
    );
    final diff = nextYearStart.difference(currentWall);
    return diff.isNegative ? Duration.zero : diff;
  }

  /// Primary festive headline for the banner and event sheet.
  static String holidayGreeting(DateTime now) {
    if (now.month == DateTime.december && now.day == 25) {
      return 'З Різдвом!';
    }
    if (now.month == DateTime.december && now.day == 31) {
      return 'З наступаючим!';
    }
    if (now.month == DateTime.december && now.day >= 26) {
      return 'Різдвяні свята';
    }
    if (now.month == DateTime.january && now.day <= 2) {
      return 'З Новим ${now.year} роком!';
    }
    return 'Різдвяне світло';
  }

  /// Compact subtitle with live countdown before Jan 1 or New Year wish after.
  static String holidayCountdownSubtitle(DateTime now) {
    if (now.month == DateTime.january && now.day <= 2) {
      return 'Нехай у ${now.year} завжди буде світло';
    }
    final remaining = timeUntilNewYear(now);
    if (remaining != null && isNewYearEventActive(now)) {
      final days = remaining.inDays;
      final hours = remaining.inHours % 24;
      final minutes = remaining.inMinutes % 60;
      if (days > 0) {
        return 'До Нового року: $days дн. $hours год.';
      }
      if (hours > 0) {
        return 'До Нового року: $hours год. $minutes хв.';
      }
      if (minutes > 0) {
        return 'До Нового року: $minutes хв.';
      }
      return 'До Нового року менше хвилини!';
    }
    return 'Святкова зимова тема';
  }

  /// Returns true during the Christmas wish window (December 25 – 27 inclusive).
  static bool isChristmasWishPeriod(DateTime now) {
    return now.month == DateTime.december && now.day >= 25 && now.day <= 27;
  }

  /// Returns the themed wish pool for [now]: Christmas wishes on Dec 25–27
  /// and New Year wishes on Dec 28–Jan 2.
  static List<String> wishesForDate(DateTime now) {
    return isChristmasWishPeriod(now) ? christmasWishes : newYearWishes;
  }

  /// Deterministically picks a daily wish for [now] from the date-appropriate
  /// pool, optionally shifted by [offset].
  static String dailyFestiveWish(DateTime now, {int offset = 0}) {
    final pool = wishesForDate(now);
    final daySeed = now.year * 372 + now.month * 31 + now.day;
    final index = (daySeed + offset) % pool.length;
    return pool[index < 0 ? index + pool.length : index];
  }

  @visibleForTesting
  static String formatSeasonWindowLabel() => '25 груд. – 2 січ.';
}
