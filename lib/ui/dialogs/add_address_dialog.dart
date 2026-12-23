import 'dart:async';

import 'package:flutter/material.dart';

import '../../models/address_models.dart';
import '../../models/dtek_region.dart';
import '../../models/kyiv_oblast_raion.dart';
import '../../services/address_storage_service.dart';
import '../../services/dtek_address_service.dart';
import '../../services/dtek_house_parser.dart';
import '../../services/kyiv_oblast_raion_directory.dart';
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
  static final RegExp _whitespacePattern = RegExp(r'\s+');
  static final RegExp _cityPrefixPattern = RegExp(r'^м\.?\s*');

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
  Map<String, int> _kremCityBuckets = const {};
  List<String> _cachedStreets = const [];
  DtekRegion _selectedRegion = DtekRegion.krem;
  String? _selectedCity;
  String? _selectedStreet;
  Map<String, HouseOutageStatus> _housesMap = const {};
  List<String> _sortedHouses = const [];
  String? _selectedHouse;

  int _kremCatalogRequestId = 0;
  int _kemCatalogRequestId = 0;
  int _housesRequestId = 0;
  bool _userInteractedWithCityStep = false;

  final TextEditingController _searchController = TextEditingController();
  final TextEditingController _labelController = TextEditingController();
  final _RestorableScrollController _cityScrollController =
      _RestorableScrollController();
  final _RestorableScrollController _streetScrollController =
      _RestorableScrollController();
  final _RestorableScrollController _houseScrollController =
      _RestorableScrollController();
  String _citySearchQuery = '';
  String _streetSearchQuery = '';
  String _houseSearchQuery = '';
  bool _notifyOutages = true;
  KyivOblastRaion? _selectedRaionOverride;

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
      _loadingRegionCatalog[DtekRegion.kem] = true;
      unawaited(_loadKremCatalog(autoSelectInitialCity: false, notifyStart: false));
      unawaited(_loadKemCatalog(notifyStart: false));
    } else {
      unawaited(_loadKremCatalog(autoSelectInitialCity: true, notifyStart: false));
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    _labelController.dispose();
    _cityScrollController.dispose();
    _streetScrollController.dispose();
    _houseScrollController.dispose();
    super.dispose();
  }

  void _setSearchText(String text) {
    _searchController.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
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
    if (!DtekHouseParser.hasOnlyPlaceholderStreets(streets)) return false;
    // Only auto-skip the street picker when at most one distinct non-empty
    // placeholder exists; otherwise users need the street list to reach all buckets.
    final distinctNonEmpty = streets
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toSet();
    return distinctNonEmpty.length <= 1;
  }

  static int _bucketForTier(int tier) {
    if (tier == 0) return 0;
    if (tier <= 2) return 1;
    return 2;
  }

  static bool _matchesPinnedKyivQuery(String rawQuery) {
    final ascii = rawQuery
        .trim()
        .toLowerCase()
        .replaceAll(_whitespacePattern, ' ');
    if (ascii.isEmpty) return true;
    if ('kyiv'.startsWith(ascii) || 'kiev'.startsWith(ascii)) return true;
    final q = ascii.replaceAll('i', 'і');
    final stripped = q.replaceFirst(_cityPrefixPattern, '').trim();
    if (stripped.isEmpty) return true;
    return 'київ'.startsWith(stripped) || 'м. київ'.startsWith(q);
  }

  List<String> _resolvedRecentCities() {
    if (widget.recentCities.isEmpty || _kremCatalog.isEmpty) return const [];
    final seen = <String>{};
    final result = <String>[];
    for (final candidate in widget.recentCities) {
      if (DtekHouseParser.isKyivCityEntry(candidate)) continue;
      final matched = _matchCityInCatalog(candidate, _kremCatalog);
      if (matched != null && seen.add(matched)) {
        result.add(matched);
      }
    }
    return result;
  }

  void _refreshCachedStreets() {
    final catalog = _activeCatalog;
    final city = _selectedCity;
    if (city == null) {
      _cachedStreets = const [];
      return;
    }
    final exact = catalog[city];
    final raw = exact ??
        ((_selectedRegion == DtekRegion.kem && catalog.isNotEmpty)
            ? catalog.values.first
            : const <String>[]);
    _cachedStreets = DtekHouseParser.sortStreetsWithPlaceholdersLast(raw);
  }

  bool get _canSwitchCityFromBreadcrumb =>
      _step == _AddressStep.street ||
      (_step == _AddressStep.house &&
          _isSinglePlaceholderInCatalog(_activeCatalog, _selectedCity));

  Future<void> _loadKremCatalog({
    bool forceRefresh = false,
    bool autoSelectInitialCity = false,
    bool notifyStart = true,
  }) async {
    final requestId = ++_kremCatalogRequestId;
    if (notifyStart) {
      setState(() {
        _loadingRegionCatalog[DtekRegion.krem] = true;
        _regionCatalogError[DtekRegion.krem] = null;
      });
    } else {
      _loadingRegionCatalog[DtekRegion.krem] = true;
      _regionCatalogError[DtekRegion.krem] = null;
    }
    try {
      final catalog = await _serviceFor(DtekRegion.krem)
          .fetchStreetsCatalog(forceRefresh: forceRefresh);
      if (!mounted || requestId != _kremCatalogRequestId) return;
      final cities = DtekHouseParser.sortOblastCities(catalog)
          .where((city) => !DtekHouseParser.isKyivCityEntry(city))
          .toList(growable: false);
      final buckets = <String, int>{
        for (final city in cities)
          city: _bucketForTier(
            DtekHouseParser.citySortTier(city, catalog[city] ?? const []),
          ),
      };
      _catalogsByRegion[DtekRegion.krem] = catalog;

      final canAutoSelect = autoSelectInitialCity &&
          !_userInteractedWithCityStep &&
          _searchController.text.trim().isEmpty &&
          widget.initialRegion != DtekRegion.kem &&
          _step == _AddressStep.city;
      final rawMatchedInitial = canAutoSelect
          ? _matchCityInCatalog(widget.initialCity, catalog)
          : null;
      final matchedInitial = rawMatchedInitial != null &&
              !DtekHouseParser.isKyivCityEntry(rawMatchedInitial)
          ? rawMatchedInitial
          : null;

      if (matchedInitial != null) {
        final isPlaceholder =
            _isSinglePlaceholderInCatalog(catalog, matchedInitial);
        if (!isPlaceholder) {
          _searchController.clear();
          setState(() {
            _kremCities = cities;
            _kremCityBuckets = buckets;
            _selectedRegion = DtekRegion.krem;
            _selectedCity = matchedInitial;
            _selectedStreet = null;
            _selectedHouse = null;
            _housesMap = const {};
            _sortedHouses = const [];
            _refreshCachedStreets();
            _step = _AddressStep.street;
            _loadingRegionCatalog[DtekRegion.krem] = false;
          });
          return;
        }
        setState(() {
          _kremCities = cities;
          _kremCityBuckets = buckets;
          _selectedRegion = DtekRegion.krem;
          _selectedCity = matchedInitial;
          _refreshCachedStreets();
          _loadingRegionCatalog[DtekRegion.krem] = false;
        });
        await _pickCity(matchedInitial, region: DtekRegion.krem);
        return;
      }

      setState(() {
        _kremCities = cities;
        _kremCityBuckets = buckets;
        if (_selectedRegion == DtekRegion.krem && _selectedCity != null) {
          _refreshCachedStreets();
        }
        _loadingRegionCatalog[DtekRegion.krem] = false;
      });
    } catch (e) {
      if (!mounted || requestId != _kremCatalogRequestId) return;
      setState(() {
        _loadingRegionCatalog[DtekRegion.krem] = false;
        _regionCatalogError[DtekRegion.krem] =
            'Не вдалося завантажити список населених пунктів області.';
      });
    }
  }

  Future<void> _loadKemCatalog({
    bool forceRefresh = false,
    bool notifyStart = true,
  }) async {
    if (!forceRefresh &&
        (_catalogsByRegion[DtekRegion.kem]?.isNotEmpty ?? false)) {
      return;
    }
    final requestId = ++_kemCatalogRequestId;
    if (notifyStart) {
      setState(() {
        _loadingRegionCatalog[DtekRegion.kem] = true;
        _regionCatalogError[DtekRegion.kem] = null;
      });
    } else {
      _loadingRegionCatalog[DtekRegion.kem] = true;
      _regionCatalogError[DtekRegion.kem] = null;
    }
    try {
      final catalog = await _serviceFor(DtekRegion.kem)
          .fetchStreetsCatalog(forceRefresh: forceRefresh);
      if (!mounted || requestId != _kemCatalogRequestId) return;
      setState(() {
        _catalogsByRegion[DtekRegion.kem] = catalog;
        if (_selectedRegion == DtekRegion.kem) {
          _refreshCachedStreets();
        }
        _loadingRegionCatalog[DtekRegion.kem] = false;
      });
    } catch (e) {
      if (!mounted || requestId != _kemCatalogRequestId) return;
      setState(() {
        _loadingRegionCatalog[DtekRegion.kem] = false;
        _regionCatalogError[DtekRegion.kem] =
            'Не вдалося завантажити довідник вулиць м. Києва.';
      });
    }
  }

  Future<void> _pickCity(
    String city, {
    DtekRegion region = DtekRegion.krem,
  }) async {
    if (_step == _AddressStep.city) {
      _citySearchQuery = _searchController.text;
      _cityScrollController.saveCurrentOffset();
    }
    _streetSearchQuery = '';
    _streetScrollController.resetSavedOffset();
    _houseSearchQuery = '';
    _houseScrollController.resetSavedOffset();
    _userInteractedWithCityStep = true;
    _searchController.clear();
    setState(() {
      _selectedRegion = region;
      _selectedCity = region == DtekRegion.kem ? _kyivCityLabel : city;
      _selectedRaionOverride = null;
      _selectedStreet = null;
      _selectedHouse = null;
      _housesMap = const {};
      _sortedHouses = const [];
      _error = null;
      _refreshCachedStreets();
    });

    if (region == DtekRegion.kem) {
      setState(() => _step = _AddressStep.street);
      await _loadKemCatalog();
      return;
    }

    final streets = _kremCatalog[city] ?? const [];
    // Some TG buckets and small villages expose only a single placeholder street.
    if (_isSinglePlaceholderInCatalog(_kremCatalog, city)) {
      final placeholder = streets.firstWhere(
        (s) => s.trim().isNotEmpty,
        orElse: () => '',
      );
      await _pickStreet(placeholder);
    } else {
      setState(() => _step = _AddressStep.street);
    }
  }

  Future<void> _pickStreet(
    String street, {
    bool forceRefresh = false,
  }) async {
    final region = _selectedRegion;
    final city = _selectedCity;
    if (city == null) return;
    if (_step == _AddressStep.street) {
      _streetSearchQuery = _searchController.text;
      _streetScrollController.saveCurrentOffset();
    }
    if (!forceRefresh || _step != _AddressStep.house || _selectedStreet != street) {
      _houseSearchQuery = '';
      _houseScrollController.resetSavedOffset();
      _searchController.clear();
    }
    final requestId = ++_housesRequestId;
    setState(() {
      _selectedStreet = street;
      _selectedHouse = null;
      _housesMap = const {};
      _sortedHouses = const [];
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
        forceRefresh: forceRefresh,
      );
      if (!mounted ||
          requestId != _housesRequestId ||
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
      if (sorted.length == 1 && isPlaceholderHouseValue(sorted.first)) {
        _pickHouse(sorted.first);
      }
    } catch (e) {
      if (!mounted ||
          requestId != _housesRequestId ||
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
    if (_step == _AddressStep.house) {
      _houseSearchQuery = _searchController.text;
      _houseScrollController.saveCurrentOffset();
    }
    setState(() {
      _selectedHouse = house;
      _step = _AddressStep.confirm;
      _error = null;
    });
  }

  void _goBack() {
    switch (_step) {
      case _AddressStep.city:
        Navigator.of(context).pop();
        return;
      case _AddressStep.street:
        _setSearchText(_citySearchQuery);
        setState(() {
          _error = null;
          _userInteractedWithCityStep = true;
          _selectedCity = null;
          _selectedStreet = null;
          _selectedHouse = null;
          _cachedStreets = const [];
          _step = _AddressStep.city;
        });
        return;
      case _AddressStep.house:
        final backToCity =
            _isSinglePlaceholderInCatalog(_activeCatalog, _selectedCity);
        _setSearchText(backToCity ? _citySearchQuery : _streetSearchQuery);
        setState(() {
          _error = null;
          _housesRequestId++;
          _loadingHouses = false;
          if (backToCity) {
            _userInteractedWithCityStep = true;
            _selectedCity = null;
            _selectedStreet = null;
            _selectedHouse = null;
            _cachedStreets = const [];
            _step = _AddressStep.city;
          } else {
            _step = _AddressStep.street;
          }
        });
        return;
      case _AddressStep.confirm:
        final houseWasAutoSkipped = _sortedHouses.length == 1 &&
            isPlaceholderHouseValue(_sortedHouses.first);
        if (houseWasAutoSkipped) {
          final streetWasAutoSkipped =
              _isSinglePlaceholderInCatalog(_activeCatalog, _selectedCity);
          _setSearchText(
            streetWasAutoSkipped ? _citySearchQuery : _streetSearchQuery,
          );
          setState(() {
            _error = null;
            if (streetWasAutoSkipped) {
              _userInteractedWithCityStep = true;
              _selectedCity = null;
              _selectedStreet = null;
              _selectedHouse = null;
              _cachedStreets = const [];
              _step = _AddressStep.city;
            } else {
              _selectedHouse = null;
              _step = _AddressStep.street;
            }
          });
        } else {
          _setSearchText(_houseSearchQuery);
          setState(() {
            _error = null;
            _step = _AddressStep.house;
          });
        }
        return;
    }
  }

  void _switchFromKyivToOblast() {
    final query = _searchController.text;
    _userInteractedWithCityStep = true;
    _citySearchQuery = query;
    _cityScrollController.resetSavedOffset();
    setState(() {
      _selectedRegion = DtekRegion.krem;
      _selectedCity = null;
      _selectedStreet = null;
      _selectedHouse = null;
      _cachedStreets = const [];
      _housesMap = const {};
      _sortedHouses = const [];
      _error = null;
      _step = _AddressStep.city;
    });
    _setSearchText(query);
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
        : (DtekRegionConfig.forRegion(_selectedRegion).defaultGroup ?? '');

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
      raionOverride:
          _selectedRegion == DtekRegion.krem ? _selectedRaionOverride : null,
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
    final viewInsets = MediaQuery.viewInsetsOf(context);
    final viewPadding = MediaQuery.paddingOf(context);
    // Account for keyboard insets and dialog chrome to avoid RenderFlex overflow.
    final availableHeight = (media.height -
            viewInsets.bottom -
            viewPadding.vertical -
            180.0)
        .clamp(120.0, 560.0);
    final dialogHeight = (media.height * 0.72).clamp(120.0, availableHeight);

    return PopScope(
      canPop: _step == _AddressStep.city,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _goBack();
      },
      child: AlertDialog(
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
      ),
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
        !DtekHouseParser.isPlaceholderStreet(_selectedStreet!) &&
        (_step == _AddressStep.house || _step == _AddressStep.confirm)) {
      parts.add(_selectedStreet!);
    }
    if (_selectedHouse != null &&
        !isPlaceholderHouseValue(_selectedHouse!) &&
        _step == _AddressStep.confirm) {
      final trimmedHouse = _selectedHouse!.trim();
      parts.add(
        DtekHouseParser.isTechnicalHouseCode(trimmedHouse)
            ? trimmedHouse
            : 'буд. $trimmedHouse',
      );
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
        final streets = _cachedStreets;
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
          scrollController: _streetScrollController,
          listKey: const ValueKey('add_address_street_list'),
          onQueryChanged: (value) {
            _streetSearchQuery = value;
            _streetScrollController.resetSavedOffset();
          },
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
          return _buildError(
            _error!,
            () => _pickStreet(_selectedStreet ?? '', forceRefresh: true),
            secondaryLabel: _canSwitchCityFromBreadcrumb
                ? 'Змінити населений пункт'
                : 'Назад',
            onSecondary: _goBack,
          );
        }
        return _buildHouseList(context);

      case _AddressStep.confirm:
        return _buildConfirmStep(context);
    }
  }

  Widget _buildCitySectionHeader(ColorScheme colors, String title) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 4),
      child: Text(
        title,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: colors.onSurfaceVariant,
        ),
      ),
    );
  }

  Widget _buildCityStep(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final query = _searchController.text;
    final isSearching = query.trim().isNotEmpty;
    final showPinnedKyiv = _matchesPinnedKyivQuery(query);
    final oblastItems = DtekHouseParser.searchNormalized(
      _kremCities,
      query,
      limit: isSearching ? _searchLimit : _kremCities.length,
    );
    final recentCities = _resolvedRecentCities();
    final showRecentStrip = recentCities.isNotEmpty && !isSearching;
    final kremError = _regionCatalogError[DtekRegion.krem];

    final rows = <_CityListRow>[];
    if (showRecentStrip) {
      rows.add(const _CityListRow.recentStrip());
    }
    if (showPinnedKyiv) {
      rows.add(const _CityListRow.pinnedKyiv());
      if (_loadingKremCatalog || kremError != null || oblastItems.isNotEmpty) {
        rows.add(const _CityListRow.oblastDivider());
      }
    }

    if (_loadingKremCatalog) {
      rows.add(const _CityListRow.loading());
    } else if (kremError != null) {
      rows.add(_CityListRow.error(kremError));
    } else if (oblastItems.isEmpty && !showPinnedKyiv) {
      rows.add(const _CityListRow.empty());
    } else {
      final showTierHeaders = !isSearching;
      final presentBuckets = <int>{};
      if (showTierHeaders) {
        for (final city in oblastItems) {
          presentBuckets.add(_kremCityBuckets[city] ?? 1);
        }
      }
      final showAnyTierHeader = presentBuckets.length > 1;
      int? lastBucket;
      for (var i = 0; i < oblastItems.length; i++) {
        final item = oblastItems[i];
        final bucket = showAnyTierHeader ? (_kremCityBuckets[item] ?? 1) : 0;
        if (showAnyTierHeader && bucket != lastBucket) {
          final headerTitle = switch (bucket) {
            0 => 'Великі міста',
            1 => 'Інші населені пункти',
            _ => 'Громади та службові записи',
          };
          rows.add(_CityListRow.sectionHeader(headerTitle));
          lastBucket = bucket;
        }
        final nextItem = i + 1 < oblastItems.length ? oblastItems[i + 1] : null;
        final showDividerAfter = nextItem != null &&
            (!showAnyTierHeader ||
                (_kremCityBuckets[nextItem] ?? 1) == bucket);
        rows.add(_CityListRow.city(item, showDividerAfter: showDividerAfter));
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
                      _citySearchQuery = '';
                      _cityScrollController.resetSavedOffset();
                      setState(() {});
                    },
                  )
                : null,
            isDense: true,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
          ),
          onChanged: (value) {
            _userInteractedWithCityStep = true;
            _citySearchQuery = value;
            _cityScrollController.resetSavedOffset();
            setState(() {});
          },
        ),
        const SizedBox(height: 8),
        Expanded(
          child: ListView.builder(
            key: const ValueKey('add_address_city_list'),
            controller: _cityScrollController,
            itemCount: rows.length,
            itemBuilder: (context, index) {
              final row = rows[index];
              switch (row.kind) {
                case _CityListRowKind.recentStrip:
                  return _buildRecentCitiesStrip(context, recentCities);
                case _CityListRowKind.pinnedKyiv:
                  return ListTile(
                    key: const ValueKey('add_address_pinned_kyiv'),
                    dense: true,
                    leading: Icon(Icons.location_city_rounded,
                        size: 20, color: colors.primary),
                    title: const Text(
                      _kyivCityLabel,
                      style: TextStyle(
                          fontSize: 14.5, fontWeight: FontWeight.w700),
                    ),
                    subtitle: Text(
                      DtekRegionConfig.kem.operatorName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                          fontSize: 11.5, color: colors.onSurfaceVariant),
                    ),
                    trailing: const Icon(Icons.chevron_right_rounded, size: 18),
                    onTap: () =>
                        _pickCity(_kyivCityLabel, region: DtekRegion.kem),
                  );
                case _CityListRowKind.oblastDivider:
                  return Padding(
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
                            color:
                                colors.outlineVariant.withValues(alpha: 0.45),
                          ),
                        ),
                      ],
                    ),
                  );
                case _CityListRowKind.loading:
                  return Padding(
                    padding: const EdgeInsets.symmetric(
                        vertical: 20, horizontal: 16),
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
                  );
                case _CityListRowKind.error:
                  return Padding(
                    padding: const EdgeInsets.symmetric(
                        vertical: 16, horizontal: 12),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          row.text,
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
                  );
                case _CityListRowKind.empty:
                  return const Padding(
                    padding: EdgeInsets.symmetric(vertical: 32),
                    child: Center(
                      child: Text(
                        'Нічого не знайдено',
                        style: TextStyle(color: Colors.grey),
                      ),
                    ),
                  );
                case _CityListRowKind.sectionHeader:
                  return _buildCitySectionHeader(colors, row.text);
                case _CityListRowKind.city:
                  return Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      ListTile(
                        dense: true,
                        leading:
                            const Icon(Icons.location_city_rounded, size: 18),
                        title: Text(row.text,
                            style: const TextStyle(fontSize: 14)),
                        trailing:
                            const Icon(Icons.chevron_right_rounded, size: 18),
                        onTap: () => _pickCity(row.text, region: DtekRegion.krem),
                      ),
                      if (row.showDividerAfter) const Divider(height: 1),
                    ],
                  );
              }
            },
          ),
        ),
      ],
    );
  }

  Widget _buildLoading(String message) {
    return Center(
      child: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.all(16),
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
        ),
      ),
    );
  }

  Widget _buildError(
    String message,
    VoidCallback onRetry, {
    String? secondaryLabel,
    VoidCallback? onSecondary,
  }) {
    return Center(
      child: SingleChildScrollView(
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
              if (secondaryLabel != null && onSecondary != null) ...[
                const SizedBox(height: 8),
                TextButton(
                  onPressed: onSecondary,
                  child: Text(secondaryLabel),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSearchList({
    required String hint,
    required List<String> items,
    required IconData icon,
    required ValueChanged<String> onSelect,
    required ScrollController scrollController,
    required Key listKey,
    required ValueChanged<String> onQueryChanged,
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
                      onQueryChanged('');
                      setState(() {});
                    },
                  )
                : null,
            isDense: true,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
          ),
          onChanged: (value) {
            onQueryChanged(value);
            setState(() {});
          },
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
                  key: listKey,
                  controller: scrollController,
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
    final rawLabel = widget.recentCitiesLabel;
    final label = (rawLabel == 'Ваші міста' && recentCities.length == 1)
        ? 'Ваше місто'
        : (rawLabel ??
            (recentCities.length == 1 ? 'Нещодавно обране' : 'Ваші міста'));
    return Padding(
      padding: const EdgeInsets.only(top: 2, bottom: 6),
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
    if (_sortedHouses.isEmpty) {
      final colors = Theme.of(context).colorScheme;
      return Center(
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.location_off_outlined,
                  size: 40,
                  color: colors.onSurfaceVariant,
                ),
                const SizedBox(height: 12),
                const Text(
                  'Наразі ДТЕК не надає будинків для цього пункту',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 13.5),
                ),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  children: [
                    FilledButton.tonalIcon(
                      onPressed: () => _pickStreet(
                        _selectedStreet ?? '',
                        forceRefresh: true,
                      ),
                      icon: const Icon(Icons.refresh_rounded, size: 18),
                      label: const Text('Оновити'),
                    ),
                    TextButton(
                      onPressed: _goBack,
                      child: Text(
                        _canSwitchCityFromBreadcrumb
                            ? 'Змінити населений пункт'
                            : 'Назад',
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
    }

    final query = DtekHouseParser.normalizeHouseQuery(_searchController.text);
    final filtered = query.isEmpty
        ? _sortedHouses
        : _sortedHouses
            .where((h) => DtekHouseParser.normalizeHouseQuery(h).contains(query))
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
                      _houseSearchQuery = '';
                      _houseScrollController.resetSavedOffset();
                      setState(() {});
                    },
                  )
                : null,
            isDense: true,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
          ),
          onChanged: (value) {
            _houseSearchQuery = value;
            _houseScrollController.resetSavedOffset();
            setState(() {});
          },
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
                  key: const ValueKey('add_address_house_list'),
                  controller: _houseScrollController,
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
                        DtekHouseParser.formatHouseDisplayLabel(house),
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
                    if (_selectedCity != null &&
                        _selectedCity!.trim().isNotEmpty)
                      _selectedCity!.trim(),
                    if (_selectedStreet != null &&
                        !DtekHouseParser.isPlaceholderStreet(_selectedStreet!))
                      _selectedStreet!.trim(),
                    if (_selectedHouse != null &&
                        !isPlaceholderHouseValue(_selectedHouse!))
                      _selectedHouse!.trim(),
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
            textInputAction: TextInputAction.done,
            decoration: InputDecoration(
              hintText: 'Або введіть власну назву...',
              isDense: true,
              border:
                  OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
            ),
            onSubmitted: (_) => _submit(),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 12),
          if (_selectedRegion == DtekRegion.krem && _selectedCity != null) ...[
            Builder(
              builder: (context) {
                final candidates =
                    KyivOblastRaionDirectory.resolveRaionsForCity(
                  _selectedCity,
                );
                if (candidates.length == 1) {
                  return const SizedBox.shrink();
                }
                final options = candidates.isNotEmpty
                    ? KyivOblastRaion.values
                        .where(candidates.contains)
                        .toList(growable: false)
                    : KyivOblastRaion.values;
                final hint = candidates.length > 1
                    ? 'У Київській області є кілька населених пунктів із цією назвою. Уточніть район для точного показу екстрених відключень:'
                    : 'Населений пункт не знайдено в довіднику районів. Можна вказати район вручну (необовʼязково):';
                return Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Уточніть район (необовʼязково)',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        hint,
                        style: TextStyle(
                          fontSize: 11.5,
                          color: colors.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 6,
                        runSpacing: 6,
                        children: options.map((raion) {
                          final selected = _selectedRaionOverride == raion;
                          return ChoiceChip(
                            label: Text(
                              raion.shortName,
                              style: const TextStyle(fontSize: 12),
                            ),
                            selected: selected,
                            onSelected: (val) {
                              setState(() {
                                _selectedRaionOverride = val ? raion : null;
                              });
                            },
                          );
                        }).toList(),
                      ),
                    ],
                  ),
                );
              },
            ),
          ],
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

/// Lightweight [ScrollController] that restores its last saved scroll offset
/// on the very first layout pass without scroll listeners or PageStorage writes.
class _RestorableScrollController extends ScrollController {
  _RestorableScrollController() : super(keepScrollOffset: false);

  double _savedOffset = 0.0;

  @override
  double get initialScrollOffset => _savedOffset;

  void saveCurrentOffset() {
    if (hasClients) {
      _savedOffset = offset;
    }
  }

  void resetSavedOffset() {
    _savedOffset = 0.0;
    if (hasClients && offset != 0.0) {
      jumpTo(0.0);
    }
  }
}

enum _CityListRowKind {
  recentStrip,
  pinnedKyiv,
  oblastDivider,
  loading,
  error,
  empty,
  sectionHeader,
  city,
}

class _CityListRow {
  final _CityListRowKind kind;
  final String text;
  final bool showDividerAfter;

  const _CityListRow._(this.kind, this.text, {this.showDividerAfter = false});
  const _CityListRow.recentStrip() : this._(_CityListRowKind.recentStrip, '');
  const _CityListRow.pinnedKyiv() : this._(_CityListRowKind.pinnedKyiv, '');
  const _CityListRow.oblastDivider()
      : this._(_CityListRowKind.oblastDivider, '');
  const _CityListRow.loading() : this._(_CityListRowKind.loading, '');
  const _CityListRow.error(String message)
      : this._(_CityListRowKind.error, message);
  const _CityListRow.empty() : this._(_CityListRowKind.empty, '');
  const _CityListRow.sectionHeader(String title)
      : this._(_CityListRowKind.sectionHeader, title);
  const _CityListRow.city(String name, {bool showDividerAfter = false})
      : this._(_CityListRowKind.city, name, showDividerAfter: showDividerAfter);
}
