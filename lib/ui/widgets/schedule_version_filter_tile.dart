import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/schedule_version_preferences.dart';

class ScheduleVersionFilterTile extends ConsumerWidget {
  final bool compact;
  final ValueChanged<bool>? onFocusChange;

  const ScheduleVersionFilterTile({
    super.key,
    this.compact = false,
    this.onFocusChange,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final preference = ref.watch(scheduleVersionPreferencesProvider);
    final colorScheme = Theme.of(context).colorScheme;
    final subtitleStyle = TextStyle(
      fontSize: 12,
      color: colorScheme.onSurfaceVariant,
    );
    return SwitchListTile(
      key: const ValueKey('hide-unchanged-schedule-versions'),
      dense: compact,
      onFocusChange: onFocusChange,
      title: const Text(
        'Приховувати версії без змін',
        style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
      ),
      subtitle: preference.loadFailed
          ? Text(
              'Не вдалося прочитати налаштування. '
              'Використано типове значення.',
              style: subtitleStyle,
            )
          : compact
              ? null
              : Text(
                  'Приховувати повторні публікації з однаковим '
                  'розкладом вибраної групи',
                  style: subtitleStyle,
                ),
      value: preference.hideUnchanged,
      activeThumbColor: colorScheme.primary,
      onChanged: !preference.isLoaded || preference.isSaving
          ? null
          : (value) async {
              final saved = await ref
                  .read(scheduleVersionPreferencesProvider.notifier)
                  .setHideUnchanged(value);
              if (!saved && context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                  content: Text('Не вдалося зберегти налаштування. '
                      'Спробуйте ще раз.'),
                ));
              }
            },
    );
  }
}
