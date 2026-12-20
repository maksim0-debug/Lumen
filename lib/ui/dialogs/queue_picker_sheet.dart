import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../models/dtek_region.dart';
import '../../services/parser_service.dart';
import '../../utils/app_formatters.dart';

/// Result of single-queue selection from [QueuePickerSheet].
class QueuePickerSelection {
  final DtekRegion region;
  final String bareGroup;

  const QueuePickerSelection({
    required this.region,
    required this.bareGroup,
  });

  String get qualifiedGroup => qualifyGroup(region, bareGroup);
}

/// Reusable modal bottom sheet for choosing one or multiple DTEK queues across
/// Kyiv Oblast (`DtekRegion.krem`, 12 static groups) and Kyiv city
/// (`DtekRegion.kem`, dynamic searchable list of 60+ queues).
class QueuePickerSheet extends StatefulWidget {
  final bool multiSelect;
  final DtekRegion initialRegion;
  final Set<String> initialSelectedQualified;
  final List<String> kremGroups;
  final List<String> kemGroups;
  final String? title;
  final bool showManualAddForKem;

  const QueuePickerSheet({
    super.key,
    required this.multiSelect,
    required this.initialRegion,
    required this.initialSelectedQualified,
    this.kremGroups = ParserService.allGroups,
    this.kemGroups = const [],
    this.title,
    this.showManualAddForKem = true,
  });

  /// Shows a single-select region-tabbed queue picker.
  static Future<QueuePickerSelection?> showSingle(
    BuildContext context, {
    required DtekRegion initialRegion,
    String? currentGroup,
    List<String> kremGroups = ParserService.allGroups,
    List<String> kemGroups = const [],
    String? title,
    bool showManualAddForKem = true,
  }) {
    final initialSelected = <String>{
      if (currentGroup != null && currentGroup.isNotEmpty)
        qualifyGroup(initialRegion, currentGroup),
    };
    return showModalBottomSheet<QueuePickerSelection>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => QueuePickerSheet(
        multiSelect: false,
        initialRegion: initialRegion,
        initialSelectedQualified: initialSelected,
        kremGroups: kremGroups,
        kemGroups: kemGroups,
        title: title,
        showManualAddForKem: showManualAddForKem,
      ),
    );
  }

  /// Shows a multi-select region-tabbed queue picker returning qualified keys.
  static Future<List<String>?> showMulti(
    BuildContext context, {
    required DtekRegion initialRegion,
    required Iterable<String> selectedQualified,
    List<String> kremGroups = ParserService.allGroups,
    List<String> kemGroups = const [],
    String? title,
    bool showManualAddForKem = true,
  }) {
    return showModalBottomSheet<List<String>>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (_) => QueuePickerSheet(
        multiSelect: true,
        initialRegion: initialRegion,
        initialSelectedQualified: selectedQualified.toSet(),
        kremGroups: kremGroups,
        kemGroups: kemGroups,
        title: title,
        showManualAddForKem: showManualAddForKem,
      ),
    );
  }

  @override
  State<QueuePickerSheet> createState() => _QueuePickerSheetState();
}

class _QueuePickerSheetState extends State<QueuePickerSheet> {
  late DtekRegion _activeRegion;
  late Set<String> _selectedQualified;
  final TextEditingController _searchController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _activeRegion = widget.initialRegion;
    _selectedQualified = Set<String>.from(widget.initialSelectedQualified);
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  List<String> _sortedBareGroupsFor(DtekRegion region) {
    final set = <String>{};
    if (region == DtekRegion.krem) {
      set.addAll(widget.kremGroups.map((g) => parseQualifiedGroup(g).group));
    } else if (widget.kemGroups.isNotEmpty) {
      set.addAll(widget.kemGroups.map((g) => parseQualifiedGroup(g).group));
    } else {
      // Show standard Kyiv queues immediately without background network fetches.
      set.addAll(DtekRegionConfig.kemDefaultPickerGroups);
    }
    for (final q in _selectedQualified) {
      final parsed = parseQualifiedGroup(q);
      if (parsed.region == region && parsed.group.isNotEmpty) {
        set.add(parsed.group);
      }
    }
    return ParserService.sortGroupIds(set);
  }

  List<String> _filteredKemGroups(List<String> allKem) {
    final query = _searchController.text.trim().toLowerCase();
    if (query.isEmpty) return allKem;
    final cleanQuery = query
        .replaceFirst(RegExp(r'^(група|черга|gpv)\s*'), '')
        .trim();
    return allKem.where((group) {
      final bare = group.toLowerCase();
      final numeric = bare.replaceFirst('gpv', '');
      final label = AppFormatters.formatGroupName(group).toLowerCase();
      return numeric.startsWith(cleanQuery) ||
          numeric.contains(cleanQuery) ||
          bare.contains(query) ||
          label.contains(query);
    }).toList();
  }

  String? _parseManualKemCandidate(String input) {
    final trimmed = input.trim().toUpperCase().replaceAll(',', '.');
    final stripped = trimmed.replaceFirst(RegExp(r'^(ГРУПА|ЧЕРГА|GPV)\s*'), '');
    if (stripped.isEmpty) return null;
    final candidate = 'GPV$stripped';
    return isValidGroupId(candidate) ? candidate : null;
  }

  void _toggleOrSelect(DtekRegion region, String bareGroup) {
    final qualified = qualifyGroup(region, bareGroup);
    if (!widget.multiSelect) {
      Navigator.of(context).pop(
        QueuePickerSelection(region: region, bareGroup: bareGroup),
      );
      return;
    }
    setState(() {
      if (_selectedQualified.contains(qualified)) {
        if (_selectedQualified.length > 1) {
          _selectedQualified.remove(qualified);
        }
      } else {
        _selectedQualified.add(qualified);
      }
    });
  }

  void _confirmMulti() {
    final sorted = ParserService.sortGroupIds(_selectedQualified);
    Navigator.of(context).pop(sorted);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final media = MediaQuery.sizeOf(context);
    final maxHeight = (media.height * 0.82).clamp(360.0, 680.0);

    final kemGroups = _sortedBareGroupsFor(DtekRegion.kem);
    final kremGroups = _sortedBareGroupsFor(DtekRegion.krem);

    return Shortcuts(
      shortcuts: const {
        SingleActivator(LogicalKeyboardKey.escape): DismissIntent(),
      },
      child: Actions(
        actions: {
          DismissIntent: CallbackAction<DismissIntent>(
            onInvoke: (_) {
              Navigator.of(context).maybePop();
              return null;
            },
          ),
        },
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: Padding(
            padding: EdgeInsets.only(
              bottom: MediaQuery.viewInsetsOf(context).bottom,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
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
                      Icon(Icons.bolt_rounded, color: colors.primary),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          widget.title ??
                              (widget.multiSelect
                                  ? 'Черги для сповіщень'
                                  : 'Оберіть чергу'),
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      if (widget.multiSelect)
                        FilledButton(
                          key: const ValueKey('queue_picker_apply_button'),
                          onPressed: _selectedQualified.isEmpty
                              ? null
                              : _confirmMulti,
                          child: Text('Готово (${_selectedQualified.length})'),
                        )
                      else
                        IconButton(
                          icon: const Icon(Icons.close_rounded),
                          tooltip: 'Закрити',
                          onPressed: () => Navigator.of(context).pop(),
                        ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
                  child: SegmentedButton<DtekRegion>(
                    segments: const [
                      ButtonSegment<DtekRegion>(
                        value: DtekRegion.krem,
                        label: Text('Область'),
                        icon: Icon(Icons.map_outlined, size: 17),
                      ),
                      ButtonSegment<DtekRegion>(
                        value: DtekRegion.kem,
                        label: Text('Київ'),
                        icon: Icon(Icons.location_city_rounded, size: 17),
                      ),
                    ],
                    selected: {_activeRegion},
                    showSelectedIcon: false,
                    onSelectionChanged: (selection) {
                      final next = selection.first;
                      if (next == _activeRegion) return;
                      _searchController.clear();
                      setState(() => _activeRegion = next);
                    },
                  ),
                ),
                const Divider(height: 1),
                Flexible(
                  child: _activeRegion == DtekRegion.krem
                      ? _buildKremGrid(context, kremGroups, colors)
                      : _buildKemSearchList(
                          context,
                          kemGroups,
                          colors,
                          isDark,
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildKremGrid(
    BuildContext context,
    List<String> groups,
    ColorScheme colors,
  ) {
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            DtekRegionConfig.krem.operatorName,
            style: TextStyle(fontSize: 12, color: colors.onSurfaceVariant),
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: groups.map((group) {
              final qualified = qualifyGroup(DtekRegion.krem, group);
              final selected = _selectedQualified.contains(qualified);
              if (widget.multiSelect) {
                return FilterChip(
                  key: ValueKey('queue_chip_krem_$group'),
                  label: Text(AppFormatters.formatGroupName(group)),
                  selected: selected,
                  onSelected: (_) => _toggleOrSelect(DtekRegion.krem, group),
                );
              }
              return ChoiceChip(
                key: ValueKey('queue_chip_krem_$group'),
                label: Text(AppFormatters.formatGroupName(group)),
                selected: selected,
                onSelected: (_) => _toggleOrSelect(DtekRegion.krem, group),
              );
            }).toList(),
          ),
        ],
      ),
    );
  }

  Widget _buildKemSearchList(
    BuildContext context,
    List<String> allKem,
    ColorScheme colors,
    bool isDark,
  ) {
    final usingDefaultList = widget.kemGroups.isEmpty;
    final filtered = _filteredKemGroups(allKem);
    final manualCandidate = widget.showManualAddForKem
        ? _parseManualKemCandidate(_searchController.text)
        : null;
    final showManualRow =
        manualCandidate != null && !allKem.contains(manualCandidate);

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 6),
          child: TextField(
            key: const ValueKey('queue_picker_kem_search'),
            controller: _searchController,
            decoration: InputDecoration(
              hintText: 'Номер черги (наприклад: 18.1, 42.1)...',
              prefixIcon: const Icon(Icons.search_rounded, size: 20),
              suffixIcon: _searchController.text.isNotEmpty
                  ? IconButton(
                      icon: const Icon(Icons.clear_rounded, size: 18),
                      onPressed: () {
                        _searchController.clear();
                        setState(() {});
                      },
                    )
                  : null,
              isDense: true,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            onChanged: (_) => setState(() {}),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Text(
              usingDefaultList
                  ? '${DtekRegionConfig.kem.operatorName} · графік завантажиться після вибору'
                  : DtekRegionConfig.kem.operatorName,
              style: TextStyle(fontSize: 11.5, color: colors.onSurfaceVariant),
            ),
          ),
        ),
        if (showManualRow)
          ListTile(
            key: const ValueKey('queue_picker_kem_manual_add'),
            dense: true,
            leading: Icon(Icons.add_circle_outline_rounded,
                color: colors.primary, size: 20),
            title: Text(
              'Додати ${AppFormatters.formatGroupBadge(manualCandidate, region: DtekRegion.kem)}',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            subtitle: const Text(
              'Вказати чергу вручну',
              style: TextStyle(fontSize: 11.5),
            ),
            onTap: () => _toggleOrSelect(DtekRegion.kem, manualCandidate),
          ),
        Flexible(
          child: filtered.isEmpty
              ? Padding(
                  padding: const EdgeInsets.fromLTRB(20, 24, 20, 32),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.search_off_rounded,
                        size: 36,
                        color: colors.onSurfaceVariant.withValues(alpha: 0.7),
                      ),
                      const SizedBox(height: 10),
                      const Text(
                        'Чергу не знайдено',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Спробуйте інший номер черги.',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 12.5,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                )
              : GridView.builder(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                  gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                    maxCrossAxisExtent: 100,
                    mainAxisExtent: 44,
                    crossAxisSpacing: 8,
                    mainAxisSpacing: 8,
                  ),
                  itemCount: filtered.length,
                  itemBuilder: (context, index) {
                    final group = filtered[index];
                    final qualified = qualifyGroup(DtekRegion.kem, group);
                    final selected = _selectedQualified.contains(qualified);
                    final shortLabel =
                        group.startsWith('GPV') ? group.substring(3) : group;
                    return Material(
                      key: ValueKey('queue_item_kem_$group'),
                      color: selected
                          ? colors.primaryContainer
                          : (isDark
                              ? Colors.white.withValues(alpha: 0.05)
                              : colors.surfaceContainerHighest
                                  .withValues(alpha: 0.55)),
                      borderRadius: BorderRadius.circular(10),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(10),
                        onTap: () => _toggleOrSelect(DtekRegion.kem, group),
                        child: Container(
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: selected
                                  ? colors.primary
                                  : (isDark
                                      ? Colors.white12
                                      : colors.outlineVariant),
                              width: selected ? 1.4 : 1,
                            ),
                          ),
                          alignment: Alignment.center,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (selected) ...[
                                Icon(
                                  Icons.check_rounded,
                                  size: 14,
                                  color: colors.onPrimaryContainer,
                                ),
                                const SizedBox(width: 3),
                              ],
                              Text(
                                shortLabel,
                                style: TextStyle(
                                  fontSize: 13.5,
                                  fontWeight: selected
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                  color: selected
                                      ? colors.onPrimaryContainer
                                      : colors.onSurface,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}
