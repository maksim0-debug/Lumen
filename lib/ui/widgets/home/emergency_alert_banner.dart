import 'package:flutter/material.dart';

import '../../../models/dtek_region.dart';
import '../../../services/emergency_relevance_evaluator.dart';

class EmergencyAlertBanner extends StatelessWidget {
  final bool isActive;
  final bool isStale;
  final bool isPossible;
  final String noticeText;
  final VoidCallback? onLongPress;
  final DtekRegion? region;
  final EmergencyBannerPresentation? presentation;

  const EmergencyAlertBanner({
    super.key,
    required this.isActive,
    this.isStale = false,
    this.isPossible = false,
    this.noticeText = '',
    this.onLongPress,
    this.region,
    this.presentation,
  });

  void _showNotice(BuildContext context) {
    final title = switch (region) {
      DtekRegion.kem => 'Повідомлення ДТЕК (Київ)',
      DtekRegion.krem => 'Повідомлення ДТЕК (Київська обл.)',
      null => 'Повідомлення ДТЕК',
    };
    final contextNote = presentation?.dialogContextNote;
    final colors = Theme.of(context).colorScheme;
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        scrollable: true,
        content: SizedBox(
          width: 480,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (contextNote != null && contextNote.isNotEmpty) ...[
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  margin: const EdgeInsets.only(bottom: 12),
                  decoration: BoxDecoration(
                    color: colors.primary.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                      color: colors.primary.withValues(alpha: 0.25),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.location_on_outlined,
                        size: 15,
                        color: colors.primary,
                      ),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          contextNote,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: colors.onSurface,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              SelectableText(noticeText),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Закрити'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final effectivePresentation = presentation;
    if (!isActive ||
        (effectivePresentation != null && !effectivePresentation.isVisible)) {
      return const SizedBox.shrink();
    }

    final titleText = effectivePresentation != null
        ? effectivePresentation.title
        : (isStale
            ? (isPossible
                ? 'Останні дані: можливі екстрені відключення'
                : 'Останні дані: екстрені відключення')
            : (isPossible
                ? 'Можливі екстрені відключення'
                : 'Зараз діють екстрені відключення'));

    final subtitleText = effectivePresentation != null
        ? effectivePresentation.subtitle
        : (isStale
            ? 'Не вдалося отримати актуальні дані'
            : 'Можливі відхилення від графіків');

    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final accent = theme.brightness == Brightness.dark
        ? const Color(0xFFE4B84C)
        : const Color(0xFF8C690C);
    return Semantics(
      liveRegion: true,
      hint:
          noticeText.isEmpty ? null : 'Відкрити повний текст повідомлення ДТЕК',
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: noticeText.isEmpty ? null : () => _showNotice(context),
          onLongPress: onLongPress,
          child: Container(
            constraints: const BoxConstraints(maxWidth: 280),
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            decoration: BoxDecoration(
              color: colors.onSurface.withValues(alpha: 0.035),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: accent.withValues(alpha: 0.35)),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.warning_amber_rounded, color: accent, size: 18),
                const SizedBox(width: 8),
                Flexible(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        titleText,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          height: 1.3,
                          color: colors.onSurface,
                        ),
                      ),
                      Text(
                        subtitleText,
                        style: TextStyle(
                          fontSize: 11,
                          height: 1.3,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                if (noticeText.isNotEmpty) ...[
                  const SizedBox(width: 4),
                  ExcludeSemantics(
                    child: Icon(
                      Icons.chevron_right_rounded,
                      size: 16,
                      color: colors.onSurfaceVariant,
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
}
