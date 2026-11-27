import 'package:flutter/material.dart';

import '../../../models/address_models.dart';
import '../../../services/schedule_clock.dart';
import '../../../utils/app_formatters.dart';

/// Compact, clutter-free house status block shown above the schedule grid.
///
/// Displays:
/// - A slim single-row prompt to configure an address when none is selected.
/// - Live DTEK status for the selected house (power on / emergency repair /
///   unscheduled emergency / planned repair / stabilization), estimated
///   restoration time, queue badge(s), and smart contrast against regional
///   emergency status.
class HouseStatusCard extends StatelessWidget {
  final SavedAddress? address;
  final HouseOutageStatus? status;
  final String currentGroup;
  final bool isLoading;
  final String? errorMessage;
  final bool isRegionalEmergencyActive;
  final bool isRegionalEmergencyPossible;
  final VoidCallback onTapDetails;
  final VoidCallback onManageAddresses;
  final VoidCallback? onRefresh;
  final ValueChanged<String>? onSelectGroup;

  const HouseStatusCard({
    super.key,
    required this.address,
    required this.status,
    required this.currentGroup,
    this.isLoading = false,
    this.errorMessage,
    this.isRegionalEmergencyActive = false,
    this.isRegionalEmergencyPossible = false,
    required this.onTapDetails,
    required this.onManageAddresses,
    this.onRefresh,
    this.onSelectGroup,
  });

  @override
  Widget build(BuildContext context) {
    final activeAddress = address;
    if (activeAddress == null) {
      return _buildEmptyPrompt(context);
    }
    return _buildActiveCard(context, activeAddress);
  }

  Widget _buildEmptyPrompt(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final accent = isDark ? Colors.orange : Colors.deepPurple;

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
      child: Material(
        color: colors.onSurface.withValues(alpha: isDark ? 0.04 : 0.03),
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          key: const ValueKey('house_status_add_address_prompt'),
          borderRadius: BorderRadius.circular(12),
          onTap: onManageAddresses,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: colors.outlineVariant.withValues(alpha: 0.45),
              ),
            ),
            child: Row(
              children: [
                Icon(Icons.location_on_outlined, color: accent, size: 20),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'Додати свою адресу',
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: colors.onSurface,
                        ),
                      ),
                      Text(
                        'Аварійні відключення та черга саме для вашого будинку',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 18,
                  color: colors.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildActiveCard(BuildContext context, SavedAddress activeAddress) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final now = ScheduleClock.now();
    final kind = status?.kind ?? HouseOutageKind.unknown;
    final visual = _visualFor(kind, isDark);

    final restorationShort =
        status != null && kind.isOutageActive ? status!.formatRestorationShort(now) : null;
    final remaining =
        status != null && kind.isOutageActive ? status!.formatRemainingUntilRestoration(now) : null;

    final contrastNote = _buildContrastNote(kind);
    final updateTimeShort = _extractShortTime(status?.updateTimestamp);
    final groupBadge = AppFormatters.formatGroupName(currentGroup);

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
      child: Material(
        color: visual.surfaceTint,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          key: const ValueKey('house_status_active_card'),
          borderRadius: BorderRadius.circular(14),
          onTap: onTapDetails,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: visual.borderColor,
                width: kind.isAlertWorthy ? 1.4 : 1.0,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Icon(visual.icon, color: visual.accent, size: 20),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _headlineFor(kind, status, isLoading, errorMessage),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          height: 1.25,
                          color: colors.onSurface,
                        ),
                      ),
                    ),
                    if (isLoading) ...[
                      const SizedBox(width: 8),
                      SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: visual.accent,
                        ),
                      ),
                    ] else if (restorationShort != null) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: visual.accent.withValues(alpha: 0.16),
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          remaining != null
                              ? '$restorationShort · $remaining'
                              : restorationShort,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: visual.accent,
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(width: 4),
                    Icon(
                      Icons.chevron_right_rounded,
                      size: 18,
                      color: colors.onSurfaceVariant,
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        [
                          activeAddress.shortAddress,
                          groupBadge,
                          if (updateTimeShort != null) 'ДТЕК $updateTimeShort',
                        ].join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ),
                    if (errorMessage != null && onRefresh != null && !isLoading)
                      InkWell(
                        borderRadius: BorderRadius.circular(6),
                        onTap: onRefresh,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 4, vertical: 2),
                          child: Icon(
                            Icons.refresh_rounded,
                            size: 15,
                            color: colors.primary,
                          ),
                        ),
                      ),
                  ],
                ),
                if (contrastNote != null) ...[
                  const SizedBox(height: 6),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        contrastNote.icon,
                        size: 14,
                        color: contrastNote.color(isDark),
                      ),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          contrastNote.text,
                          style: TextStyle(
                            fontSize: 11.5,
                            fontWeight: FontWeight.w500,
                            height: 1.25,
                            color: contrastNote.color(isDark),
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
                if (activeAddress.isMultiGroup) ...[
                  const SizedBox(height: 8),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: activeAddress.groups.map((group) {
                        final selected = group == currentGroup;
                        return Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: ChoiceChip(
                            visualDensity: VisualDensity.compact,
                            materialTapTargetSize:
                                MaterialTapTargetSize.shrinkWrap,
                            labelPadding:
                                const EdgeInsets.symmetric(horizontal: 6),
                            label: Text(
                              AppFormatters.formatGroupName(group),
                              style: const TextStyle(fontSize: 11),
                            ),
                            selected: selected,
                            onSelected: (_) => onSelectGroup?.call(group),
                          ),
                        );
                      }).toList(),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _headlineFor(
    HouseOutageKind kind,
    HouseOutageStatus? status,
    bool isLoading,
    String? error,
  ) {
    switch (kind) {
      case HouseOutageKind.powerOn:
        return 'За даними ДТЕК світло у будинку є';
      case HouseOutageKind.emergencyUnscheduled:
        return 'Екстрені відключення за адресою';
      case HouseOutageKind.emergencyRepair:
        return status != null && status.subType.trim().isNotEmpty
            ? status.subType.trim()
            : 'Аварійні ремонтні роботи';
      case HouseOutageKind.plannedRepair:
        return 'Планові ремонтні роботи';
      case HouseOutageKind.stabilization:
        return 'Стабілізаційне відключення за графіком';
      case HouseOutageKind.unknown:
        if (isLoading) return 'Перевіряємо статус будинку...';
        if (error != null) return error;
        return 'Натисніть, щоб перевірити статус будинку';
    }
  }

  ({String text, IconData icon, Color Function(bool isDark) color})?
      _buildContrastNote(HouseOutageKind kind) {
    if (kind == HouseOutageKind.emergencyUnscheduled) {
      return (
        text: 'Графіки погодинних відключень тимчасово не діють',
        icon: Icons.bolt_rounded,
        color: (isDark) =>
            isDark ? const Color(0xFFFF8A80) : const Color(0xFFC62828),
      );
    }
    if (kind == HouseOutageKind.emergencyRepair && !isRegionalEmergencyActive) {
      return (
        text: 'Локальне аварійне відключення (в області без екстрених)',
        icon: Icons.home_repair_service_outlined,
        color: (isDark) =>
            isDark ? const Color(0xFFFFAB91) : const Color(0xFFBF360C),
      );
    }
    if (kind == HouseOutageKind.powerOn && isRegionalEmergencyActive) {
      return (
        text: isRegionalEmergencyPossible
            ? 'В області можливі екстрені відключення, але для вашого будинку їх не зафіксовано'
            : 'В області діють екстрені відключення, але для вашого будинку їх наразі не зафіксовано',
        icon: Icons.info_outline_rounded,
        color: (isDark) =>
            isDark ? const Color(0xFFE4B84C) : const Color(0xFF8C690C),
      );
    }
    if (status?.hasVoluntarilyNote == true) {
      return (
        text: 'Графік за адресою уточнюйте в ОСББ / ЖЕК',
        icon: Icons.apartment_outlined,
        color: (isDark) => isDark ? Colors.white70 : Colors.black54,
      );
    }
    if (status?.hasCekNote == true) {
      return (
        text: 'Обслуговування мереж ЦЕК',
        icon: Icons.electrical_services_outlined,
        color: (isDark) => isDark ? Colors.white70 : Colors.black54,
      );
    }
    return null;
  }

  static String? _extractShortTime(String? timestamp) {
    if (timestamp == null || timestamp.trim().isEmpty) return null;
    final match = RegExp(r'(\d{1,2}:\d{2})').firstMatch(timestamp);
    return match?.group(1);
  }

  ({
    Color accent,
    Color surfaceTint,
    Color borderColor,
    IconData icon,
  }) _visualFor(HouseOutageKind kind, bool isDark) {
    switch (kind) {
      case HouseOutageKind.powerOn:
        final accent =
            isDark ? const Color(0xFF66BB6A) : const Color(0xFF2E7D32);
        return (
          accent: accent,
          surfaceTint: accent.withValues(alpha: isDark ? 0.08 : 0.06),
          borderColor: accent.withValues(alpha: 0.35),
          icon: Icons.check_circle_outline_rounded,
        );
      case HouseOutageKind.emergencyUnscheduled:
      case HouseOutageKind.emergencyRepair:
        final accent =
            isDark ? const Color(0xFFEF5350) : const Color(0xFFC62828);
        return (
          accent: accent,
          surfaceTint: accent.withValues(alpha: isDark ? 0.14 : 0.08),
          borderColor: accent.withValues(alpha: 0.55),
          icon: Icons.report_problem_rounded,
        );
      case HouseOutageKind.plannedRepair:
        final accent =
            isDark ? const Color(0xFFFFB74D) : const Color(0xFFE65100);
        return (
          accent: accent,
          surfaceTint: accent.withValues(alpha: isDark ? 0.12 : 0.08),
          borderColor: accent.withValues(alpha: 0.45),
          icon: Icons.build_circle_outlined,
        );
      case HouseOutageKind.stabilization:
        final accent =
            isDark ? const Color(0xFFE4B84C) : const Color(0xFF9E6B00);
        return (
          accent: accent,
          surfaceTint: accent.withValues(alpha: isDark ? 0.10 : 0.07),
          borderColor: accent.withValues(alpha: 0.40),
          icon: Icons.schedule_rounded,
        );
      case HouseOutageKind.unknown:
        final accent = isDark ? Colors.white60 : Colors.black54;
        return (
          accent: accent,
          surfaceTint: accent.withValues(alpha: 0.05),
          borderColor: accent.withValues(alpha: 0.25),
          icon: Icons.home_outlined,
        );
    }
  }
}
