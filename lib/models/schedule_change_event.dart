import '../services/dtek_snapshot.dart';
import '../services/parser_service.dart';
import '../services/schedule_clock.dart';
import '../services/schedule_diff_formatter.dart';
import '../utils/app_formatters.dart';
import 'dtek_region.dart';
import 'schedule_status.dart';

/// Identity uses the source publication, never the time a device downloaded it.
class ScheduleChangeEvent {
  final DtekRegion region;
  final String group;
  final String targetDate;
  final int sourceVersion;
  final String hash;
  final String dayType;

  ScheduleChangeEvent({
    DtekRegion region = DtekRegion.krem,
    required String group,
    required this.targetDate,
    required this.sourceVersion,
    required this.hash,
    required this.dayType,
    bool allowWithdrawal = false,
  })  : region = group.startsWith('kem:') ? DtekRegion.kem : region,
        group = parseQualifiedGroup(group).group {
    final date = DateTime.tryParse(targetDate);
    final validGroup = this.region == DtekRegion.krem
        ? ParserService.allGroups.contains(this.group)
        : isValidGroupId(this.group);
    if (!validGroup ||
        !['today', 'tomorrow'].contains(dayType) ||
        date == null ||
        AppFormatters.formatDateKey(date) != targetDate ||
        sourceVersion <= 0 ||
        (!RegExp(r'^[0-4]{24}$').hasMatch(hash) &&
            !(allowWithdrawal && dayType == 'tomorrow' && hash == '9' * 24))) {
      throw const FormatException('Invalid schedule event');
    }
  }

  String get qualifiedGroup => qualifyGroup(region, group);

  String get id => region == DtekRegion.krem
      ? '$group:$targetDate:$sourceVersion:$hash'
      : '${region.id}:$group:$targetDate:$sourceVersion:$hash';

  bool get isWithdrawal => hash == '9' * 24;
  DailySchedule get schedule => DailySchedule.fromEncodedString(hash);

  factory ScheduleChangeEvent.fromSchedule(
    String group,
    FullSchedule value,
    String dayType,
    DateTime now, {
    DtekRegion region = DtekRegion.krem,
  }) {
    final parsed = parseQualifiedGroup(group);
    final effectiveRegion =
        group.startsWith('kem:') ? parsed.region : region;
    return ScheduleChangeEvent(
      region: effectiveRegion,
      group: parsed.group,
      targetDate: DtekSnapshot.notificationDate(dayType, now: now),
      sourceVersion: ScheduleClock.parseVersion(value.lastUpdatedSource),
      hash:
          (dayType == 'tomorrow' ? value.tomorrow : value.today).scheduleHash,
      dayType: dayType,
      allowWithdrawal: true,
    );
  }

  factory ScheduleChangeEvent.fromPush(
      Map<String, dynamic> data, DateTime now) {
    final rawGroup = data['group'];
    final date = data['targetDate'];
    final hash = data['scheduleHash'];
    final dayType = data['dayType'];
    final id = data['eventId'];
    final schema = data['schemaVersion'];
    final rawRegion = data['region'];
    if (![
          'schedule_updated',
          'schedule_update',
          'tomorrow_schedule_updated',
          'tomorrow_published'
        ].contains(data['type']) ||
        rawGroup is! String ||
        date is! String ||
        hash is! String ||
        dayType is! String ||
        id is! String ||
        (schema != null && schema != '2' && schema != '3') ||
        (rawRegion != null &&
            (rawRegion is! String || DtekRegion.tryParse(rawRegion) == null))) {
      throw const FormatException('Incomplete schedule push');
    }
    final parts = id.split(':');
    final inferredRegion = rawRegion is String
        ? DtekRegion.fromId(rawRegion)
        : (id.startsWith('kem:') || rawGroup.startsWith('kem:')
            ? DtekRegion.kem
            : DtekRegion.krem);
    if (inferredRegion == DtekRegion.krem && schema == '3') {
      throw const FormatException('Unsupported KREM schedule push schema');
    }
    final group = parseQualifiedGroup(rawGroup).group;
    final versionText = data['sourceVersion'] ??
        (parts.length == 5
            ? parts[3]
            : parts.length == 4
                ? parts[2]
                : '');
    final version = int.tryParse('$versionText');
    if (version == null || version > now.millisecondsSinceEpoch + 4 * 3600000) {
      throw const FormatException('Invalid schedule publication time');
    }
    final event = ScheduleChangeEvent(
      region: inferredRegion,
      group: group,
      targetDate: date,
      sourceVersion: version,
      hash: hash,
      dayType: dayType,
    );
    if (event.id != id ||
        date != DtekSnapshot.notificationDate(dayType, now: now)) {
      throw const FormatException('Expired or inconsistent schedule push');
    }
    return event;
  }

  String get _calendarLabel =>
      AppFormatters.formatDate(DateTime.parse(targetDate));

  ScheduleNotificationContent formatNotification({
    String? previousHash,
    bool published = false,
    bool absoluteDate = false,
    bool includeGroup = true,
    DateTime? now,
    String? reminderCorrection,
  }) =>
      ScheduleDiffFormatter.format(
        currentSchedule: schedule,
        previousHash: previousHash,
        group: group,
        dayType: dayType,
        targetDate: targetDate,
        published: published,
        absoluteDate: absoluteDate,
        includeGroup: includeGroup,
        sourceVersion: sourceVersion,
        now: now,
        reminderCorrection: reminderCorrection,
      );

  String title({
    String? previousHash,
    bool published = false,
    bool absoluteDate = false,
    bool includeGroup = true,
    DateTime? now,
  }) {
    if (published ||
        (previousHash != null &&
            previousHash != DailySchedule.emptyCode &&
            DailySchedule.isValidCode(previousHash))) {
      return formatNotification(
        previousHash: previousHash,
        published: published,
        absoluteDate: absoluteDate,
        includeGroup: includeGroup,
        now: now,
      ).title;
    }
    final base = switch ((dayType == 'tomorrow', absoluteDate)) {
      (true, true) => 'Графік на $_calendarLabel змінено',
      (true, false) => 'Графік на завтра змінено',
      (false, _) => 'Графік змінено',
    };
    if (!includeGroup) return base;
    final name = AppFormatters.formatGroupName(group);
    return name.isEmpty ? base : '$base ($name)';
  }

  /// Explain the change affecting a reminder already present in the shade.
  String? reminderCorrection(
      ({int time, bool restoration})? reminder, String? previousHash) {
    if (reminder == null ||
        previousHash == null ||
        !DailySchedule.isValidCode(previousHash)) {
      return null;
    }
    final event =
        ScheduleClock.from(DateTime.fromMillisecondsSinceEpoch(reminder.time));
    if (AppFormatters.formatDateKey(event) != targetDate) return null;
    final off = !reminder.restoration;
    final slot = event.hour * 2 + event.minute ~/ 30;
    Set<int> transitions(DailySchedule day) {
      final slots = day.toSlots();
      return {
        for (var i = 0; i < slots.length; i++)
          if (off
              ? slots[i] == SlotStatus.off &&
                  (i == 0 || slots[i - 1] != SlotStatus.off)
              : slots[i] == SlotStatus.on &&
                  i > 0 &&
                  (slots[i - 1] == SlotStatus.off ||
                      slots[i - 1] == SlotStatus.maybe))
            i
      };
    }

    final before = transitions(DailySchedule.fromEncodedString(previousHash));
    final after = transitions(schedule);
    if (!before.contains(slot) || after.contains(slot)) return null;
    String clock(int i) =>
        '${(i ~/ 2).toString().padLeft(2, '0')}:${i.isEven ? "00" : "30"}';
    final name = off ? 'Відключення' : 'Відновлення';
    final added = after.difference(before);
    if (before.difference(after).length == 1 && added.length == 1) {
      return '$name перенесено з ${clock(slot)} на ${clock(added.single)}.';
    }
    return '$name о ${clock(slot)} прибрано з графіка.';
  }

  String body(
    String? previousHash, {
    bool absoluteDate = false,
    DateTime? now,
    String? reminderCorrection,
  }) =>
      formatNotification(
        previousHash: previousHash,
        published: previousHash == null || previousHash == DailySchedule.emptyCode,
        absoluteDate: absoluteDate,
        includeGroup: false,
        now: now,
        reminderCorrection: reminderCorrection,
      ).expandedBody;
}
