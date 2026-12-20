import 'package:flutter/material.dart';

import '../../../models/dtek_region.dart';

/// Compact warning banner displayed on the home screen whenever DTEK returns
/// an interactive WAF/CAPTCHA security check and automated polling is paused.
class DtekVerificationBanner extends StatelessWidget {
  final VoidCallback onVerify;
  final bool isBusy;
  final DtekRegion? region;

  const DtekVerificationBanner({
    super.key,
    required this.onVerify,
    this.isBusy = false,
    this.region,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final accent = isDark ? Colors.amber.shade300 : Colors.amber.shade900;
    final surface = isDark
        ? Colors.amber.withValues(alpha: 0.12)
        : Colors.amber.withValues(alpha: 0.14);
    final border = isDark
        ? Colors.amber.withValues(alpha: 0.45)
        : Colors.amber.shade700.withValues(alpha: 0.45);
    final textColor = Theme.of(context).colorScheme.onSurface;

    final button = FilledButton.icon(
      key: const ValueKey('dtek_verify_button'),
      onPressed: isBusy ? null : onVerify,
      style: FilledButton.styleFrom(
        backgroundColor: isDark ? Colors.amber.shade400 : Colors.amber.shade800,
        foregroundColor: isDark ? Colors.black87 : Colors.white,
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        visualDensity: VisualDensity.compact,
      ),
      icon: const Icon(Icons.open_in_browser_rounded, size: 16),
      label: const Text(
        'Пройти перевірку',
        style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
      ),
    );

    final textBlock = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          region == null
              ? 'Потрібна перевірка безпеки ДТЕК'
              : 'Потрібна перевірка безпеки ДТЕК (${region == DtekRegion.kem ? 'Київ' : 'Київська обл.'})',
          style: TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w700,
            color: accent,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          region == null
              ? 'Сайт ДТЕК тимчасово вимагає підтвердження «Я людина». '
                  'Автооновлення призупинено, щоб не блокувати вашу мережу.'
              : '${DtekRegionConfig.forRegion(region!).operatorName} тимчасово вимагає підтвердження «Я людина». '
                  'Автооновлення призупинено, щоб не блокувати вашу мережу.',
          style: TextStyle(
            fontSize: 12,
            height: 1.3,
            color: textColor.withValues(alpha: 0.85),
          ),
        ),
      ],
    );

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: Container(
            key: const ValueKey('dtek_verification_banner'),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: surface,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: border),
            ),
            child: LayoutBuilder(
              builder: (context, constraints) {
                if (constraints.maxWidth >= 520) {
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Icon(Icons.verified_user_outlined,
                          color: accent, size: 22),
                      const SizedBox(width: 12),
                      Expanded(child: textBlock),
                      const SizedBox(width: 12),
                      button,
                    ],
                  );
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 1),
                          child: Icon(Icons.verified_user_outlined,
                              color: accent, size: 20),
                        ),
                        const SizedBox(width: 10),
                        Expanded(child: textBlock),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Align(
                      alignment: Alignment.centerRight,
                      child: button,
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
