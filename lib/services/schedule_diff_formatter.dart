import 'dart:math' as math;

import '../models/schedule_status.dart';
import '../utils/app_formatters.dart';
import 'schedule_clock.dart';

/// Half-hour interval `[startSlot, endSlot)` within a 24-hour Kyiv schedule day.
class ScheduleInterval {
  final int startSlot;
  final int endSlot;

  const ScheduleInterval(this.startSlot, this.endSlot)
      : assert(startSlot >= 0 && startSlot < 48),
        assert(endSlot > startSlot && endSlot <= 48);

  int get startMinutes => startSlot * 30;
  int get endMinutes => endSlot * 30;
  int get durationMinutes => (endSlot - startSlot) * 30;

  bool overlaps(ScheduleInterval other) =>
      math.max(startSlot, other.startSlot) < math.min(endSlot, other.endSlot);

  bool containsMinute(int minuteOfDay) =>
      minuteOfDay >= startMinutes && minuteOfDay < endMinutes;

  String format() =>
      '${ScheduleDiffFormatter.formatSlot(startSlot)}–${ScheduleDiffFormatter.formatSlot(endSlot)}';

  @override
  bool operator ==(Object other) =>
      other is ScheduleInterval &&
      other.startSlot == startSlot &&
      other.endSlot == endSlot;

  @override
  int get hashCode => Object.hash(startSlot, endSlot);

  @override
  String toString() => format();
}

enum ScheduleDiffChangeKind {
  modified,
  shifted,
  split,
  merged,
  added,
  removed,
  rewritten,
}

enum ScheduleChangeTiming { active, upcoming, past }

class ScheduleIntervalChange {
  final ScheduleDiffChangeKind kind;
  final List<ScheduleInterval> oldIntervals;
  final List<ScheduleInterval> newIntervals;
  final ScheduleChangeTiming timing;
  final String? activeShortLabel;
  final String? activeDetailLabel;

  const ScheduleIntervalChange({
    required this.kind,
    required this.oldIntervals,
    required this.newIntervals,
    required this.timing,
    this.activeShortLabel,
    this.activeDetailLabel,
  });

  int get sortStartSlot {
    var minSlot = 48;
    for (final interval in oldIntervals) {
      if (interval.startSlot < minSlot) minSlot = interval.startSlot;
    }
    for (final interval in newIntervals) {
      if (interval.startSlot < minSlot) minSlot = interval.startSlot;
    }
    return minSlot;
  }

  String formatShort() {
    if (activeShortLabel != null) return activeShortLabel!;
    switch (kind) {
      case ScheduleDiffChangeKind.modified:
        return '${oldIntervals.single.format()} → ${newIntervals.single.format()}';
      case ScheduleDiffChangeKind.shifted:
        return 'Перенесено: ${oldIntervals.single.format()} → ${newIntervals.single.format()}';
      case ScheduleDiffChangeKind.split:
        return '${oldIntervals.single.format()} → ${_joinIntervals(newIntervals)}';
      case ScheduleDiffChangeKind.merged:
        return '${_joinIntervals(oldIntervals)} → ${newIntervals.single.format()}';
      case ScheduleDiffChangeKind.added:
        return 'Додано: ${newIntervals.single.format()}';
      case ScheduleDiffChangeKind.removed:
        return 'Скасовано: ${oldIntervals.single.format()}';
      case ScheduleDiffChangeKind.rewritten:
        return 'Оновлено графік';
    }
  }

  String formatDetail({bool prefixed = true}) {
    if (activeDetailLabel != null) return activeDetailLabel!;
    switch (kind) {
      case ScheduleDiffChangeKind.modified:
        final core =
            '${oldIntervals.single.format()} → ${newIntervals.single.format()}';
        return prefixed ? 'Змінено: $core' : core;
      case ScheduleDiffChangeKind.shifted:
        return 'Перенесено: ${oldIntervals.single.format()} → ${newIntervals.single.format()}';
      case ScheduleDiffChangeKind.split:
        final core =
            '${oldIntervals.single.format()} → ${_joinIntervals(newIntervals)}';
        return prefixed ? 'Розділено: $core' : core;
      case ScheduleDiffChangeKind.merged:
        final core =
            '${_joinIntervals(oldIntervals)} → ${newIntervals.single.format()}';
        return prefixed ? "Об'єднано: $core" : core;
      case ScheduleDiffChangeKind.added:
        return 'Додано: ${newIntervals.single.format()}';
      case ScheduleDiffChangeKind.removed:
        return 'Скасовано: ${oldIntervals.single.format()}';
      case ScheduleDiffChangeKind.rewritten:
        return 'Оновлено: ${_joinIntervals(newIntervals)}';
    }
  }

  static String _joinIntervals(List<ScheduleInterval> intervals) =>
      intervals.map((i) => i.format()).join(', ');
}

/// Formatted notification payload supporting both collapsed (single-line) and
/// expanded (BigTextStyle / Windows Toast) presentation.
class ScheduleNotificationContent {
  final String title;
  final String shortBody;
  final String expandedBody;
  final String? subText;
  final bool isPastOnly;

  const ScheduleNotificationContent({
    required this.title,
    required this.shortBody,
    required this.expandedBody,
    this.subText,
    required this.isPastOnly,
  });
}

/// Pure-Dart interval diff engine and notification copy formatter for DTEK
/// 24-hour (48 half-hour slot) outage schedules.
class ScheduleDiffFormatter {
  static const int _maxDetailedChanges = 3;
  static const int _maxListedIntervals = 5;
  static const int _maxShiftGapSlots = 8; // 4 hours

  static String formatSlot(int slot) => AppFormatters.formatTime(slot * 30);

  /// Extracts maximal contiguous intervals of [target] status from 48 slots.
  static List<ScheduleInterval> extractIntervals(
    DailySchedule schedule, {
    SlotStatus target = SlotStatus.off,
  }) {
    if (schedule.isEmpty) return const [];
    final slots = schedule.toSlots();
    final result = <ScheduleInterval>[];
    var i = 0;
    while (i < slots.length) {
      if (slots[i] != target) {
        i++;
        continue;
      }
      var j = i + 1;
      while (j < slots.length && slots[j] == target) {
        j++;
      }
      result.add(ScheduleInterval(i, j));
      i = j;
    }
    return result;
  }

  /// Returns true when [previousHash] and [currentHash] are valid schedules for
  /// [targetDate] and every changed 30-minute slot ended at or before [now]
  /// (evaluated in Kyiv time). Tomorrow or first-publication events are never
  /// considered past-only.
  static bool isPastOnlyChange({
    required String? previousHash,
    required String currentHash,
    required String targetDate,
    required DateTime now,
  }) {
    if (previousHash == null ||
        previousHash == DailySchedule.emptyCode ||
        currentHash == DailySchedule.emptyCode ||
        !DailySchedule.isValidCode(previousHash) ||
        !DailySchedule.isValidCode(currentHash)) {
      return false;
    }
    final localNow = ScheduleClock.from(now);
    final todayKey = AppFormatters.formatDateKey(localNow);
    if (targetDate != todayKey) {
      return false;
    }
    final nowMinutes = localNow.hour * 60 + localNow.minute;
    final oldSlots = DailySchedule.fromEncodedString(previousHash).toSlots();
    final newSlots = DailySchedule.fromEncodedString(currentHash).toSlots();
    var hasDiff = false;
    for (var i = 0; i < oldSlots.length; i++) {
      if (oldSlots[i] == newSlots[i]) continue;
      hasDiff = true;
      final slotEndMinutes = (i + 1) * 30;
      if (slotEndMinutes > nowMinutes) {
        return false;
      }
    }
    return hasDiff;
  }

  /// Formats a schedule publication or change notification in a concise,
  /// business-like Ukrainian style without decorative emojis.
  static ScheduleNotificationContent format({
    required DailySchedule currentSchedule,
    required String group,
    required String dayType,
    required String targetDate,
    String? previousHash,
    bool published = false,
    bool absoluteDate = false,
    bool includeGroup = false,
    bool includeRegion = false,
    int? sourceVersion,
    DateTime? now,
    String? reminderCorrection,
  }) {
    final isPublished = published ||
        previousHash == null ||
        previousHash == DailySchedule.emptyCode ||
        !DailySchedule.isValidCode(previousHash);
    final dayLabel = _dayLabel(dayType, targetDate, absoluteDate: absoluteDate);
    final groupSuffix = _groupSuffix(
      group,
      includeGroup: includeGroup,
      includeRegion: includeRegion,
    );
    final subText = _formatSubText(sourceVersion);

    if (isPublished) {
      return _formatPublication(
        schedule: currentSchedule,
        dayLabel: dayLabel,
        dayType: dayType,
        targetDate: targetDate,
        absoluteDate: absoluteDate,
        groupSuffix: groupSuffix,
        subText: subText,
      );
    }

    final previousSchedule = DailySchedule.fromEncodedString(previousHash);
    final localNow = now == null ? null : ScheduleClock.from(now);
    final isToday = localNow != null &&
        AppFormatters.formatDateKey(localNow) == targetDate;
    final nowMinutes = isToday ? localNow.hour * 60 + localNow.minute : null;

    final pastOnly = isToday &&
        isPastOnlyChange(
          previousHash: previousHash,
          currentHash: currentSchedule.scheduleHash,
          targetDate: targetDate,
          now: now!,
        );

    final oldMinutes = previousSchedule.totalOutageMinutes;
    final newMinutes = currentSchedule.totalOutageMinutes;
    final deltaMinutes = newMinutes - oldMinutes;
    final oldOff = extractIntervals(previousSchedule, target: SlotStatus.off);
    final newOff = extractIntervals(currentSchedule, target: SlotStatus.off);
    final oldMaybe =
        extractIntervals(previousSchedule, target: SlotStatus.maybe);
    final newMaybe =
        extractIntervals(currentSchedule, target: SlotStatus.maybe);

    // Case 1: All outages cancelled (was >0, now 0).
    if (oldOff.isNotEmpty && newOff.isEmpty) {
      final title = '$dayLabel: усі відключення скасовано$groupSuffix';
      final oldHours = AppFormatters.formatHours(oldMinutes);
      final shortBody = reminderCorrection ??
          'Світло весь день (було $oldHours год без світла)';
      final expandedBody = reminderCorrection != null
          ? '$reminderCorrection\nУсі відключення скасовано (було $oldHours год без світла).'
          : 'Усі відключення скасовано.\nСвітло весь день (було $oldHours год без світла).';
      return ScheduleNotificationContent(
        title: title,
        shortBody: shortBody,
        expandedBody: expandedBody,
        subText: subText,
        isPastOnly: pastOnly,
      );
    }

    // Case 2: First outages added on a previously outage-free day.
    if (oldOff.isEmpty && newOff.isNotEmpty) {
      final newHours = AppFormatters.formatHours(newMinutes);
      final title = '$dayLabel: додано відключення ($newHours год)$groupSuffix';
      final intervalsText = _formatIntervalList(newOff);
      final shortBody = reminderCorrection ?? 'Без світла: $intervalsText';
      final expandedLines = <String>[
        if (reminderCorrection != null) reminderCorrection,
        'Додано відключення: $intervalsText',
        'Усього без світла: $newHours год',
      ];
      return ScheduleNotificationContent(
        title: title,
        shortBody: shortBody,
        expandedBody: expandedLines.join('\n'),
        subText: subText,
        isPastOnly: pastOnly,
      );
    }

    // Compute structured interval changes for guaranteed outages.
    final changes = diffIntervals(
      oldIntervals: oldOff,
      newIntervals: newOff,
      nowMinutes: nowMinutes,
    );

    // Case 3: Guaranteed outages identical, only grey-zone (maybe) changed.
    if (changes.isEmpty) {
      return _formatMaybeOnlyChange(
        oldMaybe: oldMaybe,
        newMaybe: newMaybe,
        dayLabel: dayLabel,
        groupSuffix: groupSuffix,
        subText: subText,
        pastOnly: pastOnly,
        reminderCorrection: reminderCorrection,
      );
    }

    // Case 4: Past-only change (only shown if user opted into past notifications).
    if (pastOnly) {
      final title = '$dayLabel: зміни у минулих годинах$groupSuffix';
      final first = changes.first.formatShort();
      final shortBody = changes.length == 1
          ? '$first (надалі без змін)'
          : '${_pluralChanges(changes.length)} у минулих годинах (надалі без змін)';
      final detailLines = <String>['Зміни торкнулися лише минулих годин:'];
      if (changes.length <= _maxDetailedChanges) {
        for (final change in changes) {
          detailLines.add('• ${change.formatDetail(prefixed: false)}');
        }
      } else {
        detailLines.add('Оновлено ${_pluralIntervals(changes.length)}.');
      }
      detailLines.add('Надалі графік без змін.');
      return ScheduleNotificationContent(
        title: title,
        shortBody: reminderCorrection ?? shortBody,
        expandedBody: reminderCorrection != null
            ? '$reminderCorrection\n${detailLines.join('\n')}'
            : detailLines.join('\n'),
        subText: subText,
        isPastOnly: true,
      );
    }

    final title = _buildChangeTitle(
      dayLabel: dayLabel,
      deltaMinutes: deltaMinutes,
      groupSuffix: groupSuffix,
    );
    final summaryLine = _buildTotalSummary(
      oldMinutes: oldMinutes,
      newMinutes: newMinutes,
    );

    // Separate active/upcoming changes from past changes when today.
    final relevant = changes
        .where((c) => c.timing != ScheduleChangeTiming.past)
        .toList();
    final pastCount = changes.length - relevant.length;
    final displayChanges = relevant.isNotEmpty ? relevant : changes;
    final hasComplexRewrite = displayChanges
        .any((c) => c.kind == ScheduleDiffChangeKind.rewritten);

    // Case 5: Single clear change (most frequent real-world case).
    if (displayChanges.length == 1 && !hasComplexRewrite) {
      final change = displayChanges.single;
      final baseShort = change.formatShort();
      final shortBody = reminderCorrection ?? baseShort;
      final lines = <String>[];
      if (reminderCorrection != null) {
        lines.add(reminderCorrection);
        if (!reminderCorrection.contains(change.formatShort())) {
          lines.add(change.formatDetail());
        }
      } else {
        lines.add(change.formatDetail());
      }
      if (change.kind == ScheduleDiffChangeKind.removed &&
          newOff.isNotEmpty &&
          newOff.length <= 3) {
        lines.add(
          'Залишилось: ${_formatIntervalList(newOff)} (${AppFormatters.formatHours(newMinutes)} год)',
        );
      } else {
        lines.add(summaryLine);
      }
      if (pastCount > 0) {
        lines.add('Також оновлено минулі години.');
      }
      return ScheduleNotificationContent(
        title: title,
        shortBody: shortBody,
        expandedBody: lines.join('\n'),
        subText: subText,
        isPastOnly: false,
      );
    }

    // Case 6: 2–3 changes without complex rewrite -> crisp bullet list.
    if (displayChanges.length <= _maxDetailedChanges && !hasComplexRewrite) {
      final remainingCount = displayChanges.length - 1;
      final shortBody = reminderCorrection ??
          '${_pluralChanges(displayChanges.length)}: ${displayChanges.first.formatShort()} та ще $remainingCount';
      final lines = <String>[
        if (reminderCorrection != null) reminderCorrection,
        for (final change in displayChanges)
          '• ${change.formatDetail(prefixed: false)}',
        summaryLine,
        if (pastCount > 0) 'Також оновлено минулі години.',
      ];
      return ScheduleNotificationContent(
        title: title,
        shortBody: shortBody,
        expandedBody: lines.join('\n'),
        subText: subText,
        isPastOnly: false,
      );
    }

    // Case 7: Mass rewrite (4+ changes or overlapping cluster) -> show clean new schedule!
    final newHours = AppFormatters.formatHours(newMinutes);
    final oldHours = AppFormatters.formatHours(oldMinutes);
    final activeLead = displayChanges.first.activeShortLabel;
    final shortBody = reminderCorrection ??
        activeLead ??
        'Оновлено ${_pluralIntervals(displayChanges.length)} · без світла $newHours год';
    final intervalsText = _formatIntervalList(newOff);
    final lines = <String>[
      if (reminderCorrection != null) reminderCorrection,
      if (activeLead != null && reminderCorrection == null)
        displayChanges.first.formatDetail(),
      'Новий графік ($newHours год, було $oldHours год):',
      intervalsText,
    ];
    return ScheduleNotificationContent(
      title: title,
      shortBody: shortBody,
      expandedBody: lines.join('\n'),
      subText: subText,
      isPastOnly: false,
    );
  }

  /// Matches [oldIntervals] against [newIntervals] into semantic change items
  /// sorted by urgency (active first, then upcoming chronologically, then past).
  static List<ScheduleIntervalChange> diffIntervals({
    required List<ScheduleInterval> oldIntervals,
    required List<ScheduleInterval> newIntervals,
    int? nowMinutes,
  }) {
    final oldSet = oldIntervals.toSet();
    final newSet = newIntervals.toSet();
    final remOld =
        oldIntervals.where((interval) => !newSet.contains(interval)).toList();
    final remNew =
        newIntervals.where((interval) => !oldSet.contains(interval)).toList();

    if (remOld.isEmpty && remNew.isEmpty) return const [];

    // Connected components over overlap graph between remOld and remNew.
    final visitedOld = List<bool>.filled(remOld.length, false);
    final visitedNew = List<bool>.filled(remNew.length, false);
    final unmatchedOld = <ScheduleInterval>[];
    final unmatchedNew = <ScheduleInterval>[];
    final changes = <ScheduleIntervalChange>[];

    for (var i = 0; i < remOld.length; i++) {
      if (visitedOld[i]) continue;
      final compOld = <ScheduleInterval>[];
      final compNew = <ScheduleInterval>[];
      final oldQueue = <int>[i];
      visitedOld[i] = true;

      while (oldQueue.isNotEmpty) {
        final oIdx = oldQueue.removeLast();
        final oVal = remOld[oIdx];
        compOld.add(oVal);
        for (var j = 0; j < remNew.length; j++) {
          if (visitedNew[j]) continue;
          if (oVal.overlaps(remNew[j])) {
            visitedNew[j] = true;
            compNew.add(remNew[j]);
            for (var k = 0; k < remOld.length; k++) {
              if (!visitedOld[k] && remOld[k].overlaps(remNew[j])) {
                visitedOld[k] = true;
                oldQueue.add(k);
              }
            }
          }
        }
      }

      if (compNew.isEmpty) {
        unmatchedOld.addAll(compOld);
      } else {
        compOld.sort((a, b) => a.startSlot.compareTo(b.startSlot));
        compNew.sort((a, b) => a.startSlot.compareTo(b.startSlot));
        final kind = compOld.length == 1 && compNew.length == 1
            ? ScheduleDiffChangeKind.modified
            : compOld.length == 1
                ? ScheduleDiffChangeKind.split
                : compNew.length == 1
                    ? ScheduleDiffChangeKind.merged
                    : ScheduleDiffChangeKind.rewritten;
        changes.add(_buildChange(kind, compOld, compNew, nowMinutes));
      }
    }

    for (var j = 0; j < remNew.length; j++) {
      if (!visitedNew[j]) unmatchedNew.add(remNew[j]);
    }

    // Detect clean 1-to-1 non-overlapping shift.
    if (unmatchedOld.length == 1 && unmatchedNew.length == 1) {
      final oldOne = unmatchedOld.single;
      final newOne = unmatchedNew.single;
      final gapSlots = oldOne.endSlot <= newOne.startSlot
          ? newOne.startSlot - oldOne.endSlot
          : oldOne.startSlot - newOne.endSlot;
      if (oldOne.durationMinutes == newOne.durationMinutes ||
          gapSlots <= _maxShiftGapSlots) {
        changes.add(_buildChange(
          ScheduleDiffChangeKind.shifted,
          [oldOne],
          [newOne],
          nowMinutes,
        ));
        unmatchedOld.clear();
        unmatchedNew.clear();
      }
    }

    for (final oldOne in unmatchedOld) {
      changes.add(_buildChange(
          ScheduleDiffChangeKind.removed, [oldOne], const [], nowMinutes));
    }
    for (final newOne in unmatchedNew) {
      changes.add(_buildChange(
          ScheduleDiffChangeKind.added, const [], [newOne], nowMinutes));
    }

    changes.sort((a, b) {
      final timingOrder = a.timing.index.compareTo(b.timing.index);
      if (timingOrder != 0) return timingOrder;
      return a.sortStartSlot.compareTo(b.sortStartSlot);
    });
    return changes;
  }

  static ScheduleIntervalChange _buildChange(
    ScheduleDiffChangeKind kind,
    List<ScheduleInterval> oldIntervals,
    List<ScheduleInterval> newIntervals,
    int? nowMinutes,
  ) {
    if (nowMinutes == null) {
      return ScheduleIntervalChange(
        kind: kind,
        oldIntervals: oldIntervals,
        newIntervals: newIntervals,
        timing: ScheduleChangeTiming.upcoming,
      );
    }

    // Determine exact changed slots within this component to classify timing.
    final changedSlots = <int>{};
    for (var slot = 0; slot < 48; slot++) {
      final inOld =
          oldIntervals.any((iv) => slot >= iv.startSlot && slot < iv.endSlot);
      final inNew =
          newIntervals.any((iv) => slot >= iv.startSlot && slot < iv.endSlot);
      if (inOld != inNew) changedSlots.add(slot);
    }
    final allChangedInPast = changedSlots.isNotEmpty &&
        changedSlots.every((slot) => (slot + 1) * 30 <= nowMinutes);
    if (allChangedInPast) {
      return ScheduleIntervalChange(
        kind: kind,
        oldIntervals: oldIntervals,
        newIntervals: newIntervals,
        timing: ScheduleChangeTiming.past,
      );
    }

    // Check whether this change directly affects an outage active right now.
    final activeOld =
        oldIntervals.where((iv) => iv.containsMinute(nowMinutes)).toList();
    final activeNew =
        newIntervals.where((iv) => iv.containsMinute(nowMinutes)).toList();

    ScheduleIntervalChange buildActiveEndChange(
      ScheduleInterval oldIv,
      ScheduleInterval newIv,
    ) {
      final oldEnd = formatSlot(oldIv.endSlot);
      final newEnd = formatSlot(newIv.endSlot);
      final extended = newIv.endSlot > oldIv.endSlot;
      return ScheduleIntervalChange(
        kind: kind,
        oldIntervals: oldIntervals,
        newIntervals: newIntervals,
        timing: ScheduleChangeTiming.active,
        activeShortLabel: extended
            ? 'Поточне продовжено до $newEnd (було до $oldEnd)'
            : 'Світло раніше: о $newEnd (було о $oldEnd)',
        activeDetailLabel: extended
            ? 'Поточне відключення продовжено до $newEnd (було до $oldEnd).'
            : 'Поточне відключення скорочено до $newEnd (було до $oldEnd).',
      );
    }

    if (activeOld.isNotEmpty || activeNew.isNotEmpty) {
      if (activeOld.length == 1 && activeNew.length == 1) {
        final oldIv = activeOld.single;
        final newIv = activeNew.single;
        if (oldIv.endSlot != newIv.endSlot) {
          return buildActiveEndChange(oldIv, newIv);
        }
      } else if (activeOld.length == 1 && activeNew.isEmpty) {
        final oldIv = activeOld.single;
        final oldEnd = formatSlot(oldIv.endSlot);
        if (kind == ScheduleDiffChangeKind.removed) {
          return ScheduleIntervalChange(
            kind: kind,
            oldIntervals: oldIntervals,
            newIntervals: newIntervals,
            timing: ScheduleChangeTiming.active,
            activeShortLabel: 'Поточне відключення скасовано',
            activeDetailLabel:
                'Поточне відключення скасовано (мало тривати до $oldEnd).',
          );
        }
        if (kind == ScheduleDiffChangeKind.modified &&
            oldIntervals.length == 1 &&
            newIntervals.length == 1) {
          final newIv = newIntervals.single;
          if (newIv.startMinutes > nowMinutes) {
            final oldStart = formatSlot(oldIv.startSlot);
            final newStart = formatSlot(newIv.startSlot);
            return ScheduleIntervalChange(
              kind: kind,
              oldIntervals: oldIntervals,
              newIntervals: newIntervals,
              timing: ScheduleChangeTiming.active,
              activeShortLabel: newIv.endSlot == oldIv.endSlot
                  ? 'Початок перенесено на $newStart (було з $oldStart)'
                  : 'Початок перенесено: ${oldIv.format()} → ${newIv.format()}',
              activeDetailLabel:
                  'Поточне відключення перенесено на ${newIv.format()} (було ${oldIv.format()}).',
            );
          }
          if (newIv.endMinutes <= nowMinutes) {
            return buildActiveEndChange(oldIv, newIv);
          }
        }
        // Keep modified/shifted/split/merged/rewritten components prioritized
        // as active using their semantic diff copy instead of claiming cancel.
        return ScheduleIntervalChange(
          kind: kind,
          oldIntervals: oldIntervals,
          newIntervals: newIntervals,
          timing: ScheduleChangeTiming.active,
        );
      } else if (activeOld.isEmpty && activeNew.length == 1) {
        final newIv = activeNew.single;
        final newEnd = formatSlot(newIv.endSlot);
        return ScheduleIntervalChange(
          kind: kind,
          oldIntervals: oldIntervals,
          newIntervals: newIntervals,
          timing: ScheduleChangeTiming.active,
          activeShortLabel: 'Відключення зараз: до $newEnd',
          activeDetailLabel: 'Зараз відключення: ${newIv.format()}.',
        );
      }
    }

    return ScheduleIntervalChange(
      kind: kind,
      oldIntervals: oldIntervals,
      newIntervals: newIntervals,
      timing: ScheduleChangeTiming.upcoming,
    );
  }

  static ScheduleNotificationContent _formatPublication({
    required DailySchedule schedule,
    required String dayLabel,
    required String dayType,
    required String targetDate,
    required bool absoluteDate,
    required String groupSuffix,
    required String? subText,
  }) {
    final outages = extractIntervals(schedule, target: SlotStatus.off);
    final minutes = schedule.totalOutageMinutes;
    final dateWord = switch ((dayType == 'tomorrow', absoluteDate)) {
      (true, true) => AppFormatters.formatDate(DateTime.parse(targetDate)),
      (true, false) => 'завтра',
      (false, _) => 'сьогодні',
    };

    if (outages.isEmpty) {
      final title = 'Графік на $dateWord: без відключень$groupSuffix';
      const body = 'Відключень не заплановано.';
      return ScheduleNotificationContent(
        title: title,
        shortBody: body,
        expandedBody: body,
        subText: subText,
        isPastOnly: false,
      );
    }

    final hours = AppFormatters.formatHours(minutes);
    final title = 'Опубліковано графік на $dateWord$groupSuffix';
    final intervalsText = _formatIntervalList(outages);
    final shortBody = outages.length <= 2
        ? 'Без світла ($hours год): $intervalsText'
        : 'Заплановано $hours год без світла (${_pluralIntervals(outages.length)})';
    final expandedBody =
        'Без світла ($hours год):\n$intervalsText';
    return ScheduleNotificationContent(
      title: title,
      shortBody: shortBody,
      expandedBody: expandedBody,
      subText: subText,
      isPastOnly: false,
    );
  }

  static ScheduleNotificationContent _formatMaybeOnlyChange({
    required List<ScheduleInterval> oldMaybe,
    required List<ScheduleInterval> newMaybe,
    required String dayLabel,
    required String groupSuffix,
    required String? subText,
    required bool pastOnly,
    required String? reminderCorrection,
  }) {
    if (pastOnly) {
      final title = '$dayLabel: зміни у минулих годинах$groupSuffix';
      const body = 'Оновлено можливі відключення у минулих годинах.';
      return ScheduleNotificationContent(
        title: title,
        shortBody: reminderCorrection ?? body,
        expandedBody: reminderCorrection != null ? '$reminderCorrection\n$body' : body,
        subText: subText,
        isPastOnly: true,
      );
    }
    final title = '$dayLabel: оновлено можливі відключення$groupSuffix';
    String shortBody;
    String expandedBody;
    if (newMaybe.isEmpty && oldMaybe.isNotEmpty) {
      final oldText = _formatIntervalList(oldMaybe);
      shortBody = 'Скасовано можливі: $oldText';
      expandedBody = 'Скасовано можливі відключення: $oldText';
    } else if (newMaybe.isNotEmpty) {
      final newText = _formatIntervalList(newMaybe);
      shortBody = 'Можливі: $newText';
      expandedBody = 'Можливі відключення: $newText';
    } else {
      shortBody = 'Оновлено графік на ${dayLabel.toLowerCase()}.';
      expandedBody = shortBody;
    }
    return ScheduleNotificationContent(
      title: title,
      shortBody: reminderCorrection ?? shortBody,
      expandedBody: reminderCorrection != null
          ? '$reminderCorrection\n$expandedBody'
          : expandedBody,
      subText: subText,
      isPastOnly: false,
    );
  }

  static String _buildChangeTitle({
    required String dayLabel,
    required int deltaMinutes,
    required String groupSuffix,
  }) {
    if (deltaMinutes == 0) {
      return '$dayLabel: змінено час відключень$groupSuffix';
    }
    final hours = AppFormatters.formatHours(deltaMinutes.abs());
    final sign = deltaMinutes < 0 ? '+' : '−';
    return '$dayLabel: світла $sign$hours год$groupSuffix';
  }

  static String _buildTotalSummary({
    required int oldMinutes,
    required int newMinutes,
  }) {
    final newHours = AppFormatters.formatHours(newMinutes);
    if (oldMinutes == newMinutes) {
      return 'Усього без світла: $newHours год (без змін)';
    }
    final oldHours = AppFormatters.formatHours(oldMinutes);
    return 'Усього без світла: $newHours год (було $oldHours год)';
  }

  static String _dayLabel(String dayType, String targetDate,
      {required bool absoluteDate}) {
    if (dayType == 'tomorrow') {
      if (absoluteDate) {
        return AppFormatters.formatDate(DateTime.parse(targetDate));
      }
      return 'Завтра';
    }
    return 'Сьогодні';
  }

  static String _groupSuffix(
    String group, {
    required bool includeGroup,
    bool includeRegion = false,
  }) {
    if (!includeGroup) return '';
    final formatted = includeRegion
        ? AppFormatters.formatGroupBadge(group)
        : AppFormatters.formatGroupName(group);
    return formatted.isEmpty ? '' : ' ($formatted)';
  }

  static String? _formatSubText(int? sourceVersion) {
    if (sourceVersion == null || sourceVersion <= 0) return null;
    final dt = ScheduleClock.from(
        DateTime.fromMillisecondsSinceEpoch(sourceVersion));
    return 'Оновлено о ${AppFormatters.fmtTime(dt)}';
  }

  static String _formatIntervalList(List<ScheduleInterval> intervals) {
    if (intervals.length <= _maxListedIntervals) {
      return intervals.map((i) => i.format()).join(', ');
    }
    final head =
        intervals.take(_maxListedIntervals).map((i) => i.format()).join(', ');
    final extra = intervals.length - _maxListedIntervals;
    return '$head та ще $extra';
  }

  static String _pluralChanges(int count) {
    final mod10 = count % 10;
    final mod100 = count % 100;
    if (mod100 >= 11 && mod100 <= 14) return '$count змін';
    if (mod10 == 1) return '$count зміна';
    if (mod10 >= 2 && mod10 <= 4) return '$count зміни';
    return '$count змін';
  }

  static String _pluralIntervals(int count) {
    final mod10 = count % 10;
    final mod100 = count % 100;
    if (mod100 >= 11 && mod100 <= 14) return '$count інтервалів';
    if (mod10 == 1) return '$count інтервал';
    if (mod10 >= 2 && mod10 <= 4) return '$count інтервали';
    return '$count інтервалів';
  }
}
