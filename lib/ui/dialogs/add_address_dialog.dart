import 'package:flutter/material.dart';

import '../../models/address_models.dart';
import '../../services/address_storage_service.dart';
import '../../services/dtek_address_service.dart';
import '../../services/dtek_house_parser.dart';
import '../../utils/app_formatters.dart';

/// Result returned when the user completes the Add Address wizard.
class AddedAddressResult {
  final SavedAddress address;
  final HouseOutageStatus? initialStatus;

  const AddedAddressResult({
    required this.address,
    this.initialStatus,
  });
}

/// Guided, searchable address picker for DTEK Kyiv Regional Power Grids
/// (City -> Street -> House -> Optional Label & Notifications).
class AddAddressDialog extends StatefulWidget {
  final DtekAddressService? addressService;
  final String? initialCity;
  final List<String> recentCities;
  final String? recentCitiesLabel;

  const AddAddressDialog({
    super.key,
    this.addressService,
    this.initialCity,
    this.recentCities = const [],
    this.recentCitiesLabel,
  });

  static Future<AddedAddressResult?> show(
    BuildContext context, {
    DtekAddressService? addressService,
    String? initialCity,
    List<String> recentCities = const [],
    String? recentCitiesLabel,
  }) {
    return showDialog<AddedAddressResult>(
      context: context,
      builder: (_) => AddAddressDialog(
        addressService: addressService,
        initialCity: initialCity,
        recentCities: recentCities,
        recentCitiesLabel: recentCitiesLabel,
      ),
    );
  }

  @override
  State<AddAddressDialog> createState() => _AddAddressDialogState();
}

enum _AddressStep { city, street, house, confirm }

class _AddAddressDialogState extends State<AddAddressDialog> {
  late final DtekAddressService _service;

  _AddressStep _step = _AddressStep.city;
  bool _loadingCatalog = true;
  bool _loadingHouses = false;
  String? _error;

  Map<String, List<String>> _catalog = const {};
  List<String> _cities = const [];
  String? _selectedCity;
  String? _selectedStreet;
  Map<String, HouseOutageStatus> _housesMap = const {};
  List<String> _sortedHouses = const [];
  String? _selectedHouse;

  final TextEditingController _searchController = TextEditingController();
  final TextEditingController _labelController = TextEditingController();
  bool _notifyOutages = true;

  static const _labelPresets = ['Дім', 'Робота', 'Батьки', 'Дача'];

  @override
  void initState() {
    super.initState();
    _service = widget.addressService ?? DtekAddressService();
    _loadCatalog(autoSelectInitialCity: true);
  }

  @override
  void dispose() {
    _searchController.dispose();
    _labelController.dispose();
    super.dispose();
  }

  static String? _matchCityInCatalog(
    String? candidate,
    Map<String, List<String>> catalog,
  ) {
    final trimmed = candidate?.trim();
    if (trimmed == null || trimmed.isEmpty) return null;
    if (catalog.containsKey(trimmed)) return trimmed;
    final lower = trimmed.toLowerCase();
    for (final key in catalog.keys) {
      if (key.trim().toLowerCase() == lower) return key;
    }
    return null;
  }

  static bool _isSinglePlaceholderInCatalog(
    Map<String, List<String>> catalog,
    String? city,
  ) {
    if (city == null) return false;
    final streets = catalog[city] ?? const [];
    return streets.isEmpty ||
        (streets.length == 1 &&
            (streets.first.trim().isEmpty || streets.first.trim() == '.'));
  }

  List<String> _resolvedRecentCities() {
    if (widget.recentCities.isEmpty || _catalog.isEmpty) return const [];
    final seen = <String>{};
    final result = <String>[];
    for (final candidate in widget.recentCities) {
      final matched = _matchCityInCatalog(candidate, _catalog);
      if (matched != null && seen.add(matched)) {
        result.add(matched);
      }
    }
    return result;
  }

  bool get _canSwitchCityFromBreadcrumb =>
      _step == _AddressStep.street ||
      (_step == _AddressStep.house &&
          _isSinglePlaceholderInCatalog(_catalog, _selectedCity));

  Future<void> _loadCatalog({
    bool forceRefresh = false,
    bool autoSelectInitialCity = false,
  }) async {
    setState(() {
      _loadingCatalog = true;
      _error = null;
    });
    try {
      final catalog =
          await _service.fetchStreetsCatalog(forceRefresh: forceRefresh);
      if (!mounted) return;
      final cities = catalog.keys.toList()..sort();
      final matchedInitial = autoSelectInitialCity
          ? _matchCityInCatalog(widget.initialCity, catalog)
          : null;

      if (matchedInitial != null) {
        final isPlaceholder =
            _isSinglePlaceholderInCatalog(catalog, matchedInitial);
        if (!isPlaceholder) {
          setState(() {
            _catalog = catalog;
            _cities = cities;
            _selectedCity = matchedInitial;
            _selectedStreet = null;
            _selectedHouse = null;
            _housesMap = const {};
            _sortedHouses = const [];
            _step = _AddressStep.street;
            _loadingCatalog = false;
          });
          return;
        }
        setState(() {
          _catalog = catalog;
          _cities = cities;
          _selectedCity = matchedInitial;
          _loadingCatalog = false;
        });
        await _pickCity(matchedInitial);
        return;
      }

      setState(() {
        _catalog = catalog;
        _cities = cities;
        _loadingCatalog = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingCatalog = false;
        _error = 'Не вдалося завантажити список населених пунктів ДТЕК.';
      });
    }
  }

  Future<void> _pickCity(String city) async {
    final streets = _catalog[city] ?? const [];
    _searchController.clear();
    setState(() {
      _selectedCity = city;
      _selectedStreet = null;
      _selectedHouse = null;
      _housesMap = const {};
      _sortedHouses = const [];
      _error = null;
    });

    // Some small villages on DTEK have streets == [""] or ["."].
    if (_isSinglePlaceholderInCatalog(_catalog, city)) {
      await _pickStreet(streets.isEmpty ? '' : streets.first);
    } else {
      setState(() => _step = _AddressStep.street);
    }
  }

  Future<void> _pickStreet(String street) async {
    final city = _selectedCity;
    if (city == null) return;
    _searchController.clear();
    setState(() {
      _selectedStreet = street;
      _selectedHouse = null;
      _step = _AddressStep.house;
      _loadingHouses = true;
      _error = null;
    });
    try {
      final map = await _service.fetchHousesForStreet(
        city: city,
        street: street,
      );
      if (!mounted ||
          _step != _AddressStep.house ||
          _selectedCity != city ||
          _selectedStreet != street) {
        return;
      }
      final sorted = DtekHouseParser.sortHouseNumbers(map.keys);
      setState(() {
        _housesMap = map;
        _sortedHouses = sorted;
        _loadingHouses = false;
      });
      if (sorted.length == 1 && sorted.first == '-') {
        _pickHouse('-');
      }
    } catch (e) {
      if (!mounted ||
          _step != _AddressStep.house ||
          _selectedCity != city ||
          _selectedStreet != street) {
        return;
      }
      setState(() {
        _loadingHouses = false;
        _error = 'Не вдалося отримати перелік будинків від ДТЕК.';
      });
    }
  }

  void _pickHouse(String house) {
    setState(() {
      _selectedHouse = house;
      _step = _AddressStep.confirm;
      _error = null;
    });
  }

  void _goBack() {
    _searchController.clear();
    setState(() {
      _error = null;
      switch (_step) {
        case _AddressStep.city:
          Navigator.of(context).pop();
          break;
        case _AddressStep.street:
          _selectedCity = null;
          _selectedStreet = null;
          _selectedHouse = null;
          _step = _AddressStep.city;
          break;
        case _AddressStep.house:
          _loadingHouses = false;
          final backToCity =
              _isSinglePlaceholderInCatalog(_catalog, _selectedCity);
          if (backToCity) {
            _selectedCity = null;
            _selectedStreet = null;
            _selectedHouse = null;
            _step = _AddressStep.city;
          } else {
            _step = _AddressStep.street;
          }
          break;
        case _AddressStep.confirm:
          _step = _AddressStep.house;
          break;
      }
    });
  }

  void _submit() {
    final city = _selectedCity;
    final street = _selectedStreet ?? '';
    final house = _selectedHouse ?? '';
    if (city == null) return;
    final status = _housesMap[house];
    final groups = status?.groups ?? const <String>[];
    final primaryGroup = groups.isNotEmpty ? groups.first : 'GPV2.1';

    final address = SavedAddress(
      id: AddressStorageService.generateAddressId(city, street, house),
      city: city,
      street: street,
      house: house,
      label: _labelController.text.trim(),
      groups: groups,
      preferredGroup: primaryGroup,
      notifyOutages: _notifyOutages,
      createdAt: DateTime.now().millisecondsSinceEpoch,
    );

    Navigator.of(context).pop(
      AddedAddressResult(address: address, initialStatus: status),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final media = MediaQuery.sizeOf(context);
    final dialogHeight = (media.height * 0.72).clamp(360.0, 560.0);

    return AlertDialog(
      titlePadding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
      contentPadding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
      title: Row(
        children: [
          if (_step != _AddressStep.city)
            IconButton(
              icon: const Icon(Icons.arrow_back_rounded, size: 20),
              visualDensity: VisualDensity.compact,
              tooltip: 'Назад',
              onPressed: _goBack,
            ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  _stepTitle(),
                  style: const TextStyle(
                      fontSize: 17, fontWeight: FontWeight.bold),
                ),
                if (_stepBreadcrumb().isNotEmpty) _buildBreadcrumb(colors),
              ],
            ),
          ),
          if (_step == _AddressStep.city && !_loadingCatalog)
            IconButton(
              icon: const Icon(Icons.refresh_rounded, size: 20),
              tooltip: 'Оновити довідник ДТЕК',
              onPressed: () => _loadCatalog(forceRefresh: true),
            ),
        ],
      ),
      content: SizedBox(
        width: 440,
        height: dialogHeight,
        child: _buildStepBody(context),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Скасувати'),
        ),
        if (_step == _AddressStep.confirm)
          FilledButton.icon(
            onPressed: _submit,
            icon: const Icon(Icons.check_rounded, size: 18),
            label: const Text('Зберегти адресу'),
          ),
      ],
    );
  }

  String _stepTitle() {
    switch (_step) {
      case _AddressStep.city:
        return 'Оберіть населений пункт';
      case _AddressStep.street:
        return 'Оберіть вулицю';
      case _AddressStep.house:
        return 'Оберіть будинок';
      case _AddressStep.confirm:
        return 'Підтвердження адреси';
    }
  }

  String _stepBreadcrumb() {
    final parts = <String>[];
    if (_selectedCity != null && _step != _AddressStep.city) {
      parts.add(_selectedCity!);
    }
    if (_selectedStreet != null &&
        _selectedStreet!.trim().isNotEmpty &&
        _selectedStreet!.trim() != '.' &&
        (_step == _AddressStep.house || _step == _AddressStep.confirm)) {
      parts.add(_selectedStreet!);
    }
    if (_selectedHouse != null &&
        _selectedHouse!.trim().isNotEmpty &&
        _selectedHouse != '-' &&
        _step == _AddressStep.confirm) {
      parts.add('буд. $_selectedHouse');
    }
    return parts.join(' · ');
  }

  Widget _buildBreadcrumb(ColorScheme colors) {
    final text = _stepBreadcrumb();
    final textStyle = TextStyle(
      fontSize: 11.5,
      fontWeight: FontWeight.normal,
      color: colors.onSurfaceVariant,
    );
    if (!_canSwitchCityFromBreadcrumb) {
      return Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: textStyle,
      );
    }
    return Semantics(
      button: true,
      label: 'Змінити населений пункт',
      child: InkWell(
        borderRadius: BorderRadius.circular(4),
        onTap: _goBack,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: textStyle,
              ),
            ),
            Text(' · ', style: textStyle),
            Text(
              'Змінити',
              style: textStyle.copyWith(
                color: colors.primary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStepBody(BuildContext context) {
    switch (_step) {
      case _AddressStep.city:
        if (_loadingCatalog) {
          return _buildLoading('Завантажуємо довідник адрес ДТЕК...');
        }
        if (_error != null) {
          return _buildError(_error!, () => _loadCatalog(forceRefresh: true));
        }
        return _buildSearchList(
          hint: 'Наприклад: Бровари, Бориспіль, Ірпінь...',
          items: DtekHouseParser.searchNormalized(
            _cities,
            _searchController.text,
            limit: 80,
          ),
          icon: Icons.location_city_rounded,
          onSelect: _pickCity,
          recentCities: _resolvedRecentCities(),
        );

      case _AddressStep.street:
        final streets = _catalog[_selectedCity] ?? const [];
        return _buildSearchList(
          hint: 'Пошук вулиці або провулку...',
          items: DtekHouseParser.searchNormalized(
            streets,
            _searchController.text,
            limit: 80,
          ),
          icon: Icons.signpost_outlined,
          onSelect: _pickStreet,
        );

      case _AddressStep.house:
        if (_loadingHouses) {
          return _buildLoading('Запитуємо будинки та статус відключень...');
        }
        if (_error != null) {
          return _buildError(_error!, () => _pickStreet(_selectedStreet ?? ''));
        }
        return _buildHouseList(context);

      case _AddressStep.confirm:
        return _buildConfirmStep(context);
    }
  }

  Widget _buildLoading(String message) {
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const CircularProgressIndicator(),
          const SizedBox(height: 16),
          Text(
            message,
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 13),
          ),
        ],
      ),
    );
  }

  Widget _buildError(String message, VoidCallback onRetry) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off_rounded, size: 40, color: Colors.orange),
            const SizedBox(height: 12),
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 16),
            FilledButton.tonalIcon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Спробувати ще раз'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSearchList({
    required String hint,
    required List<String> items,
    required IconData icon,
    required ValueChanged<String> onSelect,
    List<String> recentCities = const [],
  }) {
    final showRecentStrip =
        recentCities.isNotEmpty && _searchController.text.trim().isEmpty;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _searchController,
          autofocus: true,
          decoration: InputDecoration(
            hintText: hint,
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
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
          ),
          onChanged: (_) => setState(() {}),
        ),
        if (showRecentStrip) _buildRecentCitiesStrip(context, recentCities),
        SizedBox(height: showRecentStrip ? 4 : 8),
        Expanded(
          child: items.isEmpty
              ? const Center(
                  child: Text(
                    'Нічого не знайдено',
                    style: TextStyle(color: Colors.grey),
                  ),
                )
              : ListView.separated(
                  itemCount: items.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final item = items[index];
                    return ListTile(
                      dense: true,
                      leading: Icon(icon, size: 18),
                      title: Text(item, style: const TextStyle(fontSize: 14)),
                      trailing: const Icon(Icons.chevron_right_rounded, size: 18),
                      onTap: () => onSelect(item),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildRecentCitiesStrip(
    BuildContext context,
    List<String> recentCities,
  ) {
    final colors = Theme.of(context).colorScheme;
    final label = widget.recentCitiesLabel ??
        (recentCities.length == 1 ? 'Нещодавно обране' : 'Ваші міста');
    return Padding(
      padding: const EdgeInsets.only(top: 8, bottom: 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: colors.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: recentCities.map((city) {
              return ActionChip(
                avatar: Icon(
                  Icons.location_on_outlined,
                  size: 15,
                  color: colors.onSurfaceVariant,
                ),
                label: Text(
                  city,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                  ),
                ),
                visualDensity: VisualDensity.compact,
                onPressed: () => _pickCity(city),
              );
            }).toList(),
          ),
          const SizedBox(height: 10),
          Divider(
            height: 1,
            color: colors.outlineVariant.withValues(alpha: 0.45),
          ),
          const SizedBox(height: 8),
          Text(
            'Усі населені пункти',
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: colors.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHouseList(BuildContext context) {
    final query = _searchController.text.trim().toLowerCase();
    final filtered = query.isEmpty
        ? _sortedHouses
        : _sortedHouses
            .where((h) => h.toLowerCase().contains(query))
            .toList();

    return Column(
      children: [
        TextField(
          controller: _searchController,
          autofocus: true,
          decoration: InputDecoration(
            hintText: 'Номер будинку (наприклад: 10А)...',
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
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
          ),
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: 8),
        Expanded(
          child: filtered.isEmpty
              ? const Center(
                  child: Text(
                    'Будинок не знайдено',
                    style: TextStyle(color: Colors.grey),
                  ),
                )
              : ListView.separated(
                  itemCount: filtered.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (context, index) {
                    final house = filtered[index];
                    final status = _housesMap[house];
                    final groupsLabel = status != null && status.groups.isNotEmpty
                        ? status.groups
                            .map(AppFormatters.formatGroupName)
                            .join(', ')
                        : 'Черга не вказана';
                    final dotColor = _dotColorFor(status?.kind);

                    return ListTile(
                      dense: true,
                      leading: Icon(Icons.circle, size: 10, color: dotColor),
                      title: Text(
                        house == '-' ? 'Без номера будинку' : 'Буд. $house',
                        style: const TextStyle(
                            fontSize: 14, fontWeight: FontWeight.w600),
                      ),
                      subtitle: Text(
                        status != null && status.kind.isOutageActive
                            ? '$groupsLabel · ${status.reasonLabel}'
                            : groupsLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontSize: 11.5),
                      ),
                      trailing: const Icon(Icons.chevron_right_rounded, size: 18),
                      onTap: () => _pickHouse(house),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget _buildConfirmStep(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final status = _housesMap[_selectedHouse];
    final groups = status?.groups ?? const <String>[];

    return SingleChildScrollView(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: colors.onSurface.withValues(alpha: 0.05),
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                  color: colors.outlineVariant.withValues(alpha: 0.4)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  [
                    _selectedCity,
                    if (_selectedStreet != null &&
                        _selectedStreet!.trim().isNotEmpty &&
                        _selectedStreet!.trim() != '.')
                      _selectedStreet,
                    if (_selectedHouse != null &&
                        _selectedHouse!.trim().isNotEmpty &&
                        _selectedHouse != '-')
                      _selectedHouse,
                  ].join(', '),
                  style: const TextStyle(
                      fontSize: 14, fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 8),
                if (groups.isNotEmpty)
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: groups
                        .map((g) => Chip(
                              visualDensity: VisualDensity.compact,
                              label: Text(AppFormatters.formatGroupName(g),
                                  style: const TextStyle(fontSize: 12)),
                            ))
                        .toList(),
                  )
                else
                  Text(
                    'Чергу відключень ДТЕК не вказав (використовуватиметься Група 2.1)',
                    style: TextStyle(
                        fontSize: 12, color: colors.onSurfaceVariant),
                  ),
                if (status != null) ...[
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Icon(Icons.circle,
                          size: 10, color: _dotColorFor(status.kind)),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          status.kind == HouseOutageKind.powerOn
                              ? 'Наразі за даними ДТЕК відключень немає'
                              : '${status.reasonLabel}'
                                  '${status.endDate.isNotEmpty ? ' (до ${status.endDate})' : ''}',
                          style: const TextStyle(fontSize: 12.5),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(height: 16),
          Text(
            'Назва адреси (необовʼязково)',
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: colors.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: _labelPresets.map((preset) {
              final selected = _labelController.text.trim() == preset;
              return ChoiceChip(
                label: Text(preset),
                selected: selected,
                onSelected: (val) {
                  setState(() {
                    _labelController.text = val ? preset : '';
                  });
                },
              );
            }).toList(),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _labelController,
            decoration: InputDecoration(
              hintText: 'Або введіть власну назву...',
              isDense: true,
              border:
                  OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
            ),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 12),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text(
              'Сповіщення про аварії в будинку',
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
            ),
            subtitle: const Text(
              'Повідомляти про аварійні, екстрені та планові відключення з орієнтовним часом відновлення',
              style: TextStyle(fontSize: 12),
            ),
            value: _notifyOutages,
            onChanged: (val) => setState(() => _notifyOutages = val),
          ),
        ],
      ),
    );
  }

  static Color _dotColorFor(HouseOutageKind? kind) {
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
      case null:
        return Colors.grey;
    }
  }
}
