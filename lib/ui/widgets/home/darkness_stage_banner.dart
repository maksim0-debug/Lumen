import 'package:flutter/material.dart';

import '../../../services/darkness_theme_service.dart';
import '../../../services/seasonal_theme_schedule.dart';
import '../festive/new_year_event_sheet.dart';

/// Банер поточної стадії тьми (показується коли автотема або сезонна тема ввімкнена).
class DarknessStageBanner extends StatelessWidget {
  final DarknessThemeService? darknessService;
  final VoidCallback? onThemeChanged;

  const DarknessStageBanner({
    super.key,
    this.darknessService,
    this.onThemeChanged,
  });

  @override
  Widget build(BuildContext context) {
    final service = darknessService ?? DarknessThemeService();
    if (!service.isEnabled) return const SizedBox.shrink();

    final stage = service.currentStage;
    if (stage == DarknessStage.newYear) {
      if (service.hideNewYearBanner) return const SizedBox.shrink();
      return _buildNewYearBanner(context, service);
    }

    final icon = DarknessThemeService.stageIcon(stage);
    final name = DarknessThemeService.stageName(stage);
    final subtitle = DarknessThemeService.stageSubtitle(stage);
    final accent = DarknessThemeService.stageAccentColor(stage);
    final secondary = DarknessThemeService.stageSecondaryColor(stage);
    final flutterIcon = DarknessThemeService.stageFlutterIcon(stage);

    // Stalker mode: более жёсткий и тревожный стиль
    final isStalker = stage == DarknessStage.stalker;
    final isCyberpunk = stage == DarknessStage.cyberpunk;

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      padding: EdgeInsets.symmetric(
        horizontal: isStalker ? 8 : 12,
        vertical: isStalker ? 8 : 6,
      ),
      decoration: BoxDecoration(
        color: isStalker
            ? Colors.black
            : isCyberpunk
                ? const Color(0xFF08081A)
                : accent.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(isStalker ? 2 : 10),
        border: Border.all(
          color: isStalker
              ? accent.withValues(alpha: 0.6)
              : accent.withValues(alpha: 0.3),
          width: isStalker ? 1.5 : 1,
        ),
        boxShadow: isCyberpunk || isStalker
            ? [
                BoxShadow(
                  color: accent.withValues(alpha: isStalker ? 0.15 : 0.2),
                  blurRadius: isStalker ? 8 : 12,
                  spreadRadius: 0,
                ),
              ]
            : null,
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            flutterIcon,
            color: isStalker ? secondary : accent,
            size: isStalker ? 18 : 16,
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  isStalker ? '[ $name ]' : '$icon $name',
                  style: TextStyle(
                    fontSize: isStalker ? 11 : 12,
                    color: accent,
                    fontWeight: FontWeight.bold,
                    fontFamily: isStalker ? 'monospace' : null,
                    letterSpacing: isStalker ? 2 : (isCyberpunk ? 1 : 0),
                  ),
                ),
                Text(
                  isStalker ? subtitle.toUpperCase() : subtitle,
                  style: TextStyle(
                    fontSize: 9,
                    color: accent.withValues(alpha: 0.6),
                    fontFamily: isStalker ? 'monospace' : null,
                    letterSpacing: isStalker ? 1.5 : 0,
                  ),
                ),
              ],
            ),
          ),
          if (isStalker) ...[
            const SizedBox(width: 8),
            Icon(
              Icons.warning_amber,
              color: secondary,
              size: 14,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildNewYearBanner(
    BuildContext context,
    DarknessThemeService service,
  ) {
    final now = service.now;
    final greeting = SeasonalThemeSchedule.holidayGreeting(now);
    final countdown = SeasonalThemeSchedule.holidayCountdownSubtitle(now);
    const gold = Color(0xFFF5C451);
    const ice = Color(0xFF80D8FF);

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF102537), Color(0xFF152E28)],
          begin: Alignment.centerLeft,
          end: Alignment.centerRight,
        ),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: gold.withValues(alpha: 0.48),
          width: 1,
        ),
        boxShadow: [
          BoxShadow(
            color: gold.withValues(alpha: 0.16),
            blurRadius: 10,
            spreadRadius: 0,
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: const ValueKey('new_year_stage_banner'),
          borderRadius: BorderRadius.circular(14),
          onTap: () => NewYearEventSheet.show(
            context,
            onThemeChanged: onThemeChanged,
            darknessService: service,
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(
                  Icons.auto_awesome,
                  color: gold,
                  size: 16,
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '🎄 $greeting',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 12.5,
                          color: gold,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 0.3,
                        ),
                      ),
                      Text(
                        countdown,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 10,
                          color: ice.withValues(alpha: 0.9),
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Icon(
                  Icons.tune_rounded,
                  color: gold.withValues(alpha: 0.78),
                  size: 14,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
