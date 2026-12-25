import 'dart:async';
import 'package:flutter/material.dart';
import 'app_logger.dart';
import 'power_monitor_service.dart';
import 'preferences_helper.dart';
import 'schedule_clock.dart';
import 'seasonal_theme_schedule.dart';

/// "4 стадії тьми" — автоматична зміна теми інтерфейсу
/// залежно від реального часу без світла за сьогодні,
/// а також святкова сезонна тема «Новий рік» (25 груд. – 2 січ.).
///
/// 🌿 Solarpunk   — < 4 год без світла
/// ⚙️ Dieselpunk  — 4–8 год без світла
/// 🌃 Cyberpunk   — 8–12 год без світла
/// ☢️ Stalker     — > 12 год без світла
/// 🎄 New Year    — Святкова сезонна подія (25 груд. – 2 січ.)
enum DarknessStage {
  solarpunk, // < 4h   – "Все добре. Життя прекрасне."
  dieselpunk, // 4-8h   – "Будь готовий, можливі перебої."
  cyberpunk, // 8-12h  – "Місто занурюється у темряву."
  stalker, // > 12h  – "Економ заряд. Виживай."
  newYear, // Seasonal Christmas & New Year event (Dec 25 – Jan 2)
}

/// Snowfall particle density for the Christmas / New Year theme.
enum SnowfallIntensity {
  off,
  gentle,
  snowfall,
}

/// Lighting animation preset for the festive home garland.
enum FestiveGarlandMode {
  wave,
  twinkle,
  frost,
  steady,
}

class DarknessThemeService {
  static final DarknessThemeService _instance =
      DarknessThemeService._internal();
  factory DarknessThemeService() => _instance;
  DarknessThemeService._internal();

  static const String _prefKeyLegacy = 'auto_darkness_theme_enabled';
  static const String _prefKeyMode = 'darkness_theme_mode';
  static const String _prefKeyAnimations = 'animations_enabled';
  static const String _prefKeyDismissedNewYearSeason =
      'seasonal_new_year_dismissed_season';
  static const String _prefKeySnowfallIntensity =
      'new_year_snowfall_intensity';
  static const String _prefKeyGarlandMode = 'new_year_garland_mode';
  static const String _prefKeyHideNewYearBanner = 'hide_new_year_banner';
  static const String _prefKeyNewYearFireworkSeason =
      'new_year_firework_shown_season';

  /// Режими роботи (збережене користувачем налаштування):
  /// "off" - вимкнено (стандартна тема)
  /// "auto" - автоматично від часу без світла
  /// "solarpunk", "dieselpunk", "cyberpunk", "stalker", "newYear" - ручний вибір
  String _mode = 'off';

  bool _initialized = false;
  bool _animationsEnabled = true;
  String? _dismissedNewYearSeason;
  String? _fireworkShownSeason;
  bool _lastSeasonalAutoActive = false;
  SnowfallIntensity _snowfallIntensity = SnowfallIntensity.gentle;
  FestiveGarlandMode _garlandMode = FestiveGarlandMode.wave;
  bool _hideNewYearBanner = false;
  DateTime Function() _nowProvider = ScheduleClock.now;

  DarknessStage _currentStage = DarknessStage.solarpunk;
  Timer? _refreshTimer;

  DateTime get now => _nowProvider();

  @visibleForTesting
  void setNowProviderForTesting(DateTime Function()? provider) {
    _nowProvider = provider ?? ScheduleClock.now;
  }

  @visibleForTesting
  void resetForTesting() {
    _stopPeriodicRefresh();
    _mode = 'off';
    _initialized = false;
    _animationsEnabled = true;
    _dismissedNewYearSeason = null;
    _fireworkShownSeason = null;
    _lastSeasonalAutoActive = false;
    _snowfallIntensity = SnowfallIntensity.gentle;
    _garlandMode = FestiveGarlandMode.wave;
    _hideNewYearBanner = false;
    _currentStage = DarknessStage.solarpunk;
    _nowProvider = ScheduleClock.now;
  }

  final List<void Function(DarknessStage stage)> _stageListeners = [];

  void addStageListener(void Function(DarknessStage stage) listener) {
    if (!_stageListeners.contains(listener)) {
      _stageListeners.add(listener);
    }
  }

  void removeStageListener(void Function(DarknessStage stage) listener) {
    _stageListeners.remove(listener);
  }

  void Function(DarknessStage stage)? _onStageChangedLegacy;
  void Function(DarknessStage stage)? get onStageChanged =>
      _onStageChangedLegacy;
  set onStageChanged(void Function(DarknessStage stage)? callback) {
    if (_onStageChangedLegacy != null) {
      _stageListeners.remove(_onStageChangedLegacy);
    }
    _onStageChangedLegacy = callback;
    if (callback != null) {
      _stageListeners.add(callback);
    }
  }

  void _notifyStageChanged(DarknessStage stage) {
    for (final listener in List.of(_stageListeners)) {
      try {
        listener(stage);
      } catch (e) {
        AppLogger.e('Error in stage listener', tag: 'DarknessTheme', error: e);
      }
    }
  }

  bool get isInNewYearSeason =>
      SeasonalThemeSchedule.isNewYearEventActive(_nowProvider());

  String? get activeNewYearSeasonId =>
      SeasonalThemeSchedule.activeNewYearSeasonId(_nowProvider());

  /// True when the seasonal Christmas/New Year event is automatically active
  /// (Dec 25 – Jan 2) and the user has not dismissed it for this season.
  bool get isNewYearAutoActive {
    if (!_initialized) return false;
    final seasonId = activeNewYearSeasonId;
    if (seasonId == null) return false;
    return _dismissedNewYearSeason != seasonId;
  }

  /// True when the New Year theme is currently displayed (auto-event or manual).
  bool get isNewYearThemeActive =>
      isEnabled && currentStage == DarknessStage.newYear;

  /// True on January 1 when the New Year theme & snow animations are active
  /// and the celebratory midnight firework cascade has not been shown yet for
  /// this holiday season.
  bool get shouldTriggerNewYearFirework {
    if (!_initialized) return false;
    if (!isNewYearThemeActive) return false;
    if (!_animationsEnabled || _snowfallIntensity == SnowfallIntensity.off) {
      return false;
    }
    if (!SeasonalThemeSchedule.isNewYearDay(_nowProvider())) return false;
    final seasonId = activeNewYearSeasonId;
    if (seasonId == null) return false;
    return _fireworkShownSeason != seasonId;
  }

  bool get isEnabled => mode != 'off';
  bool get isAuto => mode == 'auto';

  /// Effective active mode. During Dec 25 – Jan 2 (unless dismissed), returns
  /// `'newYear'` while preserving the user's underlying [_mode] for Jan 3.
  String get mode => isNewYearAutoActive ? 'newYear' : _mode;

  /// User's saved non-seasonal preference.
  String get savedBaseMode => _mode;

  bool get areAnimationsEnabled => _animationsEnabled;
  SnowfallIntensity get snowfallIntensity => _snowfallIntensity;
  FestiveGarlandMode get garlandMode => _garlandMode;
  bool get hideNewYearBanner => _hideNewYearBanner;

  DarknessStage get currentStage {
    final effectiveMode = mode;
    if (effectiveMode == 'auto') return _currentStage;

    // Якщо вибрано ручний або сезонний режим, повертаємо відповідну стадію
    switch (effectiveMode) {
      case 'solarpunk':
        return DarknessStage.solarpunk;
      case 'dieselpunk':
        return DarknessStage.dieselpunk;
      case 'cyberpunk':
        return DarknessStage.cyberpunk;
      case 'stalker':
        return DarknessStage.stalker;
      case 'newYear':
        return DarknessStage.newYear;
    }

    return _currentStage; // Fallback
  }

  /// Ініціалізація: завантажити налаштування та запустити оновлення.
  Future<void> init() async {
    try {
      final prefs = await PreferencesHelper.getSafeInstance();

      // Міграція зі старого ключа
      if (prefs.containsKey(_prefKeyLegacy) &&
          !prefs.containsKey(_prefKeyMode)) {
        final legacyEnabled = prefs.getBool(_prefKeyLegacy) ?? false;
        _mode = legacyEnabled ? 'auto' : 'off';
        await prefs.setString(_prefKeyMode, _mode);
        await prefs.remove(_prefKeyLegacy); // Clean up
      } else {
        _mode = prefs.getString(_prefKeyMode) ?? 'off';
      }

      _animationsEnabled = prefs.getBool(_prefKeyAnimations) ?? true;
      _dismissedNewYearSeason = prefs.getString(_prefKeyDismissedNewYearSeason);
      _snowfallIntensity = _parseSnowfallIntensity(
        prefs.getString(_prefKeySnowfallIntensity),
      );
      _garlandMode = _parseGarlandMode(
        prefs.getString(_prefKeyGarlandMode),
      );
      _hideNewYearBanner = prefs.getBool(_prefKeyHideNewYearBanner) ?? false;
      _fireworkShownSeason = prefs.getString(_prefKeyNewYearFireworkSeason);
    } catch (e) {
      AppLogger.e('Error loading prefs', tag: 'DarknessTheme', error: e);
    }

    _initialized = true;
    _lastSeasonalAutoActive = isNewYearAutoActive;

    // If a persisted 'newYear' mode somehow survived outside the holiday window
    // (e.g., selected right at the Jan 2 -> Jan 3 midnight boundary), reset it.
    if (!isInNewYearSeason && _mode == 'newYear') {
      _mode = 'off';
      try {
        final prefs = await PreferencesHelper.getSafeInstance();
        await prefs.setString(_prefKeyMode, _mode);
      } catch (e) {
        AppLogger.e('Error clearing stale seasonal mode',
            tag: 'DarknessTheme', error: e);
      }
    }

    if (isNewYearAutoActive) {
      _stopPeriodicRefresh();
      _currentStage = DarknessStage.newYear;
    } else if (_mode == 'auto') {
      await refresh();
      _startPeriodicRefresh();
    } else {
      _updateManualStage();
    }
  }

  SnowfallIntensity _parseSnowfallIntensity(String? raw) {
    for (final value in SnowfallIntensity.values) {
      if (value.name == raw) return value;
    }
    return SnowfallIntensity.gentle;
  }

  FestiveGarlandMode _parseGarlandMode(String? raw) {
    for (final value in FestiveGarlandMode.values) {
      if (value.name == raw) return value;
    }
    return FestiveGarlandMode.wave;
  }

  void _updateManualStage() {
    final effectiveMode = mode;
    if (effectiveMode == 'off' || effectiveMode == 'auto') return;

    switch (effectiveMode) {
      case 'solarpunk':
        _currentStage = DarknessStage.solarpunk;
        break;
      case 'dieselpunk':
        _currentStage = DarknessStage.dieselpunk;
        break;
      case 'cyberpunk':
        _currentStage = DarknessStage.cyberpunk;
        break;
      case 'stalker':
        _currentStage = DarknessStage.stalker;
        break;
      case 'newYear':
        _currentStage = DarknessStage.newYear;
        break;
    }
    // Сповістити про зміну, щоб UI оновився
    _notifyStageChanged(_currentStage);
  }

  /// Checks whether the calendar date crossed into or out of the Dec 25 – Jan 2
  /// seasonal event window (e.g. midnight rollover or app resume) and updates
  /// listeners with zero background overhead.
  bool checkSeasonalEvent() {
    if (!_initialized) return false;
    final nowActive = isNewYearAutoActive;
    if (nowActive == _lastSeasonalAutoActive) return false;

    _lastSeasonalAutoActive = nowActive;
    if (nowActive) {
      _stopPeriodicRefresh();
      _currentStage = DarknessStage.newYear;
    } else if (_mode == 'auto') {
      // Reset immediately out of newYear so listeners never stay stuck on the
      // seasonal theme while the async power-outage calculation runs.
      _currentStage = DarknessStage.solarpunk;
      unawaited(refresh());
      _startPeriodicRefresh();
    } else {
      _stopPeriodicRefresh();
      _syncStageFromSavedMode();
    }
    _notifyStageChanged(currentStage);
    return true;
  }

  void _syncStageFromSavedMode() {
    switch (_mode) {
      case 'solarpunk':
        _currentStage = DarknessStage.solarpunk;
        break;
      case 'dieselpunk':
        _currentStage = DarknessStage.dieselpunk;
        break;
      case 'cyberpunk':
        _currentStage = DarknessStage.cyberpunk;
        break;
      case 'stalker':
        _currentStage = DarknessStage.stalker;
        break;
      case 'newYear':
        _currentStage = DarknessStage.newYear;
        break;
      default:
        _currentStage = DarknessStage.solarpunk;
        break;
    }
  }

  /// Dismisses the seasonal New Year event for the current holiday season and
  /// restores the user's previous base theme.
  Future<void> dismissNewYearEvent() async {
    final seasonId = activeNewYearSeasonId;
    if (seasonId != null) {
      _dismissedNewYearSeason = seasonId;
    }
    if (_mode == 'newYear') {
      _mode = 'off';
    }
    _lastSeasonalAutoActive = isNewYearAutoActive;

    try {
      final prefs = await PreferencesHelper.getSafeInstance();
      if (seasonId != null) {
        await prefs.setString(_prefKeyDismissedNewYearSeason, seasonId);
      }
      await prefs.setString(_prefKeyMode, _mode);
    } catch (e) {
      AppLogger.e('Error dismissing seasonal theme',
          tag: 'DarknessTheme', error: e);
    }

    if (_mode == 'auto') {
      _currentStage = DarknessStage.solarpunk;
      await refresh();
      _startPeriodicRefresh();
    } else {
      _stopPeriodicRefresh();
      _syncStageFromSavedMode();
    }

    _notifyStageChanged(currentStage);
  }

  /// Sets snowfall intensity for the New Year theme and persists it.
  Future<void> setSnowfallIntensity(SnowfallIntensity intensity) async {
    if (_snowfallIntensity == intensity) return;
    _snowfallIntensity = intensity;
    try {
      final prefs = await PreferencesHelper.getSafeInstance();
      await prefs.setString(_prefKeySnowfallIntensity, intensity.name);
    } catch (e) {
      AppLogger.e('Error saving snowfall intensity',
          tag: 'DarknessTheme', error: e);
    }
    _notifyStageChanged(currentStage);
  }

  /// Sets garland lighting mode for the New Year theme and persists it.
  Future<void> setGarlandMode(FestiveGarlandMode mode) async {
    if (_garlandMode == mode) return;
    _garlandMode = mode;
    try {
      final prefs = await PreferencesHelper.getSafeInstance();
      await prefs.setString(_prefKeyGarlandMode, mode.name);
    } catch (e) {
      AppLogger.e('Error saving garland mode', tag: 'DarknessTheme', error: e);
    }
    _notifyStageChanged(currentStage);
  }

  /// Cycles through festive garland presets on tap.
  Future<FestiveGarlandMode> cycleGarlandMode() async {
    const values = FestiveGarlandMode.values;
    final next = values[(_garlandMode.index + 1) % values.length];
    await setGarlandMode(next);
    return next;
  }

  /// Hides or shows the festive greeting/settings banner card on the home screen
  /// without turning off the New Year theme itself.
  Future<void> setHideNewYearBanner(bool hide) async {
    if (_hideNewYearBanner == hide) return;
    _hideNewYearBanner = hide;
    try {
      final prefs = await PreferencesHelper.getSafeInstance();
      await prefs.setBool(_prefKeyHideNewYearBanner, hide);
    } catch (e) {
      AppLogger.e('Error saving hideNewYearBanner pref',
          tag: 'DarknessTheme', error: e);
    }
    _notifyStageChanged(currentStage);
  }

  /// Marks the January 1 midnight mini-firework as shown for the current
  /// season so it triggers at most once per year. Returns `true` if the
  /// firework should play right now.
  Future<bool> consumeNewYearFirework() async {
    if (!shouldTriggerNewYearFirework) return false;
    final seasonId = activeNewYearSeasonId;
    if (seasonId == null) return false;

    // Mark synchronously before awaiting storage to prevent concurrent double triggers.
    _fireworkShownSeason = seasonId;
    try {
      final prefs = await PreferencesHelper.getSafeInstance();
      await prefs.setString(_prefKeyNewYearFireworkSeason, seasonId);
    } catch (e) {
      AppLogger.e('Error saving newYearFireworkSeason pref',
          tag: 'DarknessTheme', error: e);
    }
    return true;
  }

  /// Встановити чи дозволені анімації
  Future<void> setAnimationsEnabled(bool enabled) async {
    if (_animationsEnabled == enabled) return;
    _animationsEnabled = enabled;

    try {
      final prefs = await PreferencesHelper.getSafeInstance();
      await prefs.setBool(_prefKeyAnimations, enabled);
    } catch (e) {
      AppLogger.e('Error saving animations pref',
          tag: 'DarknessTheme', error: e);
    }
    // Сповістити про зміну, щоб UI оновився
    _notifyStageChanged(currentStage);
  }

  /// Встановити режим роботи.
  Future<void> setMode(String newMode) async {
    final seasonId = activeNewYearSeasonId;

    if (seasonId != null) {
      if (newMode == 'newYear') {
        final alreadyActive = mode == 'newYear';
        _initialized = true;
        _dismissedNewYearSeason = null;
        _lastSeasonalAutoActive = isNewYearAutoActive;
        _stopPeriodicRefresh();
        _currentStage = DarknessStage.newYear;
        try {
          final prefs = await PreferencesHelper.getSafeInstance();
          await prefs.remove(_prefKeyDismissedNewYearSeason);
        } catch (e) {
          AppLogger.e('Error clearing seasonal dismissal',
              tag: 'DarknessTheme', error: e);
        }
        if (!alreadyActive) {
          _notifyStageChanged(_currentStage);
        }
        return;
      }

      // User explicitly chose another theme during the holiday window:
      // dismiss auto-activation for this season and save their selection.
      if (mode == newMode && _dismissedNewYearSeason == seasonId) return;
      _dismissedNewYearSeason = seasonId;
      _mode = newMode;
      _lastSeasonalAutoActive = isNewYearAutoActive;
      try {
        final prefs = await PreferencesHelper.getSafeInstance();
        await prefs.setString(_prefKeyDismissedNewYearSeason, seasonId);
        await prefs.setString(_prefKeyMode, newMode);
      } catch (e) {
        AppLogger.e('Error saving pref', tag: 'DarknessTheme', error: e);
      }
    } else {
      if (_mode == newMode) return;
      _mode = newMode;
      _lastSeasonalAutoActive = false;
      try {
        final prefs = await PreferencesHelper.getSafeInstance();
        await prefs.setString(_prefKeyMode, newMode);
      } catch (e) {
        AppLogger.e('Error saving pref', tag: 'DarknessTheme', error: e);
      }
    }

    if (mode == 'auto') {
      await refresh();
      _startPeriodicRefresh();
    } else if (mode == 'off') {
      _stopPeriodicRefresh();
    } else {
      _stopPeriodicRefresh();
      _updateManualStage();
    }

    // Завжди викликаємо callback, щоб main.dart оновив тему
    _notifyStageChanged(currentStage);
  }

  /// Примусове оновлення стадії (тільки для Auto).
  Future<void> refresh() async {
    if (mode != 'auto') return;

    final monitor = PowerMonitorService();
    if (!monitor.isEnabled) {
      _setStage(DarknessStage.solarpunk);
      return;
    }

    try {
      final totalMinutes =
          await monitor.getTotalOutageMinutesForDate(DateTime.now());
      final hours = totalMinutes / 60.0;
      _setStage(_classifyStage(hours));
    } catch (e) {
      AppLogger.e('Error computing stage', tag: 'DarknessTheme', error: e);
    }
  }

  DarknessStage _classifyStage(double hoursWithoutPower) {
    if (hoursWithoutPower >= 12) return DarknessStage.stalker;
    if (hoursWithoutPower >= 8) return DarknessStage.cyberpunk;
    if (hoursWithoutPower >= 4) return DarknessStage.dieselpunk;
    return DarknessStage.solarpunk;
  }

  void _setStage(DarknessStage stage) {
    if (stage != _currentStage) {
      _currentStage = stage;
      _notifyStageChanged(stage);
    }
  }

  void _startPeriodicRefresh() {
    _stopPeriodicRefresh();
    _refreshTimer =
        Timer.periodic(const Duration(minutes: 2), (_) => refresh());
  }

  void _stopPeriodicRefresh() {
    _refreshTimer?.cancel();
    _refreshTimer = null;
  }

  void dispose() {
    _stopPeriodicRefresh();
  }

  // ========================================================
  // МЕТАДАНІ СТАДІЙ
  // ========================================================

  ThemeData getThemeForCurrentStage() => getThemeForStage(currentStage);

  IconData getArrowIcon({bool forward = true}) {
    switch (currentStage) {
      case DarknessStage.solarpunk:
        return forward
            ? Icons.arrow_circle_right_outlined
            : Icons.arrow_circle_left_outlined;
      case DarknessStage.dieselpunk:
        return forward ? Icons.arrow_forward_ios : Icons.arrow_back_ios_new;
      case DarknessStage.cyberpunk:
        return forward
            ? Icons.keyboard_double_arrow_right
            : Icons.keyboard_double_arrow_left;
      case DarknessStage.stalker:
        return Icons.forward;
      case DarknessStage.newYear:
        return forward
            ? Icons.chevron_right_rounded
            : Icons.chevron_left_rounded;
    }
  }

  /// Повертає віджет стрілки для навігації з урахуванням поточної теми та напрямку.
  /// Для теми S.T.A.L.K.E.R. використовується дзеркальне відображення іконки Icons.forward,
  /// щоб забезпечити симетричний вигляд однакових стрілок ліворуч та праворуч.
  Widget buildArrowIcon({
    bool forward = true,
    Color? color,
    double? size,
  }) {
    final icon = Icon(
      getArrowIcon(forward: forward),
      color: color,
      size: size,
    );

    if (currentStage == DarknessStage.stalker && !forward) {
      return Transform.flip(
        flipX: true,
        child: icon,
      );
    }
    return icon;
  }

  ThemeData getThemeForStage(DarknessStage stage) {
    switch (stage) {
      case DarknessStage.solarpunk:
        return _solarpunkTheme;
      case DarknessStage.dieselpunk:
        return _dieselpunkTheme;
      case DarknessStage.cyberpunk:
        return _cyberpunkTheme;
      case DarknessStage.stalker:
        return _stalkerTheme;
      case DarknessStage.newYear:
        return _newYearTheme;
    }
  }

  static String stageName(DarknessStage stage) {
    switch (stage) {
      case DarknessStage.solarpunk:
        return 'Solarpunk';
      case DarknessStage.dieselpunk:
        return 'Dieselpunk';
      case DarknessStage.cyberpunk:
        return 'Cyberpunk';
      case DarknessStage.stalker:
        return 'S.T.A.L.K.E.R.';
      case DarknessStage.newYear:
        return 'Новий рік';
    }
  }

  static String stageSubtitle(DarknessStage stage) {
    switch (stage) {
      case DarknessStage.solarpunk:
        return 'Еко-режим';
      case DarknessStage.dieselpunk:
        return 'Індустріальний режим';
      case DarknessStage.cyberpunk:
        return 'Нічне місто';
      case DarknessStage.stalker:
        return 'РЕЖИМ БЛЕКАУТУ';
      case DarknessStage.newYear:
        return 'Різдвяне світло';
    }
  }

  static String stageIcon(DarknessStage stage) {
    switch (stage) {
      case DarknessStage.solarpunk:
        return '🌿';
      case DarknessStage.dieselpunk:
        return '⚙️';
      case DarknessStage.cyberpunk:
        return '🌃';
      case DarknessStage.stalker:
        return '☢️';
      case DarknessStage.newYear:
        return '🎄';
    }
  }

  static IconData stageFlutterIcon(DarknessStage stage) {
    switch (stage) {
      case DarknessStage.solarpunk:
        return Icons.eco;
      case DarknessStage.dieselpunk:
        return Icons.factory;
      case DarknessStage.cyberpunk:
        return Icons.nights_stay;
      case DarknessStage.stalker:
        return Icons.warning_amber;
      case DarknessStage.newYear:
        return Icons.ac_unit_rounded;
    }
  }

  static String stageDescription(DarknessStage stage) {
    switch (stage) {
      case DarknessStage.solarpunk:
        return 'Енергії достатньо. Сонячний день, панелі працюють. Розслабся.';
      case DarknessStage.dieselpunk:
        return 'Генератори гудуть за вікном. Запасись водою. Будь готовий.';
      case DarknessStage.cyberpunk:
        return 'Неон мерехтить у темряві. Місто занурюється в нічь. Тримайся.';
      case DarknessStage.stalker:
        return '[ УВАГА: ТОТАЛЬНИЙ БЛЕКАУТ ]\nЕкономте заряд. Мінімум яскравості. Виживайте.';
      case DarknessStage.newYear:
        return 'Зимова ніч, теплі вогники гірлянди й легкий сніг. Святкова подія з 25 грудня по 2 січня.';
    }
  }

  static String stageCondition(DarknessStage stage) {
    switch (stage) {
      case DarknessStage.solarpunk:
        return '< 4 год без світла';
      case DarknessStage.dieselpunk:
        return '4 – 8 год без світла';
      case DarknessStage.cyberpunk:
        return '8 – 12 год без світла';
      case DarknessStage.stalker:
        return '> 12 год без світла';
      case DarknessStage.newYear:
        return '25 груд. – 2 січ.';
    }
  }

  /// Головний акцентний колір стадії.
  static Color stageAccentColor(DarknessStage stage) {
    switch (stage) {
      case DarknessStage.solarpunk:
        return const Color(0xFF2E7D32);
      case DarknessStage.dieselpunk:
        return const Color(0xFFFF9800);
      case DarknessStage.cyberpunk:
        return const Color(0xFFFF0080);
      case DarknessStage.stalker:
        return const Color(0xFF39FF14);
      case DarknessStage.newYear:
        return const Color(0xFFF5C451);
    }
  }

  /// Другорядний колір стадії.
  static Color stageSecondaryColor(DarknessStage stage) {
    switch (stage) {
      case DarknessStage.solarpunk:
        return const Color(0xFF66BB6A);
      case DarknessStage.dieselpunk:
        return const Color(0xFFFFB74D);
      case DarknessStage.cyberpunk:
        return const Color(0xFF00FFFF);
      case DarknessStage.stalker:
        return const Color(0xFFFF1744);
      case DarknessStage.newYear:
        return const Color(0xFFFF5252);
    }
  }

  /// Колір фону стадії.
  static Color stageBackgroundColor(DarknessStage stage) {
    switch (stage) {
      case DarknessStage.solarpunk:
        return const Color(0xFFF5FFF5);
      case DarknessStage.dieselpunk:
        return const Color(0xFF2A2A2A);
      case DarknessStage.cyberpunk:
        return const Color(0xFF0A0E21);
      case DarknessStage.stalker:
        return Colors.black;
      case DarknessStage.newYear:
        return const Color(0xFF08111B);
    }
  }

  // ========================================================
  // 🌿 SOLARPUNK — Еко-режим
  // Відчуття: теплий ранок, сонце, все працює. Зелена утопія.
  // ========================================================
  static final ThemeData _solarpunkTheme = ThemeData(
    brightness: Brightness.light,
    scaffoldBackgroundColor: const Color(0xFFF1F8E9),
    colorScheme: const ColorScheme.light(
      primary: Color(0xFF2E7D32),
      secondary: Color(0xFF66BB6A),
      tertiary: Color(0xFFA5D6A7),
      surface: Color(0xFFFFFDE7),
      onPrimary: Colors.white,
      onSecondary: Colors.white,
      onSurface: Color(0xFF1B5E20),
      outline: Color(0xFFA5D6A7),
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: Color(0xFFE8F5E9),
      foregroundColor: Color(0xFF2E7D32),
      elevation: 0,
      centerTitle: true,
      titleTextStyle: TextStyle(
        color: Color(0xFF2E7D32),
        fontSize: 20,
        fontWeight: FontWeight.w600,
      ),
    ),
    cardTheme: CardThemeData(
      color: Colors.white,
      elevation: 2,
      shadowColor: const Color(0xFF2E7D32).withValues(alpha: 0.12),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: const Color(0xFFE8F5E9),
      selectedColor: const Color(0xFF66BB6A),
      labelStyle: const TextStyle(color: Color(0xFF2E7D32)),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((states) =>
          states.contains(WidgetState.selected)
              ? const Color(0xFF2E7D32)
              : Colors.grey.shade400),
      trackColor: WidgetStateProperty.resolveWith((states) =>
          states.contains(WidgetState.selected)
              ? const Color(0xFF81C784)
              : Colors.grey.shade300),
    ),
    floatingActionButtonTheme: const FloatingActionButtonThemeData(
      backgroundColor: Color(0xFF2E7D32),
      foregroundColor: Colors.white,
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(
      color: Color(0xFF2E7D32),
    ),
    dividerColor: const Color(0xFFC8E6C9),
    iconTheme: const IconThemeData(color: Color(0xFF388E3C)),
    listTileTheme: const ListTileThemeData(
      iconColor: Color(0xFF388E3C),
    ),
    textTheme: const TextTheme(
      bodyLarge: TextStyle(color: Color(0xFF1B5E20)),
      bodyMedium: TextStyle(color: Color(0xFF2E7D32)),
      titleLarge:
          TextStyle(color: Color(0xFF1B5E20), fontWeight: FontWeight.bold),
      titleMedium: TextStyle(color: Color(0xFF2E7D32)),
      labelLarge: TextStyle(color: Color(0xFF2E7D32)),
    ),
    snackBarTheme: const SnackBarThemeData(
      backgroundColor: Color(0xFF2E7D32),
      contentTextStyle: TextStyle(color: Colors.white),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: Color(0xFFF1F8E9),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
    ),
    useMaterial3: true,
  );

  // ========================================================
  // ⚙️ DIESELPUNK — Індустріальний
  // Відчуття: промзона, генератори, дим, метал. Важке повітря.
  // Нагадує цеховий пульт управління зі старими приладами.
  // ========================================================
  static final ThemeData _dieselpunkTheme = ThemeData(
    brightness: Brightness.dark,
    scaffoldBackgroundColor: const Color(0xFF1C1C1C),
    colorScheme: const ColorScheme.dark(
      primary: Color(0xFFFF9800),
      secondary: Color(0xFFFFB74D),
      tertiary: Color(0xFF795548),
      surface: Color(0xFF2C2C2C),
      onPrimary: Colors.black,
      onSecondary: Colors.black,
      onSurface: Color(0xFFBDBDBD),
      outline: Color(0xFF795548),
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: Color(0xFF212121),
      foregroundColor: Color(0xFFFF9800),
      elevation: 4,
      titleTextStyle: TextStyle(
        color: Color(0xFFFF9800),
        fontSize: 20,
        fontWeight: FontWeight.bold,
        letterSpacing: 0.5,
      ),
    ),
    cardTheme: CardThemeData(
      color: const Color(0xFF2C2C2C),
      elevation: 4,
      shadowColor: Colors.black87,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(6),
        side: BorderSide(
            color: const Color(0xFFFF9800).withValues(alpha: 0.25), width: 1),
      ),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: const Color(0xFF333333),
      selectedColor: const Color(0xFFFF9800),
      labelStyle: const TextStyle(color: Color(0xFFBDBDBD)),
      side: BorderSide(color: const Color(0xFF795548).withValues(alpha: 0.5)),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((states) =>
          states.contains(WidgetState.selected)
              ? const Color(0xFFFF9800)
              : const Color(0xFF757575)),
      trackColor: WidgetStateProperty.resolveWith((states) =>
          states.contains(WidgetState.selected)
              ? const Color(0xFFFF9800).withValues(alpha: 0.4)
              : const Color(0xFF424242)),
    ),
    floatingActionButtonTheme: const FloatingActionButtonThemeData(
      backgroundColor: Color(0xFFFF9800),
      foregroundColor: Colors.black,
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(
      color: Color(0xFFFF9800),
    ),
    dividerColor: const Color(0xFF424242),
    iconTheme: const IconThemeData(color: Color(0xFFFF9800)),
    listTileTheme: const ListTileThemeData(
      iconColor: Color(0xFFFFB74D),
      textColor: Color(0xFFBDBDBD),
    ),
    textTheme: const TextTheme(
      bodyLarge: TextStyle(color: Color(0xFFBDBDBD)),
      bodyMedium: TextStyle(color: Color(0xFF9E9E9E)),
      titleLarge:
          TextStyle(color: Color(0xFFFF9800), fontWeight: FontWeight.bold),
      titleMedium: TextStyle(color: Color(0xFFFFB74D)),
      labelLarge: TextStyle(color: Color(0xFFFF9800)),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: const Color(0xFF333333),
      contentTextStyle: const TextStyle(color: Color(0xFFFFB74D)),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(4),
        side: const BorderSide(color: Color(0xFFFF9800), width: 1),
      ),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: Color(0xFF1C1C1C),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: const Color(0xFF2C2C2C),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: const Color(0xFFFF9800).withValues(alpha: 0.3)),
      ),
    ),
    useMaterial3: true,
  );

  // ========================================================
  // 🌃 CYBERPUNK — Неон
  // Відчуття: нічне місто, неонові вивіски мерехтять, дощ,
  // голограми, техно-декаданс. High Tech — Low Life.
  // ========================================================
  static final ThemeData _cyberpunkTheme = ThemeData(
    brightness: Brightness.dark,
    scaffoldBackgroundColor: const Color(0xFF05060F),
    colorScheme: const ColorScheme.dark(
      primary: Color(0xFFFF0080),
      secondary: Color(0xFF00FFFF),
      tertiary: Color(0xFFBB86FC),
      surface: Color(0xFF0E0E1A),
      onPrimary: Colors.white,
      onSecondary: Colors.black,
      onSurface: Color(0xFFCCCCEE),
      outline: Color(0xFF2A2A4A),
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: Color(0xFF08081A),
      foregroundColor: Color(0xFF00FFFF),
      elevation: 0,
      titleTextStyle: TextStyle(
        color: Color(0xFF00FFFF),
        fontSize: 20,
        fontWeight: FontWeight.bold,
        letterSpacing: 2,
      ),
    ),
    cardTheme: CardThemeData(
      color: const Color(0xFF0E1025),
      elevation: 8,
      shadowColor: const Color(0xFFFF0080).withValues(alpha: 0.25),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: Color(0xFF2A1040), width: 1),
      ),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: const Color(0xFF12122A),
      selectedColor: const Color(0xFFFF0080),
      labelStyle: const TextStyle(color: Color(0xFF00FFFF), letterSpacing: 1),
      side: const BorderSide(color: Color(0xFF2A2A4A)),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((states) =>
          states.contains(WidgetState.selected)
              ? const Color(0xFFFF0080)
              : const Color(0xFF00FFFF)),
      trackColor: WidgetStateProperty.resolveWith((states) =>
          states.contains(WidgetState.selected)
              ? const Color(0xFFFF0080).withValues(alpha: 0.35)
              : const Color(0xFF0E0E1A)),
    ),
    floatingActionButtonTheme: const FloatingActionButtonThemeData(
      backgroundColor: Color(0xFFFF0080),
      foregroundColor: Colors.white,
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(
      color: Color(0xFF00FFFF),
    ),
    dividerColor: const Color(0xFF1A1A35),
    iconTheme: const IconThemeData(color: Color(0xFF00FFFF)),
    listTileTheme: const ListTileThemeData(
      iconColor: Color(0xFFFF0080),
      textColor: Color(0xFFCCCCEE),
    ),
    textTheme: const TextTheme(
      bodyLarge: TextStyle(color: Color(0xFFCCCCEE)),
      bodyMedium: TextStyle(color: Color(0xFF9999BB)),
      titleLarge: TextStyle(
        color: Color(0xFF00FFFF),
        fontWeight: FontWeight.bold,
        letterSpacing: 1.5,
      ),
      titleMedium: TextStyle(color: Color(0xFFFF0080)),
      labelLarge: TextStyle(color: Color(0xFF00FFFF), letterSpacing: 1),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: const Color(0xFF0E0E1A),
      contentTextStyle: const TextStyle(color: Color(0xFF00FFFF)),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: const BorderSide(color: Color(0xFFFF0080), width: 1),
      ),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: Color(0xFF08081A),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: const Color(0xFF0E0E1A),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: Color(0xFFFF0080), width: 1),
      ),
    ),
    useMaterial3: true,
  );

  // ========================================================
  // ☢️ STALKER — Blackout / Зона відчуження
  // Відчуття: бункер, аварійне освітлення, старий ЕЛТ-монітор,
  // радіація, лічильник Гейгера, вижити будь-якою ціною.
  // Абсолютно чорний OLED-фон. Токсично-зелений як єдине
  // джерело світла — аварійний термінал. Кроваво-червоний —
  // попередження. Monospace — як в терміналі бункера.
  // ========================================================
  static final ThemeData _stalkerTheme = ThemeData(
    brightness: Brightness.dark,
    scaffoldBackgroundColor: Colors.black,
    colorScheme: const ColorScheme.dark(
      primary: Color(0xFF39FF14),
      secondary: Color(0xFFFF1744),
      tertiary: Color(0xFF76FF03),
      surface: Color(0xFF050505),
      onPrimary: Colors.black,
      onSecondary: Colors.white,
      onSurface: Color(0xFF39FF14),
      outline: Color(0xFF1A1A0A),
      error: Color(0xFFFF1744),
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: Colors.black,
      foregroundColor: Color(0xFF39FF14),
      elevation: 0,
      titleTextStyle: TextStyle(
        color: Color(0xFF39FF14),
        fontSize: 18,
        fontWeight: FontWeight.bold,
        fontFamily: 'monospace',
        letterSpacing: 3,
      ),
    ),
    cardTheme: CardThemeData(
      color: const Color(0xFF030303),
      elevation: 0,
      margin: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(2),
        side: BorderSide(
          color: const Color(0xFF39FF14).withValues(alpha: 0.4),
          width: 1,
        ),
      ),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: Colors.black,
      selectedColor: const Color(0xFF39FF14).withValues(alpha: 0.2),
      labelStyle: const TextStyle(
        color: Color(0xFF39FF14),
        fontFamily: 'monospace',
        fontSize: 12,
        letterSpacing: 1,
      ),
      side: const BorderSide(color: Color(0xFF39FF14), width: 1),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(2)),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((states) =>
          states.contains(WidgetState.selected)
              ? const Color(0xFF39FF14)
              : const Color(0xFFFF1744)),
      trackColor: WidgetStateProperty.resolveWith((states) =>
          states.contains(WidgetState.selected)
              ? const Color(0xFF39FF14).withValues(alpha: 0.2)
              : const Color(0xFF1A0000)),
      trackOutlineColor: WidgetStateProperty.resolveWith((states) =>
          states.contains(WidgetState.selected)
              ? const Color(0xFF39FF14).withValues(alpha: 0.5)
              : const Color(0xFFFF1744).withValues(alpha: 0.3)),
    ),
    floatingActionButtonTheme: const FloatingActionButtonThemeData(
      backgroundColor: Color(0xFF39FF14),
      foregroundColor: Colors.black,
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(
      color: Color(0xFF39FF14),
    ),
    dividerColor: const Color(0xFF0D0D00),
    iconTheme: const IconThemeData(color: Color(0xFF39FF14), size: 20),
    listTileTheme: const ListTileThemeData(
      iconColor: Color(0xFF39FF14),
      textColor: Color(0xFF39FF14),
    ),
    textTheme: const TextTheme(
      bodyLarge: TextStyle(
        color: Color(0xFF39FF14),
        fontFamily: 'monospace',
        fontSize: 14,
        height: 1.4,
      ),
      bodyMedium: TextStyle(
        color: Color(0xFF2BD90E),
        fontFamily: 'monospace',
        fontSize: 13,
      ),
      bodySmall: TextStyle(
        color: Color(0xFF1FA00A),
        fontFamily: 'monospace',
        fontSize: 11,
      ),
      titleLarge: TextStyle(
        color: Color(0xFF39FF14),
        fontWeight: FontWeight.bold,
        fontFamily: 'monospace',
        letterSpacing: 3,
        fontSize: 20,
      ),
      titleMedium: TextStyle(
        color: Color(0xFF39FF14),
        fontFamily: 'monospace',
        letterSpacing: 2,
        fontWeight: FontWeight.w600,
      ),
      titleSmall: TextStyle(
        color: Color(0xFF39FF14),
        fontFamily: 'monospace',
        letterSpacing: 1,
      ),
      labelLarge: TextStyle(
        color: Color(0xFF39FF14),
        fontFamily: 'monospace',
        letterSpacing: 1.5,
      ),
      labelMedium: TextStyle(
        color: Color(0xFF39FF14),
        fontFamily: 'monospace',
      ),
      labelSmall: TextStyle(
        color: Color(0xFF2BD90E),
        fontFamily: 'monospace',
        fontSize: 10,
      ),
      headlineSmall: TextStyle(
        color: Color(0xFF39FF14),
        fontFamily: 'monospace',
        fontWeight: FontWeight.bold,
        letterSpacing: 2,
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: Colors.black,
      contentTextStyle: const TextStyle(
        color: Color(0xFFFF1744),
        fontFamily: 'monospace',
        letterSpacing: 1,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(0),
        side: const BorderSide(color: Color(0xFFFF1744), width: 1),
      ),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: Colors.black,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(2)),
        side: BorderSide(color: Color(0xFF39FF14), width: 1),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: Colors.black,
      titleTextStyle: const TextStyle(
        color: Color(0xFFFF1744),
        fontFamily: 'monospace',
        fontWeight: FontWeight.bold,
        fontSize: 18,
        letterSpacing: 2,
      ),
      contentTextStyle: const TextStyle(
        color: Color(0xFF39FF14),
        fontFamily: 'monospace',
        fontSize: 14,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(2),
        side: const BorderSide(color: Color(0xFF39FF14), width: 1),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      fillColor: const Color(0xFF050500),
      filled: true,
      labelStyle:
          const TextStyle(color: Color(0xFF39FF14), fontFamily: 'monospace'),
      hintStyle: TextStyle(
          color: const Color(0xFF39FF14).withValues(alpha: 0.3),
          fontFamily: 'monospace'),
      enabledBorder: const OutlineInputBorder(
        borderSide: BorderSide(color: Color(0xFF39FF14), width: 1),
      ),
      focusedBorder: const OutlineInputBorder(
        borderSide: BorderSide(color: Color(0xFF39FF14), width: 2),
      ),
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: Colors.black,
        border: Border.all(color: const Color(0xFF39FF14)),
      ),
      textStyle: const TextStyle(
          color: Color(0xFF39FF14), fontFamily: 'monospace', fontSize: 12),
    ),
    useMaterial3: true,
  );

  // ========================================================
  // 🎄 NEW YEAR — Різдвяне світло (25 груд. – 2 січ.)
  // Cozy midnight winter pine sky, warm golden fairy lights,
  // frosted evergreen surfaces, and mulled cranberry accents.
  // ========================================================
  static final ThemeData _newYearTheme = ThemeData(
    brightness: Brightness.dark,
    scaffoldBackgroundColor: const Color(0xFF08111B),
    colorScheme: const ColorScheme.dark(
      primary: Color(0xFFF5C451), // Warm Festive Gold
      secondary: Color(0xFFE53935), // Cranberry Ornament Red
      tertiary: Color(0xFF80D8FF), // Frosted Winter Ice
      surface: Color(0xFF101E2B), // Frosted Pine Slate
      onPrimary: Color(0xFF1A1204),
      onSecondary: Colors.white,
      onSurface: Color(0xFFF5F2EB), // Warm Snow Ivory
      onSurfaceVariant: Color(0xFFA9C0D1),
      outline: Color(0xFF294459),
      outlineVariant: Color(0xFF1D3344),
      error: Color(0xFFFF6B6B),
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: Color(0xFF0B1724),
      foregroundColor: Color(0xFFF5C451),
      elevation: 0,
      centerTitle: true,
      titleTextStyle: TextStyle(
        color: Color(0xFFF5F2EB),
        fontSize: 19,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.3,
      ),
    ),
    cardTheme: CardThemeData(
      color: const Color(0xFF101E2B),
      elevation: 3,
      shadowColor: const Color(0xFFF5C451).withValues(alpha: 0.14),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: const Color(0xFFF5C451).withValues(alpha: 0.24),
          width: 1,
        ),
      ),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: const Color(0xFF132535),
      selectedColor: const Color(0xFF1E6E46),
      labelStyle: const TextStyle(
        color: Color(0xFFF5F2EB),
        fontWeight: FontWeight.w600,
      ),
      secondaryLabelStyle: const TextStyle(
        color: Color(0xFFFFF8E1),
        fontWeight: FontWeight.w700,
      ),
      side: BorderSide(
        color: const Color(0xFFF5C451).withValues(alpha: 0.32),
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((states) =>
          states.contains(WidgetState.selected)
              ? const Color(0xFFF5C451)
              : const Color(0xFF7B95A8)),
      trackColor: WidgetStateProperty.resolveWith((states) =>
          states.contains(WidgetState.selected)
              ? const Color(0xFF1E6E46)
              : const Color(0xFF182C3D)),
      trackOutlineColor: WidgetStateProperty.resolveWith((states) =>
          states.contains(WidgetState.selected)
              ? const Color(0xFFF5C451).withValues(alpha: 0.45)
              : const Color(0xFF294459)),
    ),
    floatingActionButtonTheme: const FloatingActionButtonThemeData(
      backgroundColor: Color(0xFFE53935),
      foregroundColor: Colors.white,
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(
      color: Color(0xFFF5C451),
    ),
    dividerColor: const Color(0xFF1D3344),
    iconTheme: const IconThemeData(color: Color(0xFFF5C451)),
    listTileTheme: const ListTileThemeData(
      iconColor: Color(0xFFF5C451),
      textColor: Color(0xFFF5F2EB),
    ),
    textTheme: const TextTheme(
      bodyLarge: TextStyle(color: Color(0xFFF5F2EB)),
      bodyMedium: TextStyle(color: Color(0xFFD6E2EC)),
      bodySmall: TextStyle(color: Color(0xFFA9C0D1)),
      titleLarge: TextStyle(
        color: Color(0xFFFFE082),
        fontWeight: FontWeight.bold,
      ),
      titleMedium: TextStyle(
        color: Color(0xFFF5F2EB),
        fontWeight: FontWeight.w600,
      ),
      labelLarge: TextStyle(color: Color(0xFFF5C451)),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: const Color(0xFF132535),
      contentTextStyle: const TextStyle(color: Color(0xFFF5F2EB)),
      actionTextColor: const Color(0xFFF5C451),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: const Color(0xFFF5C451).withValues(alpha: 0.4),
          width: 1,
        ),
      ),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: const Color(0xFF0D1A26),
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        side: BorderSide(
          color: const Color(0xFFF5C451).withValues(alpha: 0.25),
        ),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: const Color(0xFF101E2B),
      titleTextStyle: const TextStyle(
        color: Color(0xFFFFE082),
        fontWeight: FontWeight.bold,
        fontSize: 18,
      ),
      contentTextStyle: const TextStyle(
        color: Color(0xFFE3ECF2),
        fontSize: 14,
      ),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: BorderSide(
          color: const Color(0xFFF5C451).withValues(alpha: 0.35),
          width: 1,
        ),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: const Color(0xFFF5C451),
        foregroundColor: const Color(0xFF1A1204),
      ),
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: const Color(0xFF132535),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: const Color(0xFFF5C451).withValues(alpha: 0.45),
        ),
      ),
      textStyle: const TextStyle(
        color: Color(0xFFF5F2EB),
        fontSize: 12,
      ),
    ),
    useMaterial3: true,
  );
}
