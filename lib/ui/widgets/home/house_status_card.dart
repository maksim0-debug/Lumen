import 'package:flutter/material.dart';

import '../../../models/address_models.dart';
import '../../../models/dtek_region.dart';
import '../../../services/schedule_clock.dart';
import '../../../utils/app_formatters.dart';

/// Compact, centered house status block shown above the schedule grid.
///
/// Displays:
/// - A slim prompt to configure an address when none is selected.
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
  final VoidCallback? onLongPress;
  final ValueChanged<String>? onSelectGroup;
  final bool showRegionBadge;

  static const double _maxCardWidth = 460;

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
    this.onLongPress,
    this.onSelectGroup,
    this.showRegionBadge = false,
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
      padding: const EdgeInsets.fromLTRB(26, 4, 26, 4),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: _maxCardWidth),
          child: Material(
            color: colors.onSurface.withValues(alpha: isDark ? 0.04 : 0.03),
            borderRadius: BorderRadius.circular(12),
            child: InkWell(
              key: const ValueKey('house_status_add_address_prompt'),
              borderRadius: BorderRadius.circular(12),
              onTap: onManageAddresses,
              onLongPress: onLongPress,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: colors.outlineVariant.withValues(alpha: 0.45),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.location_on_outlined, color: accent, size: 19),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.center,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            'Додати свою адресу',
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              color: colors.onSurface,
                            ),
                          ),
                          Text(
                            'Київ або область · черга та аварійні відключення',
                            textAlign: TextAlign.center,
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

    final restorationShort = status != null && kind.isOutageActive
        ? status!.formatRestorationShort(now)
        : null;
    final remaining = status != null && kind.isOutageActive
        ? status!.formatRemainingUntilRestoration(now)
        : null;

    final contrastNote = _buildContrastNote(kind, activeAddress.region);
    final updateTimeShort = _extractShortTime(status?.updateTimestamp);
    final locationBadge = showRegionBadge
        ? activeAddress.locationBadgeLabel(
            fallbackToRegionBadge: true,
            avoidDuplicateIn: activeAddress.shortAddress,
            maxLength: AppFormatters.compactSettlementBadgeMaxLength,
          )
        : null;
    final groupBadge = currentGroup.isEmpty
        ? ''
        : (showRegionBadge
            ? AppFormatters.formatGroupBadge(
                currentGroup,
                region: activeAddress.region,
                locationLabel: locationBadge,
              )
            : AppFormatters.formatGroupName(currentGroup));

    return Padding(
      padding: const EdgeInsets.fromLTRB(26, 4, 26, 4),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: _maxCardWidth),
          child: Material(
            color: visual.surfaceTint,
            borderRadius: BorderRadius.circular(12),
            child: InkWell(
              key: const ValueKey('house_status_active_card'),
              borderRadius: BorderRadius.circular(12),
              onTap: onTapDetails,
              onLongPress: onLongPress,
              child: Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: visual.borderColor,
                    width: kind.isAlertWorthy ? 1.4 : 1.0,
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    LayoutBuilder(
                      builder: (context, constraints) => Wrap(
                        alignment: WrapAlignment.center,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          ConstrainedBox(
                            constraints: BoxConstraints(
                                maxWidth: constraints.maxWidth),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: [
                                Icon(visual.icon,
                                    color: visual.accent, size: 18),
                                const SizedBox(width: 6),
                                Flexible(
                                  child: Text(
                                    _headlineFor(
                                        kind, status, isLoading, errorMessage),
                                    textAlign: TextAlign.center,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                      height: 1.25,
                                      color: colors.onSurface,
                                    ),
                                  ),
                                ),
                                if (!isLoading && restorationShort == null) ...[
                                  const SizedBox(width: 4),
                                  Icon(
                                    Icons.chevron_right_rounded,
                                    size: 17,
                                    color: colors.onSurfaceVariant,
                                  ),
                                ],
                              ],
                            ),
                          ),
                          if (isLoading)
                            SizedBox(
                              width: 13,
                              height: 13,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: visual.accent,
                              ),
                            )
                          else if (restorationShort != null)
                            ConstrainedBox(
                              constraints: BoxConstraints(
                                  maxWidth: constraints.maxWidth),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Flexible(
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 7, vertical: 2),
                                      decoration: BoxDecoration(
                                        color: visual.accent
                                            .withValues(alpha: 0.16),
                                        borderRadius:
                                            BorderRadius.circular(999),
                                      ),
                                      child: Text(
                                        remaining != null
                                            ? '$restorationShort · $remaining'
                                            : restorationShort,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w700,
                                          color: visual.accent,
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(width: 2),
                                  Icon(
                                    Icons.chevron_right_rounded,
                                    size: 17,
                                    color: colors.onSurfaceVariant,
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 3),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Flexible(
                          child: Text(
                            [
                              activeAddress.shortAddress,
                              if (groupBadge.isNotEmpty) groupBadge,
                              if (updateTimeShort != null)
                                'ДТЕК $updateTimeShort',
                            ].join(' · '),
                            textAlign: TextAlign.center,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ),
                        if (errorMessage != null &&
                            onRefresh != null &&
                            !isLoading) ...[
                          const SizedBox(width: 4),
                          InkWell(
                            borderRadius: BorderRadius.circular(6),
                            onTap: onRefresh,
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 4, vertical: 2),
                              child: Icon(
                                Icons.refresh_rounded,
                                size: 14,
                                color: colors.primary,
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    if (contrastNote != null) ...[
                      const SizedBox(height: 5),
                      Text.rich(
                        TextSpan(
                          children: [
                            WidgetSpan(
                              alignment: PlaceholderAlignment.middle,
                              child: Padding(
                                padding: const EdgeInsets.only(right: 5),
                                child: Icon(
                                  contrastNote.icon,
                                  size: 13,
                                  color: contrastNote.color(isDark),
                                ),
                              ),
                            ),
                            TextSpan(text: contrastNote.text),
                          ],
                        ),
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w500,
                          height: 1.25,
                          color: contrastNote.color(isDark),
                        ),
                      ),
                    ],
                    if (activeAddress.isMultiGroup) ...[
                      const SizedBox(height: 6),
                      Wrap(
                        alignment: WrapAlignment.center,
                        spacing: 6,
                        runSpacing: 4,
                        children: activeAddress.groups.map((group) {
                          final selected = group == currentGroup;
                          return ChoiceChip(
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
                          );
                        }).toList(),
                      ),
                    ],
                  ],
                ),
              ),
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
      _buildContrastNote(HouseOutageKind kind, DtekRegion region) {
    final inScope = region == DtekRegion.kem ? 'у Києві' : 'в області';
    final inScopeCap = region == DtekRegion.kem ? 'У Києві' : 'В області';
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
        text: 'Локальне аварійне відключення ($inScope без екстрених)',
        icon: Icons.home_repair_service_outlined,
        color: (isDark) =>
            isDark ? const Color(0xFFFFAB91) : const Color(0xFFBF360C),
      );
    }
    if (kind == HouseOutageKind.powerOn && isRegionalEmergencyActive) {
      return (
        text: isRegionalEmergencyPossible
            ? '$inScopeCap можливі екстрені відключення, але для вашого будинку їх не зафіксовано'
            : '$inScopeCap діють екстрені відключення, але для вашого будинку їх наразі не зафіксовано',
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
