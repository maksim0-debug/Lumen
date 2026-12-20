import 'package:flutter/material.dart';

import '../../models/address_models.dart';
import '../../models/dtek_region.dart';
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

/// Guided, searchable address picker for DTEK Kyiv city (KEM) and
/// Kyiv Oblast (KREM) power grids.
class AddAddressDialog extends StatefulWidget {
  final DtekAddressService? addressService;
  final DtekAddressService Function(DtekRegion region)? addressServiceForRegion;
  final String? initialCity;
  final DtekRegion? initialRegion;
  final List<String> recentCities;
  final String? recentCitiesLabel;

  const AddAddressDialog({
    super.key,
    this.addressService,
    this.addressServiceForRegion,
    this.initialCity,
    this.initialRegion,
    this.recentCities = const [],
    this.recentCitiesLabel,
  });

  static Future<AddedAddressResult?> show(
    BuildContext context, {
    DtekAddressService? addressService,
    DtekAddressService Function(DtekRegion region)? addressServiceForRegion,
    String? initialCity,
    DtekRegion? initialRegion,
    List<String> recentCities = const [],
    String? recentCitiesLabel,
  }) {
    return showDialog<AddedAddressResult>(
      context: context,
      builder: (_) => AddAddressDialog(
        addressService: addressService,
        addressServiceForRegion: addressServiceForRegion,
        initialCity: initialCity,
        initialRegion: initialRegion,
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
  static const String _kyivCityLabel = 'м. Київ';
  static const int _searchLimit = 80;

  late final DtekAddressService _kremService;
  DtekAddressService? _kemService;

  _AddressStep _step = _AddressStep.city;
  final Map<DtekRegion, Map<String, List<String>>> _catalogsByRegion = {};
  final Map<DtekRegion, bool> _loadingRegionCatalog = {
    DtekRegion.krem: true,
    DtekRegion.kem: false,
  };
  final Map<DtekRegion, String?> _regionCatalogError = {};

  bool _loadingHouses = false;
  String? _error;

  List<String> _kremCities = const [];
  DtekRegion _selectedRegion = DtekRegion.krem;
  String? _selectedCity;
  String? _selectedStreet;
  Map<String, HouseOutageStatus> _housesMap = const {};
  List<String> _sortedHouses = const [];
  String? _selectedHouse;

  final TextEditingController _searchController = TextEditingController();
  final TextEditingController _labelController = TextEditingController();
  bool _notifyOutages = true;

  static const _labelPresets = ['Дім', 'Робота', 'Батьки', 'Дача'];

  DtekAddressService _serviceFor(DtekRegion region) {
    final factory = widget.addressServiceForRegion;
    if (factory != null) return factory(region);
    if (region == DtekRegion.kem) {
      return _kemService ??= DtekAddressService.forRegion(DtekRegion.kem);
    }
    return _kremService;
  }

  Map<String, List<String>> get _activeCatalog =>
      _catalogsByRegion[_selectedRegion] ?? const {};

  Map<String, List<String>> get _kremCatalog =>
      _catalogsByRegion[DtekRegion.krem] ?? const {};

  bool get _loadingKremCatalog => _loadingRegionCatalog[DtekRegion.krem] ?? false;

  bool get _loadingKemCatalog => _loadingRegionCatalog[DtekRegion.kem] ?? false;

  @override
  void initState() {
    super.initState();
    _kremService = widget.addressService ??
        widget.addressServiceForRegion?.call(DtekRegion.krem) ??
        DtekAddressService();
    final initialRegion = widget.initialRegion;
    final initialCity = widget.initialCity?.trim();
    if (initialRegion == DtekRegion.kem &&
        initialCity != null &&
        initialCity.isNotEmpty) {
      // Lazy-load only KEM when the caller explicitly requested Kyiv city.
      _selectedRegion = DtekRegion.kem;
      _selectedCity = _kyivCityLabel;
      _step = _AddressStep.street;
      _loadKremCatalog(autoSelectInitialCity: false);
      _loadKemCatalog();
    } else {
      _loadKremCatalog(autoSelectInitialCity: true);
    }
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

  static bool _matchesPinnedKyivQuery(String rawQuery) {
    final ascii = rawQuery
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'\s+'), ' ');
    if (ascii.isEmpty) return true;
    if ('kyiv'.startsWith(ascii) || 'kiev'.startsWith(ascii)) return true;
    final q = ascii.replaceAll('i', 'і');
    final stripped = q.replaceFirst(RegExp(r'^м\.\s*'), '').trim();
    if (stripped.isEmpty) return true;
    return 'київ'.startsWith(stripped) ||
        'м. київ'.startsWith(q) ||
        stripped.contains('київ');
  }

  List<String> _resolvedRecentCities() {
    if (widget.recentCities.isEmpty || _kremCatalog.isEmpty) return const [];
    final seen = <String>{};
    final result = <String>[];
    for (final candidate in widget.recentCities) {
      final matched = _matchCityInCatalog(candidate, _kremCatalog);
      if (matched != null && seen.add(matched)) {
        result.add(matched);
      }
    }
    return result;
  }

  bool get _canSwitchCityFromBreadcrumb =>
      _step == _AddressStep.street ||
      (_step == _AddressStep.house &&
          _isSinglePlaceholderInCatalog(_activeCatalog, _selectedCity));

  Future<void> _loadKremCatalog({
    bool forceRefresh = false,
    bool autoSelectInitialCity = false,
  }) async {
    setState(() {
      _loadingRegionCatalog[DtekRegion.krem] = true;
      _regionCatalogError[DtekRegion.krem] = null;
    });
    try {
      final catalog = await _serviceFor(DtekRegion.krem)
          .fetchStreetsCatalog(forceRefresh: forceRefresh);
      if (!mounted) return;
      final cities = catalog.keys.toList()..sort();
      _catalogsByRegion[DtekRegion.krem] = catalog;

      final canAutoSelect = autoSelectInitialCity &&
          widget.initialRegion != DtekRegion.kem &&
          _step == _AddressStep.city;
      final matchedInitial = canAutoSelect
          ? _matchCityInCatalog(widget.initialCity, catalog)
          : null;

      if (matchedInitial != null) {
        final isPlaceholder =
            _isSinglePlaceholderInCatalog(catalog, matchedInitial);
        if (!isPlaceholder) {
          setState(() {
            _kremCities = cities;
            _selectedRegion = DtekRegion.krem;
            _selectedCity = matchedInitial;
            _selectedStreet = null;
            _selectedHouse = null;
            _housesMap = const {};
            _sortedHouses = const [];
            _step = _AddressStep.street;
            _loadingRegionCatalog[DtekRegion.krem] = false;
          });
          return;
        }
        setState(() {
          _kremCities = cities;
          _selectedRegion = DtekRegion.krem;
          _selectedCity = matchedInitial;
          _loadingRegionCatalog[DtekRegion.krem] = false;
        });
        await _pickCity(matchedInitial, region: DtekRegion.krem);
        return;
      }

      setState(() {
        _kremCities = cities;
        _loadingRegionCatalog[DtekRegion.krem] = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingRegionCatalog[DtekRegion.krem] = false;
        _regionCatalogError[DtekRegion.krem] =
            'Не вдалося завантажити список населених пунктів області.';
      });
    }
  }

  Future<void> _loadKemCatalog({bool forceRefresh = false}) async {
    if (!forceRefresh &&
        (_catalogsByRegion[DtekRegion.kem]?.isNotEmpty ?? false)) {
      return;
    }
    setState(() {
      _loadingRegionCatalog[DtekRegion.kem] = true;
      _regionCatalogError[DtekRegion.kem] = null;
    });
    try {
      final catalog = await _serviceFor(DtekRegion.kem)
          .fetchStreetsCatalog(forceRefresh: forceRefresh);
      if (!mounted) return;
      setState(() {
        _catalogsByRegion[DtekRegion.kem] = catalog;
        _loadingRegionCatalog[DtekRegion.kem] = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loadingRegionCatalog[DtekRegion.kem] = false;
        _regionCatalogError[DtekRegion.kem] =
            'Не вдалося завантажити довідник вулиць м. Києва.';
      });
    }
  }

  List<String> _streetsForSelectedCity() {
    final catalog = _activeCatalog;
    final city = _selectedCity;
    if (city == null) return const [];
    final exact = catalog[city];
    if (exact != null) return exact;
    if (_selectedRegion == DtekRegion.kem && catalog.isNotEmpty) {
      return catalog.values.first;
    }
    return const [];
  }

  Future<void> _pickCity(
    String city, {
    DtekRegion region = DtekRegion.krem,
  }) async {
    _searchController.clear();
    setState(() {
      _selectedRegion = region;
      _selectedCity = region == DtekRegion.kem ? _kyivCityLabel : city;
      _selectedStreet = null;
      _selectedHouse = null;
      _housesMap = const {};
      _sortedHouses = const [];
      _error = null;
    });

    if (region == DtekRegion.kem) {
      setState(() => _step = _AddressStep.street);
      await _loadKemCatalog();
      return;
    }

    final streets = _kremCatalog[city] ?? const [];
    // Some small villages on DTEK have streets == [""] or ["."].
    if (_isSinglePlaceholderInCatalog(_kremCatalog, city)) {
      await _pickStreet(streets.isEmpty ? '' : streets.first);
    } else {
      setState(() => _step = _AddressStep.street);
    }
  }

  Future<void> _pickStreet(String street) async {
    final region = _selectedRegion;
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
      final map = await _serviceFor(region).fetchHousesForStreet(
        city: region == DtekRegion.kem
            ? (DtekRegionConfig.kem.fixedCityName ?? _kyivCityLabel)
            : city,
        street: street,
      );
      if (!mounted ||
          _step != _AddressStep.house ||
          _selectedRegion != region ||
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
          _selectedRegion != region ||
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
              _isSinglePlaceholderInCatalog(_activeCatalog, _selectedCity);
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

  void _switchFromKyivToOblast() {
    final query = _searchController.text;
    setState(() {
      _selectedRegion = DtekRegion.krem;
      _selectedCity = null;
      _selectedStreet = null;
      _selectedHouse = null;
      _housesMap = const {};
      _sortedHouses = const [];
      _error = null;
      _step = _AddressStep.city;
    });
    _searchController.text = query;
    _searchController.selection = TextSelection.collapsed(offset: query.length);
  }

  void _submit() {
    final city = _selectedCity;
    final street = _selectedStreet ?? '';
    final house = _selectedHouse ?? '';
    if (city == null) return;
    final status = _housesMap[house];
    final groups = status?.groups ?? const <String>[];
    final primaryGroup = groups.isNotEmpty
        ? groups.first
        : (_selectedRegion == DtekRegion.krem ? 'GPV2.1' : '');

    final address = SavedAddress(
      id: AddressStorageService.generateAddressId(city, street, house),
      region: _selectedRegion,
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
          if (_step == _AddressStep.city && !_loadingKremCatalog)
            IconButton(
              icon: const Icon(Icons.refresh_rounded, size: 20),
              tooltip: 'Оновити довідник ДТЕК',
              onPressed: () => _loadKremCatalog(forceRefresh: true),
            ),
          if (_step == _AddressStep.street &&
              _selectedRegion == DtekRegion.kem &&
              !_loadingKemCatalog)
            IconButton(
              icon: const Icon(Icons.refresh_rounded, size: 20),
              tooltip: 'Оновити вулиці м. Києва',
              onPressed: () => _loadKemCatalog(forceRefresh: true),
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
        return _buildCityStep(context);

      case _AddressStep.street:
        if (_selectedRegion == DtekRegion.kem) {
          if (_loadingKemCatalog) {
            return _buildLoading('Завантажуємо вулиці м. Києва...');
          }
          final kemError = _regionCatalogError[DtekRegion.kem];
          if (kemError != null) {
            return _buildError(
              kemError,
              () => _loadKemCatalog(forceRefresh: true),
            );
          }
        }
        final streets = _streetsForSelectedCity();
        final query = _searchController.text.trim();
        final filtered = DtekHouseParser.searchNormalized(
          streets,
          _searchController.text,
          limit: _searchLimit,
        );
        return _buildSearchList(
          hint: 'Пошук вулиці або провулку...',
          items: filtered,
          icon: Icons.signpost_outlined,
          onSelect: _pickStreet,
          footerHint: _selectedRegion == DtekRegion.kem &&
                  query.isEmpty &&
                  filtered.length >= _searchLimit
              ? 'Показано перші $_searchLimit — введіть назву для пошуку'
              : null,
          emptyWidget: _selectedRegion == DtekRegion.kem && query.isNotEmpty
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Text(
                      'Вулицю не знайдено у м. Києві',
                      style: TextStyle(color: Colors.grey),
                    ),
                    const SizedBox(height: 10),
                    TextButton.icon(
                      key: const ValueKey('add_address_switch_to_oblast'),
                      onPressed: _switchFromKyivToOblast,
                      icon: const Icon(Icons.map_outlined, size: 17),
                      label: const Text(
                        'Не знайшли вулицю? Перевірте Київську область',
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ],
                )
              : null,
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

  Widget _buildCityStep(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final query = _searchController.text;
    final showPinnedKyiv = _matchesPinnedKyivQuery(query);
    final oblastItems = DtekHouseParser.searchNormalized(
      _kremCities,
      query,
      limit: _searchLimit,
    );
    final recentCities = _resolvedRecentCities();
    final showRecentStrip = recentCities.isNotEmpty && query.trim().isEmpty;
    final kremError = _regionCatalogError[DtekRegion.krem];

    final entries = <Widget>[];
    if (showPinnedKyiv) {
      entries.add(
        ListTile(
          key: const ValueKey('add_address_pinned_kyiv'),
          dense: true,
          leading: Icon(Icons.location_city_rounded,
              size: 20, color: colors.primary),
          title: const Text(
            _kyivCityLabel,
            style: TextStyle(fontSize: 14.5, fontWeight: FontWeight.w700),
          ),
          subtitle: Text(
            DtekRegionConfig.kem.operatorName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 11.5, color: colors.onSurfaceVariant),
          ),
          trailing: const Icon(Icons.chevron_right_rounded, size: 18),
          onTap: () => _pickCity(_kyivCityLabel, region: DtekRegion.kem),
        ),
      );
      entries.add(
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
          child: Row(
            children: [
              Text(
                'Київська область',
                style: TextStyle(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                  color: colors.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Divider(
                  height: 1,
                  color: colors.outlineVariant.withValues(alpha: 0.45),
                ),
              ),
            ],
          ),
        ),
      );
    }

    if (_loadingKremCatalog) {
      entries.add(
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 20, horizontal: 16),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: 12),
              Flexible(
                child: Text(
                  'Завантажуємо населені пункти області...',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    } else if (kremError != null) {
      entries.add(
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                kremError,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12.5, color: colors.error),
              ),
              const SizedBox(height: 8),
              FilledButton.tonalIcon(
                onPressed: () => _loadKremCatalog(forceRefresh: true),
                icon: const Icon(Icons.refresh_rounded, size: 17),
                label: const Text('Спробувати ще раз'),
              ),
            ],
          ),
        ),
      );
    } else if (oblastItems.isEmpty && !showPinnedKyiv) {
      entries.add(
        const Padding(
          padding: EdgeInsets.symmetric(vertical: 32),
          child: Center(
            child: Text(
              'Нічого не знайдено',
              style: TextStyle(color: Colors.grey),
            ),
          ),
        ),
      );
    } else {
      for (var i = 0; i < oblastItems.length; i++) {
        final item = oblastItems[i];
        entries.add(
          ListTile(
            dense: true,
            leading: const Icon(Icons.location_city_rounded, size: 18),
            title: Text(item, style: const TextStyle(fontSize: 14)),
            trailing: const Icon(Icons.chevron_right_rounded, size: 18),
            onTap: () => _pickCity(item, region: DtekRegion.krem),
          ),
        );
        if (i < oblastItems.length - 1) {
          entries.add(const Divider(height: 1));
        }
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        TextField(
          controller: _searchController,
          autofocus: true,
          decoration: InputDecoration(
            hintText: 'Наприклад: Київ, Бровари, Бориспіль, Ірпінь...',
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
          child: ListView(
            children: entries,
          ),
        ),
      ],
    );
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
    String? footerHint,
    Widget? emptyWidget,
  }) {
    final colors = Theme.of(context).colorScheme;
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
        const SizedBox(height: 8),
        Expanded(
          child: items.isEmpty
              ? Center(
                  child: emptyWidget ??
                      const Text(
                        'Нічого не знайдено',
                        style: TextStyle(color: Colors.grey),
                      ),
                )
              : ListView.separated(
                  itemCount: items.length + (footerHint != null ? 1 : 0),
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (context, index) {
                    if (footerHint != null && index == items.length) {
                      return Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 10),
                        child: Text(
                          footerHint,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 11.5,
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      );
                    }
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
                    _selectedRegion == DtekRegion.kem
                        ? 'Чергу відключень ДТЕК не вказав (адресу буде збережено лише для статусу будинку)'
                        : 'Чергу відключень ДТЕК не вказав (використовуватиметься Група 2.1)',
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
