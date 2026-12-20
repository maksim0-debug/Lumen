import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/address_models.dart';
import '../../models/dtek_region.dart';
import '../../services/schedule_clock.dart';
import '../../utils/app_formatters.dart';

/// Displays the full DTEK notice for a specific saved house, along with structured
/// metadata (queue, reason, start time, estimated restoration) and any active
/// oblast-level emergency notice for clear comparison.
class HouseNoticeDialog extends StatelessWidget {
  final SavedAddress address;
  final HouseOutageStatus? status;
  final bool isRegionalEmergencyActive;
  final bool isRegionalEmergencyPossible;
  final String regionalEmergencyNoticeText;
  final VoidCallback? onRefresh;
  final VoidCallback? onManageAddresses;

  const HouseNoticeDialog({
    super.key,
    required this.address,
    required this.status,
    this.isRegionalEmergencyActive = false,
    this.isRegionalEmergencyPossible = false,
    this.regionalEmergencyNoticeText = '',
    this.onRefresh,
    this.onManageAddresses,
  });

  static Future<void> show(
    BuildContext context, {
    required SavedAddress address,
    required HouseOutageStatus? status,
    bool isRegionalEmergencyActive = false,
    bool isRegionalEmergencyPossible = false,
    String regionalEmergencyNoticeText = '',
    VoidCallback? onRefresh,
    VoidCallback? onManageAddresses,
  }) {
    return showDialog<void>(
      context: context,
      builder: (_) => HouseNoticeDialog(
        address: address,
        status: status,
        isRegionalEmergencyActive: isRegionalEmergencyActive,
        isRegionalEmergencyPossible: isRegionalEmergencyPossible,
        regionalEmergencyNoticeText: regionalEmergencyNoticeText,
        onRefresh: onRefresh,
        onManageAddresses: onManageAddresses,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final currentStatus = status;
    final now = ScheduleClock.now();
    final kind = currentStatus?.kind ?? HouseOutageKind.unknown;

    final restorationShort = currentStatus != null && kind.isOutageActive
        ? currentStatus.formatRestorationShort(now)
        : null;
    final remaining = currentStatus != null && kind.isOutageActive
        ? currentStatus.formatRemainingUntilRestoration(now)
        : null;

    final dtekBg = isDark
        ? const Color(0xFF332B14)
        : const Color(0xFFFFF8C5);
    final dtekBorder = isDark
        ? const Color(0xFFE4B84C).withValues(alpha: 0.4)
        : const Color(0xFFD9C362);

    final screenWidth = MediaQuery.sizeOf(context).width;
    final isCompactScreen = screenWidth < 520;

    return AlertDialog(
      insetPadding: isCompactScreen
          ? const EdgeInsets.symmetric(horizontal: 18, vertical: 20)
          : const EdgeInsets.symmetric(horizontal: 40, vertical: 24),
      titlePadding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
      contentPadding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
      actionsPadding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(Icons.home_outlined, size: 22, color: colors.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  address.displayTitle,
                  style: const TextStyle(
                      fontSize: 18, fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            address.fullAddress,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.normal,
              color: colors.onSurfaceVariant,
            ),
          ),
          if (address.groups.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: address.groups
                  .map(
                    (g) => Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: colors.primary.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        AppFormatters.formatGroupName(g),
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: colors.primary,
                        ),
                      ),
                    ),
                  )
                  .toList(),
            ),
          ],
        ],
      ),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (currentStatus != null) ...[
                _buildInfoSummary(
                  context,
                  currentStatus,
                  restorationShort: restorationShort,
                  remaining: remaining,
                ),
                const SizedBox(height: 12),
                Text(
                  'Повідомлення сайту ДТЕК для вашого будинку',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: colors.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 6),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: dtekBg,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: dtekBorder),
                  ),
                  child: SelectableText(
                    currentStatus.fullDtekMessage.isNotEmpty
                        ? currentStatus.fullDtekMessage
                        : 'Немає тексту повідомлення ДТЕК.',
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.4,
                      color: isDark ? Colors.white.withValues(alpha: 0.92) : Colors.black87,
                    ),
                  ),
                ),
              ] else ...[
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: colors.onSurface.withValues(alpha: 0.05),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Text(
                    'Дані про поточні відключення для цього будинку ще не завантажені. Натисніть «Оновити».',
                    style: TextStyle(fontSize: 13),
                  ),
                ),
              ],
              if (isRegionalEmergencyActive &&
                  regionalEmergencyNoticeText.trim().isNotEmpty) ...[
                const SizedBox(height: 14),
                Text(
                  address.region == DtekRegion.kem
                      ? (isRegionalEmergencyPossible
                          ? 'Загальне повідомлення ДТЕК по м. Києву (можливі екстрені)'
                          : 'Загальне повідомлення ДТЕК по м. Києву (екстрені)')
                      : (isRegionalEmergencyPossible
                          ? 'Загальне повідомлення ДТЕК по області (можливі екстрені)'
                          : 'Загальне повідомлення ДТЕК по області (екстрені)'),
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: isDark
                        ? const Color(0xFFE4B84C)
                        : const Color(0xFF8C690C),
                  ),
                ),
                const SizedBox(height: 6),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: colors.onSurface.withValues(alpha: 0.04),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: (isDark
                              ? const Color(0xFFE4B84C)
                              : const Color(0xFF8C690C))
                          .withValues(alpha: 0.4),
                    ),
                  ),
                  child: SelectableText(
                    regionalEmergencyNoticeText.trim(),
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.38,
                      color: colors.onSurface,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        Builder(
          builder: (context) {
            final hasCopy =
                currentStatus != null && currentStatus.fullDtekMessage.isNotEmpty;

            Future<void> copyMessage() async {
              if (currentStatus == null) return;
              final text =
                  '${address.fullAddress}\n\n${currentStatus.fullDtekMessage}';
              await Clipboard.setData(ClipboardData(text: text));
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text('Повідомлення ДТЕК скопійовано'),
                    duration: Duration(seconds: 2),
                    behavior: SnackBarBehavior.floating,
                  ),
                );
              }
            }

            if (isCompactScreen) {
              final largeText =
                  MediaQuery.textScalerOf(context).scale(14) > 20;
              final leftButtons = Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (hasCopy)
                    IconButton(
                      onPressed: copyMessage,
                      icon: const Icon(Icons.copy_rounded, size: 19),
                      tooltip: 'Копіювати',
                      style: IconButton.styleFrom(
                        padding: const EdgeInsets.all(6),
                        minimumSize: const Size(36, 36),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                    ),
                  if (onRefresh != null)
                    IconButton(
                      onPressed: () {
                        Navigator.of(context).pop();
                        onRefresh!();
                      },
                      icon: const Icon(Icons.refresh_rounded, size: 19),
                      tooltip: 'Оновити',
                      style: IconButton.styleFrom(
                        padding: const EdgeInsets.all(6),
                        minimumSize: const Size(36, 36),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                    ),
                ],
              );
              final rightButtons = Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (onManageAddresses != null)
                    TextButton(
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 8, vertical: 6),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: () {
                        Navigator.of(context).pop();
                        onManageAddresses!();
                      },
                      child: const Text('Адреси',
                          style: TextStyle(fontSize: 13)),
                    ),
                  const SizedBox(width: 4),
                  FilledButton.tonal(
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 12, vertical: 7),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: () => Navigator.of(context).pop(),
                    child:
                        const Text('Закрити', style: TextStyle(fontSize: 13)),
                  ),
                ],
              );

              if (largeText) {
                return SizedBox(
                  width: double.infinity,
                  child: Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 4,
                    runSpacing: 4,
                    children: [leftButtons, rightButtons],
                  ),
                );
              }
              return Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [leftButtons, rightButtons],
              );
            }

            return Wrap(
              alignment: WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 4,
              runSpacing: 4,
              children: [
                if (hasCopy)
                  TextButton.icon(
                    onPressed: copyMessage,
                    icon: const Icon(Icons.copy_rounded, size: 16),
                    label: const Text('Копіювати'),
                  ),
                if (onRefresh != null)
                  TextButton.icon(
                    onPressed: () {
                      Navigator.of(context).pop();
                      onRefresh!();
                    },
                    icon: const Icon(Icons.refresh_rounded, size: 16),
                    label: const Text('Оновити'),
                  ),
                if (onManageAddresses != null)
                  TextButton(
                    onPressed: () {
                      Navigator.of(context).pop();
                      onManageAddresses!();
                    },
                    child: const Text('Адреси'),
                  ),
                FilledButton.tonal(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('Закрити'),
                ),
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _buildInfoSummary(
    BuildContext context,
    HouseOutageStatus currentStatus, {
    required String? restorationShort,
    required String? remaining,
  }) {
    final colors = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final rows = <(String, String)>[];

    if (currentStatus.kind == HouseOutageKind.powerOn) {
      rows.add(('Стан', 'Відключень не зафіксовано (світло має бути)'));
    } else {
      rows.add(('Причина', currentStatus.reasonLabel));
    }
    if (currentStatus.startDate.isNotEmpty) {
      rows.add(('Початок', currentStatus.startDate));
    }
    if (currentStatus.endDate.isNotEmpty) {
      final value = remaining != null
          ? 'до ${currentStatus.endDate} ($remaining)'
          : 'до ${currentStatus.endDate}';
      rows.add(('Орієнтовно', value));
    } else if (restorationShort != null) {
      rows.add(('Орієнтовно', restorationShort));
    }
    if (currentStatus.updateTimestamp.isNotEmpty) {
      rows.add(('Оновлено ДТЕК', currentStatus.updateTimestamp));
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: colors.onSurface.withValues(alpha: isDark ? 0.05 : 0.035),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        children: rows.map((row) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 2.5),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 108,
                  child: Text(
                    row.$1,
                    style: TextStyle(
                      fontSize: 12,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ),
                Expanded(
                  child: Text(
                    row.$2,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: colors.onSurface,
                    ),
                  ),
                ),
              ],
            ),
          );
        }).toList(),
      ),
    );
  }
}
