import 'package:flutter/material.dart';

import '../../../services/darkness_theme_service.dart';
import '../../../services/seasonal_theme_schedule.dart';
import 'festive_decorations.dart';
import 'festive_garland_bar.dart';
import 'new_year_snow_overlay.dart';

/// Interactive bottom sheet for the seasonal Christmas & New Year event:
/// shows live holiday countdown, a daily Lumen festive wish (with shuffle),
/// garland lighting presets, snowfall intensity controls, and a one-tap
/// disable action.
class NewYearEventSheet extends StatefulWidget {
  final VoidCallback? onThemeChanged;
  final DarknessThemeService? darknessService;

  const NewYearEventSheet({
    super.key,
    this.onThemeChanged,
    this.darknessService,
  });

  static Future<void> show(
    BuildContext context, {
    VoidCallback? onThemeChanged,
    DarknessThemeService? darknessService,
  }) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: false,
      clipBehavior: Clip.antiAlias,
      builder: (_) => NewYearEventSheet(
        onThemeChanged: onThemeChanged,
        darknessService: darknessService,
      ),
    );
  }

  @override
  State<NewYearEventSheet> createState() => _NewYearEventSheetState();
}

class _NewYearEventSheetState extends State<NewYearEventSheet> {
  int _wishOffset = 0;

  DarknessThemeService get _service =>
      widget.darknessService ?? DarknessThemeService();

  static String _snowLabel(SnowfallIntensity intensity) {
    switch (intensity) {
      case SnowfallIntensity.off:
        return 'Вимк.';
      case SnowfallIntensity.gentle:
        return 'Легкий';
      case SnowfallIntensity.snowfall:
        return 'Снігопад';
    }
  }

  @override
  Widget build(BuildContext context) {
    final now = _service.now;
    final greeting = SeasonalThemeSchedule.holidayGreeting(now);
    final countdown = SeasonalThemeSchedule.holidayCountdownSubtitle(now);
    final wish = SeasonalThemeSchedule.dailyFestiveWish(
      now,
      offset: _wishOffset,
    );
    final colorScheme = Theme.of(context).colorScheme;

    return SafeArea(
      top: false,
      child: Stack(
        children: [
          const Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: 64,
            child: FestiveFrostCornersOverlay(
              key: ValueKey('new_year_sheet_frost_corners'),
              layout: FrostCornerLayout.topCorners,
              cornerExtent: 30.0,
            ),
          ),
          SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 14),
                    decoration: BoxDecoration(
                      color:
                          colorScheme.onSurfaceVariant.withValues(alpha: 0.4),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                Row(
                  children: [
                    Container(
                      width: 42,
                      height: 42,
                      decoration: BoxDecoration(
                        color: colorScheme.primary.withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: colorScheme.primary.withValues(alpha: 0.45),
                        ),
                      ),
                      child: const Center(
                        child: Text('🎄', style: TextStyle(fontSize: 22)),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            greeting,
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.bold,
                              color: colorScheme.primary,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            countdown,
                            style: TextStyle(
                              fontSize: 13,
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),

                // Festive light wish card with subtle winter frost corners
                Container(
                  clipBehavior: Clip.antiAlias,
                  decoration: BoxDecoration(
                    color: colorScheme.surface,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: colorScheme.primary.withValues(alpha: 0.32),
                    ),
                  ),
                  child: Stack(
                    children: [
                      const Positioned.fill(
                        child: FestiveFrostCornersOverlay(
                          key: ValueKey('new_year_wish_frost_corners'),
                          layout: FrostCornerLayout.diagonal,
                          cornerExtent: 26.0,
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.all(14),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  Icons.auto_awesome,
                                  size: 16,
                                  color: colorScheme.primary,
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    'Святкове побажання світла',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                      color: colorScheme.primary,
                                    ),
                                  ),
                                ),
                                TextButton.icon(
                                  key: const ValueKey(
                                      'festive_next_wish_button'),
                                  style: TextButton.styleFrom(
                                    visualDensity: VisualDensity.compact,
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 8),
                                  ),
                                  onPressed: () {
                                    setState(() => _wishOffset++);
                                    NewYearSnowBurstHub.triggerBurst(
                                      normalizedOrigin: const Offset(0.5, 0.3),
                                    );
                                  },
                                  icon: const Icon(Icons.refresh_rounded,
                                      size: 15),
                                  label: const Text('Ще',
                                      style: TextStyle(fontSize: 12)),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Text(
                              wish,
                              key: const ValueKey('festive_wish_text'),
                              style: TextStyle(
                                fontSize: 13.5,
                                height: 1.4,
                                color: colorScheme.onSurface,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),

                // Garland mode selector
                Text(
                  'Режим гірлянди',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: FestiveGarlandMode.values.map((mode) {
                    final selected = _service.garlandMode == mode;
                    return ChoiceChip(
                      key: ValueKey('garland_mode_${mode.name}'),
                      label: Text(FestiveGarlandBar.modeLabel(mode)),
                      selected: selected,
                      onSelected: (isSelected) async {
                        if (!isSelected) return;
                        await _service.setGarlandMode(mode);
                        NewYearSnowBurstHub.triggerBurst(
                          normalizedOrigin: const Offset(0.5, 0.14),
                        );
                        if (mounted) setState(() {});
                      },
                    );
                  }).toList(),
                ),
                const SizedBox(height: 14),

                // Snowfall intensity selector
                Text(
                  'Інтенсивність снігопаду',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: SnowfallIntensity.values.map((intensity) {
                    final selected = _service.snowfallIntensity == intensity;
                    return ChoiceChip(
                      key: ValueKey('snow_intensity_${intensity.name}'),
                      label: Text(_snowLabel(intensity)),
                      selected: selected,
                      onSelected: (isSelected) async {
                        if (!isSelected) return;
                        await _service.setSnowfallIntensity(intensity);
                        if (mounted) setState(() {});
                      },
                    );
                  }).toList(),
                ),
                const SizedBox(height: 16),

                // Event period & battery note
                Text(
                  'Святкова подія активна автоматично з 25 грудня по 2 січня і вимкнеться сама 3 січня. Усі анімації зупиняються миттєво, коли застосунок згорнуто.',
                  style: TextStyle(
                    fontSize: 12,
                    color: colorScheme.onSurfaceVariant,
                    height: 1.35,
                  ),
                ),
                const SizedBox(height: 16),

                OutlinedButton.icon(
                  key: const ValueKey('toggle_hide_new_year_banner_button'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: colorScheme.primary,
                    side: BorderSide(
                      color: colorScheme.primary.withValues(alpha: 0.45),
                    ),
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                  onPressed: () async {
                    final service = _service;
                    final onThemeChanged = widget.onThemeChanged;
                    final willHide = !service.hideNewYearBanner;
                    await service.setHideNewYearBanner(willHide);
                    onThemeChanged?.call();
                    if (!context.mounted) return;
                    final messenger = ScaffoldMessenger.maybeOf(context);
                    Navigator.of(context).pop();
                    if (willHide && messenger != null) {
                      messenger.hideCurrentSnackBar();
                      messenger.showSnackBar(
                        SnackBar(
                          content: const Text(
                            'Святкову картку приховано. Повернути можна в Налаштуваннях',
                          ),
                          behavior: SnackBarBehavior.floating,
                          action: SnackBarAction(
                            label: 'Повернути',
                            onPressed: () async {
                              await service.setHideNewYearBanner(false);
                              onThemeChanged?.call();
                            },
                          ),
                        ),
                      );
                    }
                  },
                  icon: Icon(
                    _service.hideNewYearBanner
                        ? Icons.visibility_outlined
                        : Icons.layers_clear_outlined,
                    size: 18,
                  ),
                  label: Text(
                    _service.hideNewYearBanner
                        ? 'Показати картку на головному екрані'
                        : 'Приховати картку з головного екрана',
                  ),
                ),
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  key: const ValueKey('dismiss_new_year_event_button'),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: colorScheme.onSurface,
                    side: BorderSide(color: colorScheme.outline),
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                  onPressed: () async {
                    await _service.dismissNewYearEvent();
                    widget.onThemeChanged?.call();
                    if (context.mounted) {
                      Navigator.of(context).pop();
                    }
                  },
                  icon: const Icon(Icons.visibility_off_outlined, size: 18),
                  label: const Text('Вимкнути святкову тему'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
