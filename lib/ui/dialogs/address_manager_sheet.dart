import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/address_models.dart';
import '../../models/dtek_region.dart';
import '../../models/kyiv_oblast_raion.dart';
import '../../services/dtek_house_parser.dart';
import '../../services/kyiv_oblast_raion_directory.dart';
import '../../services/parser_service.dart';
import '../../services/schedule_clock.dart';
import '../../utils/app_formatters.dart';
import '../state/home_notifier.dart';
import 'add_address_dialog.dart';
import 'queue_picker_sheet.dart';

/// Unified Address & Group Switcher sheet ("Мої адреси").
/// Allows switching between saved addresses, adding/renaming/favoriting/deleting
/// addresses, toggling per-address outage notifications, refreshing all statuses,
/// or switching back to group-only schedule viewing.
class AddressManagerSheet extends ConsumerWidget {
  const AddressManagerSheet({super.key});

  static Future<void> show(BuildContext context) {
    return showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => const AddressManagerSheet(),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(homeNotifierProvider);
    final notifier = ref.read(homeNotifierProvider.notifier);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final now = ScheduleClock.now();

    return DraggableScrollableSheet(
      initialChildSize: 0.72,
      minChildSize: 0.45,
      maxChildSize: 0.92,
      expand: false,
      builder: (context, scrollController) {
        return Column(
          children: [
            const SizedBox(height: 10),
            Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: colors.onSurfaceVariant.withValues(alpha: 0.35),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 12, 8),
              child: Row(
                children: [
                  Icon(Icons.location_on_rounded, color: colors.primary),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text(
                      'Мої адреси та групи',
                      style:
                          TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                    ),
                  ),
                  if (state.savedAddresses.isNotEmpty)
                    IconButton(
                      icon: state.isHouseStatusLoading
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.refresh_rounded),
                      tooltip: 'Перевірити всі адреси',
                      onPressed: state.isHouseStatusLoading
                          ? null
                          : () => notifier.refreshAllSavedAddresses(),
                    ),
                  FilledButton.tonalIcon(
                    onPressed: () => _openAddAddress(context, state, notifier),
                    icon: const Icon(Icons.add_rounded, size: 18),
                    label: const Text('Додати'),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: ListView(
                controller: scrollController,
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                children: [
                  if (state.savedAddresses.isEmpty)
                    _buildEmptyState(context, state, notifier)
                  else ...[
                    ...state.savedAddresses.map((address) {
                      final isSelected = state.activeAddress?.id == address.id;
                      final status = state.addressStatuses[address.id];
                      return _buildAddressTile(
                        context,
                        address: address,
                        status: status,
                        isSelected: isSelected,
                        showRegionBadge: state.showRegionBadge,
                        now: now,
                        notifier: notifier,
                      );
                    }),
                  ],
                  const SizedBox(height: 16),
                  Text(
                    'Перегляд за чергою (без адреси)',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Material(
                    color: state.activeAddress == null
                        ? colors.primary.withValues(alpha: 0.10)
                        : colors.onSurface.withValues(alpha: 0.04),
                    borderRadius: BorderRadius.circular(12),
                    child: ListTile(
                      key: const ValueKey('address_manager_open_queue_picker'),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                        side: BorderSide(
                          color: state.activeAddress == null
                              ? colors.primary.withValues(alpha: 0.5)
                              : colors.outlineVariant.withValues(alpha: 0.35),
                        ),
                      ),
                      leading: Icon(Icons.bolt_rounded, color: colors.primary),
                      title: Text(
                        state.activeAddress == null &&
                                state.currentGroup.isNotEmpty
                            ? (state.showRegionBadge
                                ? AppFormatters.formatGroupBadge(
                                    state.currentGroup,
                                    region: state.currentRegion,
                                  )
                                : AppFormatters.formatGroupName(
                                    state.currentGroup))
                            : 'Обрати чергу вручну',
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      subtitle: const Text(
                        'Київська обл. або м. Київ (пошук)',
                        style: TextStyle(fontSize: 12),
                      ),
                      trailing: const Icon(Icons.chevron_right_rounded),
                      onTap: () async {
                        final selected = await QueuePickerSheet.showSingle(
                          context,
                          initialRegion: state.currentRegion,
                          currentGroup: state.currentGroup,
                          kremGroups: ParserService.allGroups,
                          kemGroups:
                              state.availableGroupsForRegion(DtekRegion.kem),
                        );
                        if (selected == null) return;
                        await notifier.clearActiveAddress();
                        await notifier.changeGroup(
                          selected.bareGroup,
                          region: selected.region,
                        );
                        if (context.mounted) Navigator.of(context).pop();
                      },
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Future<void> _openAddAddress(
    BuildContext context,
    HomeState state,
    HomeNotifier notifier,
  ) async {
    final defaults = await notifier.resolveAddAddressCityDefaults();
    if (!context.mounted) return;
    final oblastRecentCount = defaults.recentCities
        .where((city) => !DtekHouseParser.isKyivCityEntry(city))
        .length;
    final recentLabel = defaults.hasSavedCities
        ? (oblastRecentCount <= 1 ? 'Ваше місто' : 'Ваші міста')
        : 'Нещодавно обране';
    final initialRegion = state.activeAddress?.region ?? defaults.initialRegion ?? DtekRegion.krem;
    final result = await AddAddressDialog.show(
      context,
      initialCity: defaults.initialCity,
      initialRegion: initialRegion,
      recentCities: defaults.recentCities,
      recentCitiesLabel: recentLabel,
    );
    if (result == null) return;
    await notifier.addAndSelectAddress(
      address: result.address,
      initialStatus: result.initialStatus,
    );
    if (context.mounted) {
      Navigator.of(context).pop();
    }
  }

  Widget _buildEmptyState(
    BuildContext context,
    HomeState state,
    HomeNotifier notifier,
  ) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: colors.onSurface.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: colors.outlineVariant.withValues(alpha: 0.4)),
      ),
      child: Column(
        children: [
          Icon(Icons.home_work_outlined, size: 36, color: colors.primary),
          const SizedBox(height: 10),
          const Text(
            'Збережених адрес ще немає',
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 4),
          Text(
            'Додайте свою адресу, щоб бачити точну чергу, локальні аварійні відключення та отримувати сповіщення з орієнтовним часом відновлення.',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 12.5, color: colors.onSurfaceVariant),
          ),
          const SizedBox(height: 14),
          FilledButton.icon(
            onPressed: () => _openAddAddress(context, state, notifier),
            icon: const Icon(Icons.add_location_alt_outlined),
            label: const Text('Додати першу адресу'),
          ),
        ],
      ),
    );
  }

  Widget _buildAddressTile(
    BuildContext context, {
    required SavedAddress address,
    required HouseOutageStatus? status,
    required bool isSelected,
    required bool showRegionBadge,
    required DateTime now,
    required HomeNotifier notifier,
  }) {
    final colors = Theme.of(context).colorScheme;
    final kind = status?.kind ?? HouseOutageKind.unknown;
    final dotColor = _dotColorFor(kind);
    final restorationShort = status != null && kind.isOutageActive
        ? status.formatRestorationShort(now)
        : null;

    final statusSummary = switch (kind) {
      HouseOutageKind.powerOn => 'Світло має бути',
      HouseOutageKind.emergencyUnscheduled =>
        'Екстрені відключення${restorationShort != null ? ' · $restorationShort' : ''}',
      HouseOutageKind.emergencyRepair =>
        'Аварійні роботи${restorationShort != null ? ' · $restorationShort' : ''}',
      HouseOutageKind.plannedRepair =>
        'Планові роботи${restorationShort != null ? ' · $restorationShort' : ''}',
      HouseOutageKind.stabilization =>
        'Стабілізаційне${restorationShort != null ? ' · $restorationShort' : ''}',
      HouseOutageKind.unknown => 'Статус не перевірено',
    };

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Material(
        color: isSelected
            ? colors.primary.withValues(alpha: 0.12)
            : colors.onSurface.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () async {
            await notifier.selectAddress(address);
            if (context.mounted) Navigator.of(context).pop();
          },
          child: Container(
            padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: isSelected
                    ? colors.primary.withValues(alpha: 0.6)
                    : colors.outlineVariant.withValues(alpha: 0.35),
                width: isSelected ? 1.4 : 1.0,
              ),
            ),
            child: Row(
              children: [
                Icon(Icons.circle, size: 11, color: dotColor),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          if (address.isFavorite) ...[
                            const Icon(Icons.star_rounded,
                                size: 15, color: Colors.amber),
                            const SizedBox(width: 4),
                          ],
                          Expanded(
                            child: Text(
                              address.displayTitle,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 14.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          if (showRegionBadge) ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: address.region == DtekRegion.kem
                                    ? colors.primary.withValues(alpha: 0.14)
                                    : colors.onSurface.withValues(alpha: 0.08),
                                borderRadius: BorderRadius.circular(6),
                              ),
                              child: Text(
                                DtekRegionConfig.forRegion(address.region)
                                    .shortBadge,
                                style: TextStyle(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                  color: address.region == DtekRegion.kem
                                      ? colors.primary
                                      : colors.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '${address.fullAddress} · ${address.groups.map(AppFormatters.formatGroupName).join(', ')}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        statusSummary,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                          color: dotColor,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon: Icon(
                    address.notifyOutages
                        ? Icons.notifications_active_rounded
                        : Icons.notifications_off_outlined,
                    size: 19,
                    color: address.notifyOutages
                        ? colors.primary
                        : colors.onSurfaceVariant,
                  ),
                  tooltip: address.notifyOutages
                      ? 'Вимкнути сповіщення про аварії'
                      : 'Увімкнути сповіщення про аварії',
                  onPressed: () => notifier.toggleAddressNotifications(
                      address.id, !address.notifyOutages),
                ),
                PopupMenuButton<String>(
                  icon: const Icon(Icons.more_vert_rounded, size: 19),
                  onSelected: (action) async {
                    if (action == 'favorite') {
                      await notifier.toggleFavoriteAddress(address.id);
                    } else if (action == 'rename') {
                      await _showRenameDialog(context, notifier, address);
                    } else if (action == 'raion') {
                      await _showRaionPickerDialog(context, notifier, address);
                    } else if (action == 'delete') {
                      await notifier.deleteSavedAddress(address.id);
                    }
                  },
                  itemBuilder: (_) {
                    final resolvedRaions =
                        KyivOblastRaionDirectory.resolveRaionsForCity(
                      address.city,
                    );
                    final showRaionAction = address.region == DtekRegion.krem &&
                        (resolvedRaions.length != 1 ||
                            address.raionOverride != null);
                    return [
                      if (!address.isFavorite)
                        const PopupMenuItem(
                          value: 'favorite',
                          child: ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: Icon(Icons.star_outline_rounded),
                            title: Text('Зробити основною'),
                          ),
                        ),
                      if (showRaionAction)
                        PopupMenuItem(
                          value: 'raion',
                          child: ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: const Icon(Icons.map_outlined),
                            title: Text(
                              address.raionOverride != null
                                  ? 'Район: ${address.raionOverride!.shortName}'
                                  : 'Уточнити район',
                            ),
                          ),
                        ),
                      const PopupMenuItem(
                        value: 'rename',
                        child: ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.edit_outlined),
                          title: Text('Перейменувати'),
                        ),
                      ),
                      const PopupMenuItem(
                        value: 'delete',
                        child: ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          leading: Icon(Icons.delete_outline_rounded,
                              color: Colors.redAccent),
                          title: Text('Видалити',
                              style: TextStyle(color: Colors.redAccent)),
                        ),
                      ),
                    ];
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _showRenameDialog(
    BuildContext context,
    HomeNotifier notifier,
    SavedAddress address,
  ) async {
    final controller = TextEditingController(text: address.label);
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Назва адреси'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(
            hintText: 'Дім, Робота, Батьки...',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(),
            child: const Text('Скасувати'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(controller.text.trim()),
            child: const Text('Зберегти'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (result != null) {
      await notifier.renameSavedAddress(address.id, result);
    }
  }

  Future<void> _showRaionPickerDialog(
    BuildContext context,
    HomeNotifier notifier,
    SavedAddress address,
  ) async {
    final candidates = KyivOblastRaionDirectory.resolveRaionsForCity(
      address.city,
    );
    final options = candidates.isNotEmpty
        ? KyivOblastRaion.values
            .where(candidates.contains)
            .toList(growable: false)
        : KyivOblastRaion.values;
    KyivOblastRaion? selected = address.raionOverride;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Район для екстрених сповіщень'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                address.city,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: options.map((raion) {
                  return ChoiceChip(
                    label: Text(raion.shortName),
                    selected: selected == raion,
                    onSelected: (val) {
                      setDialogState(() {
                        selected = val ? raion : null;
                      });
                    },
                  );
                }).toList(),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Скасувати'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Зберегти'),
            ),
          ],
        ),
      ),
    );
    if (confirmed == true) {
      await notifier.updateSavedAddressRaion(address.id, selected);
    }
  }

  static Color _dotColorFor(HouseOutageKind kind) {
    switch (kind) {
      case HouseOutageKind.powerOn:
        return Colors.green;
      case HouseOutageKind.emergencyUnscheduled:
      case HouseOutageKind.emergencyRepair:
        return Colors.redAccent;
      case HouseOutageKind.plannedRepair:
        return Colors.orange;
      case HouseOutageKind.stabilization:
        return Colors.amber;
      case HouseOutageKind.unknown:
        return Colors.grey;
    }
  }
}
