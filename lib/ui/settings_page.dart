import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import '../models/dtek_region.dart';
import '../models/power_monitor_status.dart';
import '../services/address_storage_service.dart';
import '../services/android_diagnostic_settings.dart';
import '../services/android_outage_notifications.dart';
import '../services/api/local_api_service.dart';
import '../services/app_info_service.dart';
import '../services/app_logger.dart';
import '../services/parser_service.dart';
import '../utils/app_formatters.dart';

import '../services/backup_service.dart';
import '../services/fcm_service.dart';
import '../services/power_monitor_service.dart';
import '../services/preferences_helper.dart';
import '../services/schedule_change_notification_service.dart';
import '../services/achievement_service.dart';
import '../services/darkness_theme_service.dart';
import 'dialogs/address_manager_sheet.dart';
import 'dialogs/queue_picker_sheet.dart';
import 'dialogs/shortcut_help_dialog.dart';
import 'logs_page.dart';
import 'manual_schedule_editor.dart';
import 'power_monitor_guide_screen.dart';
import 'shortcuts/app_intents.dart';
import 'shortcuts/keyboard_shortcut_wrapper.dart';
import 'shortcuts/shortcut_registry.dart';
import '../services/history_service.dart';
import 'widgets/festive/new_year_event_sheet.dart';
import 'widgets/schedule_version_filter_tile.dart';
import 'widgets/settings_card.dart';
import 'widgets/windows_startup_settings.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'dialogs/app_update_dialog.dart';
import 'state/app_update_notifier.dart';

class SettingsPage extends StatefulWidget {
  final VoidCallback? onThemeChanged;
  final VoidCallback? onScaleChanged;

  final Future<void> Function()? onNotificationsChanged;

  /// Allows widget tests on desktop hosts to render Android-only settings.
  @visibleForTesting
  final bool? showAndroidNotificationControls;

  const SettingsPage(
      {super.key,
      this.onThemeChanged,
      this.onScaleChanged,
      this.onNotificationsChanged,
      this.showAndroidNotificationControls});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  bool _mergeReminders = true;
  int _graceMinutes = 60;
  int _retentionHours = 24;

  bool get _showAndroidNotificationControls =>
      widget.showAndroidNotificationControls ?? Platform.isAndroid;
  bool _notify1hBeforeOff = true;
  bool _notify30mBeforeOff = true;
  bool _notify5mBeforeOff = true;
  bool _notify1hBeforeOn = true;
  bool _notify30mBeforeOn = true;
  bool _notifyScheduleChange = true;
  bool _notifyPastScheduleChanges = false;
  bool _notifyTomorrowSchedule = true;
  bool _notifyEmergencyOutages = true;
  bool _notifyHouseOutages = true;
  bool _isDarkMode = true;
  bool _animationsEnabled = true;
  bool _hideHouseStatusCard = false;
  bool _alwaysShowHouseStatusCard = false;
  bool _hideEmergencyAlertBanner = false;
  bool _isLoading = true;
  bool _enableLogging = true;
  bool _verboseAndroidDiagnostics = false;
  bool _powerMonitorEnabled = false;
  PowerMonitorSource _powerMonitorSource = PowerMonitorSource.firebase;
  int _powerMonitorTtlMinutes = 25;
  bool _isTestingTelegramChannel = false;
  String? _savedTelegramChannel;
  String? _savedTelegramTitle;
  bool _savedTelegramPaused = false;
  double _uiScale = 1.0;
  List<String> _notificationGroups = [];
  List<String> _knownKemGroups = [];
  bool _hasKemAddress = false;
  String _appVersion = '';

  bool _cardAppearanceExpanded = true;
  bool _cardNotificationsExpanded = true;
  bool _cardPowerMonitorExpanded = false;
  bool _cardBackupExpanded = false;
  bool _cardLocalApiExpanded = false;
  bool _cardLogsExpanded = false;
  bool _cardUpdateExpanded = true;

  final TextEditingController _customUrlController = TextEditingController();
  final TextEditingController _telegramChannelController =
      TextEditingController();
  final TextEditingController _portController = TextEditingController();
  bool _localApiEnabled = true;
  int _localApiPort = 18080;

  @override
  void initState() {
    super.initState();
    _loadSettings();
  }

  Future<void> _loadSettings() async {
    try {
      SharedPreferences? prefs;
      try {
        prefs = await PreferencesHelper.getSafeInstance();
      } catch (e) {
        AppLogger.w("Error getting SharedPreferences in _loadSettings: $e",
            tag: 'SettingsPage');
      }

      String appVersion = '';
      try {
        appVersion = await AppInfoService.getAppVersion();
      } catch (e) {
        AppLogger.w("Error loading app version in SettingsPage: $e",
            tag: 'SettingsPage');
      }

      if (!mounted) return;

      setState(() {
        _appVersion = appVersion;
        if (prefs != null) {
          _mergeReminders =
              prefs.getBool(AndroidOutageNotifications.mergeKey) ?? true;
          _graceMinutes = AndroidOutageNotifications.grace(prefs);
          _retentionHours = AndroidOutageNotifications.hours(prefs);
          _notify1hBeforeOff = prefs.getBool('notify_1h_before_off') ?? true;
          _notify30mBeforeOff = prefs.getBool('notify_30m_before_off') ?? true;
          _notify5mBeforeOff = prefs.getBool('notify_5m_before_off') ?? true;
          _notify1hBeforeOn = prefs.getBool('notify_1h_before_on') ?? true;
          _notify30mBeforeOn = prefs.getBool('notify_30m_before_on') ?? true;
          _notifyScheduleChange =
              prefs.getBool('notify_schedule_change') ?? true;
          _notifyPastScheduleChanges = prefs.getBool(
                  ScheduleChangeNotificationService.notifyPastChangesPrefKey) ??
              false;
          _notifyTomorrowSchedule =
              prefs.getBool('notify_tomorrow_schedule') ?? true;
          _notifyEmergencyOutages =
              prefs.getBool('notify_emergency_outages') ?? true;
          _notifyHouseOutages = prefs.getBool(
                  AddressStorageService.notifyHouseOutagesPrefKey) ??
              true;
          _isDarkMode = prefs.getBool('is_dark_mode') ?? true;
          _animationsEnabled = DarknessThemeService().areAnimationsEnabled;
          _hideHouseStatusCard =
              prefs.getBool(PreferencesHelper.hideHouseStatusCardKey) ?? false;
          _alwaysShowHouseStatusCard = prefs.getBool(
                  PreferencesHelper.alwaysShowHouseStatusCardKey) ??
              false;
          _hideEmergencyAlertBanner =
              prefs.getBool(PreferencesHelper.hideEmergencyAlertBannerKey) ??
                  false;
          _enableLogging = prefs.getBool('enable_logging') ?? true;
          _verboseAndroidDiagnostics = AndroidDiagnosticSettings.resolve(
                  loggingEnabled: _enableLogging,
                  verboseUntilMs:
                      prefs.getInt(AndroidDiagnosticSettings.verboseUntilKey) ??
                          0,
                  nowMs: DateTime.now().millisecondsSinceEpoch) ==
              AndroidDiagnosticMode.verbose;
          _powerMonitorEnabled =
              prefs.getBool('power_monitor_enabled') ?? false;
          _uiScale = prefs.getDouble('ui_scale') ?? 1.0;
          _notificationGroups =
              prefs.getStringList('notification_groups') ?? [];

          if (_notificationGroups.isEmpty) {
            String? currentGroup = prefs.getString('selected_group');
            if (currentGroup != null) {
              _notificationGroups = [currentGroup];
            }
          }

          final customUrl = prefs.getString('custom_power_monitor_url') ?? '';
          _customUrlController.text = customUrl;
          _powerMonitorSource = PowerMonitorSource.fromString(
              prefs.getString(PowerMonitorService.sourcePrefKey));
          final tgChannel =
              prefs.getString(PowerMonitorService.telegramChannelPrefKey) ?? '';
          _telegramChannelController.text =
              tgChannel.isNotEmpty ? '@$tgChannel' : '';
          _savedTelegramChannel = tgChannel.isNotEmpty ? tgChannel : null;
          _savedTelegramTitle =
              prefs.getString(PowerMonitorService.telegramTitlePrefKey);
          _savedTelegramPaused =
              prefs.getBool(PowerMonitorService.telegramPausedPrefKey) ?? false;
          final rawTtl = prefs.getInt('power_monitor_ttl_minutes') ?? 25;
          _powerMonitorTtlMinutes =
              PowerMonitorService.allowedTtlMinutes.contains(rawTtl)
                  ? rawTtl
                  : 25;

          _localApiEnabled = prefs.getBool('local_api_enabled') ?? true;
          _localApiPort = prefs.getInt('local_api_port') ?? 18080;
          _portController.text = _localApiPort.toString();

          _cardAppearanceExpanded =
              prefs.getBool('settings_card_appearance_expanded') ?? true;
          _cardNotificationsExpanded =
              prefs.getBool('settings_card_notifications_expanded') ?? true;
          _cardPowerMonitorExpanded =
              prefs.getBool('settings_card_power_monitor_expanded') ??
                  _powerMonitorEnabled;
          _cardBackupExpanded =
              prefs.getBool('settings_card_backup_expanded') ?? false;
          _cardLocalApiExpanded =
              prefs.getBool('settings_card_local_api_expanded') ?? false;
          _cardLogsExpanded =
              prefs.getBool('settings_card_logs_expanded') ?? false;
          _cardUpdateExpanded =
              prefs.getBool('settings_card_update_expanded') ?? true;
        }

        _isLoading = false;
      });
    } catch (e) {
      AppLogger.e("Error loading settings", tag: 'SettingsPage', error: e);
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  @override
  void dispose() {
    _customUrlController.dispose();
    _telegramChannelController.dispose();
    _portController.dispose();
    super.dispose();
  }

  Future<void> _saveSetting(String key, bool value) async {
    try {
      final prefs = await PreferencesHelper.getSafeInstance();
      if (Platform.isAndroid &&
          (key == 'notify_schedule_change' ||
              key == 'notify_tomorrow_schedule')) {
        await ScheduleChangeNotificationService().updatePreferences(
            notifyToday: key == 'notify_schedule_change' ? value : null,
            notifyTomorrow: key == 'notify_tomorrow_schedule' ? value : null);
      } else {
        if (!await prefs.setBool(key, value)) {
          throw StateError('Cannot save $key');
        }
      }
      if (_showAndroidNotificationControls &&
          (key.startsWith('notify_') ||
              key == AndroidOutageNotifications.mergeKey)) {
        await _applyCardSettings(prefs);
        if (Platform.isAndroid &&
            (key == 'notify_schedule_change' ||
                key == 'notify_tomorrow_schedule')) {
          await FcmService().syncTopicSubscriptions();
        }
      }
    } catch (e) {
      AppLogger.e("Error saving setting $key", tag: 'SettingsPage', error: e);
    }
  }

  Future<void> _applyCardSettings(SharedPreferences prefs) async {
    await AndroidOutageNotifications.syncPolicy(prefs);
    await widget.onNotificationsChanged?.call();
  }

  Future<void> _saveDuration(String key, int value) async {
    try {
      final prefs = await PreferencesHelper.getSafeInstance();
      if (!await prefs.setInt(key, value)) throw StateError('Cannot save $key');
      await _applyCardSettings(prefs);
    } catch (error) {
      AppLogger.e('Cannot apply notification duration',
          tag: 'SettingsPage', error: error);
    }
  }

  Future<void> _saveGroups() async {
    final groups = List<String>.of(_notificationGroups);
    try {
      final prefs = await PreferencesHelper.getSafeInstance();
      if (Platform.isAndroid) {
        await ScheduleChangeNotificationService()
            .updatePreferences(groups: groups);
        await _applyCardSettings(prefs);
      } else {
        await prefs.setStringList('notification_groups', groups);
      }
      await FcmService().syncTopicSubscriptions();
    } catch (e) {
      AppLogger.e("Error saving groups", tag: 'SettingsPage', error: e);
    }
  }

  Future<void> _testAndSaveUrl() async {
    final url = _customUrlController.text.trim();
    if (url.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Введіть URL бази даних')),
      );
      return;
    }

    setState(() => _isLoading = true);

    try {
      final success = await PowerMonitorService().testAndSetUrl(url);
      if (!mounted) return;

      if (success) {
        bool? clearHistory = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text("Джерело змінено"),
            content: const Text(
                "Ви успішно змінили джерело даних.\n\nБажаєте очистити локальну історію відключень від старого джерела?"),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text("Ні, залишити"),
              ),
              TextButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text("Так, очистити",
                    style: TextStyle(color: Colors.red)),
              ),
            ],
          ),
        );

        if (clearHistory == true) {
          await HistoryService().clearPowerEvents();
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Історію відключень очищено')),
            );
          }
        } else {
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('URL успішно збережено')),
            );
          }
        }
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text(
                  'Помилка: Не вдалося отримати JSON з цього URL або база закрита від читання.')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Помилка: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _testAndSaveTelegramChannel() async {
    final raw = _telegramChannelController.text.trim();
    if (raw.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text(
                'Введіть @username або посилання на публічний Telegram-канал')),
      );
      return;
    }

    setState(() => _isTestingTelegramChannel = true);

    try {
      final previousChannel = _savedTelegramChannel?.toLowerCase();
      final result =
          await PowerMonitorService().testAndSetTelegramChannel(raw);
      if (!mounted) return;

      if (result.success && result.normalizedUsername != null) {
        final normalized = result.normalizedUsername!;
        final changedChannel = previousChannel != null &&
            previousChannel != normalized.toLowerCase();

        setState(() {
          _powerMonitorSource = PowerMonitorSource.telegramChannel;
          _savedTelegramChannel = normalized;
          _savedTelegramTitle = result.channelTitle;
          _savedTelegramPaused = result.isChannelPaused;
          _telegramChannelController.text = '@$normalized';
        });

        final existingEvents = await PowerMonitorService().getLocalEvents();
        if (!mounted) return;

        final hasForeignEvents = existingEvents.any((e) =>
            !e.isManual &&
            !e.firebaseKey
                .toLowerCase()
                .startsWith('tg:${normalized.toLowerCase()}:'));

        if (changedChannel || hasForeignEvents) {
          final clearHistory = await showDialog<bool>(
            context: context,
            builder: (ctx) => AlertDialog(
              title: const Text("Джерело змінено"),
              content: Text(
                "Канал «${result.channelTitle ?? '@$normalized'}» підключено "
                "(знайдено ${result.eventsFound} подій).\n\n"
                "Бажаєте очистити локальну історію відключень від попереднього джерела?",
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text("Ні, залишити"),
                ),
                TextButton(
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text("Так, очистити",
                      style: TextStyle(color: Colors.red)),
                ),
              ],
            ),
          );

          if (clearHistory == true) {
            if (result.fetchResult != null) {
              await PowerMonitorService()
                  .clearNonManualEventsAndApplyTelegram(result.fetchResult!);
            } else {
              await HistoryService().clearPowerEvents();
              await PowerMonitorService().forceRefresh();
            }
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                      'Історію очищено та синхронізовано з @$normalized'),
                ),
              );
            }
            return;
          }
        }

        if (mounted) {
          final statusHint = result.isChannelPaused
              ? 'Увага: моніторинг у цьому каналі зараз зупинено.'
              : 'Знайдено подій: ${result.eventsFound}.';
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                  'Підключено «${result.channelTitle ?? '@$normalized'}». $statusHint'),
            ),
          );
        }
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(result.errorMessage ??
                'Не вдалося прочитати публічний Telegram-канал.'),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Помилка: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _isTestingTelegramChannel = false);
    }
  }

  Future<void> _openExternalUrl(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    try {
      final launched =
          await launchUrl(uri, mode: LaunchMode.externalApplication);
      if (!launched && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не вдалося відкрити посилання: $url')),
        );
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Не вдалося відкрити посилання: $url')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return KeyboardShortcutWrapper(
      shortcuts: AppKeyboardShortcuts.modalShortcuts,
      actions: {
        CloseTopModalOrGoBackIntent:
            CallbackAction<CloseTopModalOrGoBackIntent>(
          onInvoke: (intent) {
            Navigator.of(context).maybePop();
            return null;
          },
        ),
        ToggleShortcutHelpIntent: CallbackAction<ToggleShortcutHelpIntent>(
          onInvoke: (intent) {
            ShortcutHelpDialog.show(context);
            return null;
          },
        ),
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text("Налаштування"),
        ),
        body: _isLoading
            ? const Center(child: CircularProgressIndicator())
            : ListView(
                padding: const EdgeInsets.symmetric(vertical: 8),
                children: [
                  if (!kIsWeb && defaultTargetPlatform == TargetPlatform.windows)
                    const WindowsStartupSettings(),
                  _buildAppearanceCard(),
                  _buildNotificationsCard(),
                  _buildPowerMonitorCard(),
                  _buildBackupCard(),
                  if (Platform.isWindows ||
                      Platform.isLinux ||
                      Platform.isMacOS)
                    _buildLocalApiCard(),
                  _buildUpdateCard(),
                  _buildLogsCard(),
                  const SizedBox(height: 16),
                  _buildFooterInfo(),
                  const SizedBox(height: 32),
                ],
              ),
      ),
    );
  }

  Widget _buildAppearanceCard() {
    return SettingsCard(
      key: const ValueKey('card_appearance'),
      title: "Оформлення та інтерфейс",
      icon: Icons.palette_outlined,
      persistenceKey: 'settings_card_appearance_expanded',
      initiallyExpanded: _cardAppearanceExpanded,
      children: [
        _buildSwitchTile(
          "Темна тема",
          "Використовувати темне оформлення",
          _isDarkMode,
          (val) async {
            setState(() => _isDarkMode = val);
            await _saveSetting('is_dark_mode', val);
            AchievementService().trackThemeToggle();
            if (widget.onThemeChanged != null) widget.onThemeChanged!();
          },
        ),
        _buildCompactThemeSelector(),
        _buildSwitchTile(
          "Анімації",
          "Увімкнути візуальні ефекти та анімації",
          _animationsEnabled,
          (val) async {
            setState(() => _animationsEnabled = val);
            await DarknessThemeService().setAnimationsEnabled(val);
            if (widget.onThemeChanged != null) widget.onThemeChanged!();
          },
        ),
        _buildScaleSelector(),
        const ScheduleVersionFilterTile(),
        _buildSwitchTile(
          "Завжди показувати картку будинку",
          _hideHouseStatusCard
              ? "Недоступно, поки увімкнено повне приховування картки будинку"
              : "За замовчуванням картка показується лише під час екстрених, аварійних або ремонтних відключень",
          _alwaysShowHouseStatusCard,
          _hideHouseStatusCard
              ? null
              : (val) async {
                  if (val) {
                    final confirmed =
                        await _confirmAlwaysShowHouseStatusCard();
                    if (!confirmed || !mounted) return;
                  }
                  setState(() => _alwaysShowHouseStatusCard = val);
                  await _saveSetting(
                      PreferencesHelper.alwaysShowHouseStatusCardKey, val);
                },
          switchKey: const ValueKey('always_show_house_status_card_switch'),
        ),
        _buildSwitchTile(
          "Приховати картку будинку",
          "Повністю не показувати блок статусу обраної адреси над графіком",
          _hideHouseStatusCard,
          (val) async {
            setState(() => _hideHouseStatusCard = val);
            await _saveSetting(PreferencesHelper.hideHouseStatusCardKey, val);
          },
          switchKey: const ValueKey('hide_house_status_card_switch'),
        ),
        _buildSwitchTile(
          "Приховати картку екстрених відключень",
          "Повністю не показувати банер екстрених відключень у вашому регіоні на головному екрані",
          _hideEmergencyAlertBanner,
          (val) async {
            setState(() => _hideEmergencyAlertBanner = val);
            await _saveSetting(
                PreferencesHelper.hideEmergencyAlertBannerKey, val);
          },
          switchKey: const ValueKey('hide_emergency_alert_banner_switch'),
        ),
      ],
    );
  }

  Widget _buildNotificationsCard() {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return SettingsCard(
      key: const ValueKey('card_notifications'),
      title: "Сповіщення",
      icon: Icons.notifications_outlined,
      persistenceKey: 'settings_card_notifications_expanded',
      initiallyExpanded: _cardNotificationsExpanded,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  "Черги для сповіщень",
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              TextButton.icon(
                key: const ValueKey('settings_manage_notification_groups'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                ),
                onPressed: _openNotificationGroupsPicker,
                icon: const Icon(Icons.tune_rounded, size: 16),
                label: const Text('Додати / змінити'),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: _notificationGroups.isEmpty
              ? Text(
                  'Жодної черги не обрано',
                  style: TextStyle(
                    fontSize: 12.5,
                    color: colorScheme.onSurfaceVariant,
                  ),
                )
              : Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: _notificationGroups.map((group) {
                    final parsed = parseQualifiedGroup(group);
                    final showBadge = _hasKemAddress ||
                        _notificationGroups.any((g) =>
                            parseQualifiedGroup(g).region == DtekRegion.kem);
                    final label = showBadge
                        ? AppFormatters.formatGroupBadge(parsed.group,
                            region: parsed.region)
                        : AppFormatters.formatGroupName(parsed.group);
                    final canRemove = _notificationGroups.length > 1;
                    return InputChip(
                      key: ValueKey('settings_notif_group_$group'),
                      label: Text(label),
                      selected: true,
                      onDeleted: canRemove
                          ? () {
                              setState(() {
                                _notificationGroups.remove(group);
                              });
                              _saveGroups();
                            }
                          : null,
                      onPressed: _openNotificationGroupsPicker,
                    );
                  }).toList(),
                ),
        ),
        const SizedBox(height: 10),
        _buildNotificationSubBlock(
          icon: Icons.notifications_active_outlined,
          title: "До відключення світла",
          subtitle: "Кожне нагадування можна увімкнути окремо",
          chips: [
            _buildNotificationChip(
              label: "1 година",
              selected: _notify1hBeforeOff,
              onSelected: (val) {
                setState(() => _notify1hBeforeOff = val);
                _saveSetting('notify_1h_before_off', val);
              },
            ),
            _buildNotificationChip(
              label: "30 хвилин",
              selected: _notify30mBeforeOff,
              onSelected: (val) {
                setState(() => _notify30mBeforeOff = val);
                _saveSetting('notify_30m_before_off', val);
              },
            ),
            _buildNotificationChip(
              label: "5 хвилин",
              selected: _notify5mBeforeOff,
              onSelected: (val) {
                setState(() => _notify5mBeforeOff = val);
                _saveSetting('notify_5m_before_off', val);
              },
            ),
          ],
        ),
        const SizedBox(height: 4),
        _buildNotificationSubBlock(
          icon: Icons.lightbulb_outline,
          title: "До відновлення світла",
          subtitle: "Кожне нагадування можна увімкнути окремо",
          chips: [
            _buildNotificationChip(
              label: "1 година",
              selected: _notify1hBeforeOn,
              onSelected: (val) {
                setState(() => _notify1hBeforeOn = val);
                _saveSetting('notify_1h_before_on', val);
              },
            ),
            _buildNotificationChip(
              label: "30 хвилин",
              selected: _notify30mBeforeOn,
              onSelected: (val) {
                setState(() => _notify30mBeforeOn = val);
                _saveSetting('notify_30m_before_on', val);
              },
            ),
          ],
        ),
        const SizedBox(height: 6),
        Divider(
          height: 1,
          thickness: 1,
          color: colorScheme.outlineVariant.withValues(alpha: 0.15),
        ),
        const SizedBox(height: 4),
        if (_showAndroidNotificationControls) ...[
          _buildSwitchTile(
              'Замінювати попередні нагадування',
              'Кожне нове нагадування про ту саму подію оновлює попереднє у шторці',
              _mergeReminders, (value) {
            setState(() => _mergeReminders = value);
            _saveSetting(AndroidOutageNotifications.mergeKey, value);
          }),
          _buildNotificationSubBlock(
              icon: Icons.timer_outlined,
              title: 'Залишати після планового часу',
              subtitle: 'Для нагадувань про відключення та відновлення',
              chips: [
                for (final minutes in AndroidOutageNotifications.graceChoices)
                  _buildNotificationChip(
                      label: minutes == 0
                          ? 'Одразу'
                          : minutes >= 60
                              ? '${minutes ~/ 60} год'
                              : '$minutes хв',
                      selected: _graceMinutes == minutes,
                      onSelected: (_) {
                        setState(() => _graceMinutes = minutes);
                        _saveDuration(
                            AndroidOutageNotifications.graceKey, minutes);
                      })
              ]),
          _buildNotificationSubBlock(
              icon: Icons.history,
              title: 'Прибирати інформаційні сповіщення через',
              subtitle:
                  'Про зміни графіка, завершення робіт і скасування екстрених',
              chips: [
                for (final hours in AndroidOutageNotifications.hoursChoices)
                  _buildNotificationChip(
                      label: '$hours год',
                      selected: _retentionHours == hours,
                      onSelected: (_) {
                        setState(() => _retentionHours = hours);
                        _saveDuration(
                            AndroidOutageNotifications.hoursKey, hours);
                      })
              ]),
        ],
        _buildSwitchTile(
          "Зміна графіка",
          "Сповіщення про зміни у сьогоднішньому графіку відключень",
          _notifyScheduleChange,
          (val) {
            setState(() => _notifyScheduleChange = val);
            _saveSetting('notify_schedule_change', val);
          },
        ),
        if (_notifyScheduleChange)
          _buildSwitchTile(
            "Зміни у минулих годинах",
            "Сповіщати, якщо оновлення торкнулося лише вже минулих годин сьогодні",
            _notifyPastScheduleChanges,
            (val) {
              setState(() => _notifyPastScheduleChanges = val);
              _saveSetting(
                ScheduleChangeNotificationService.notifyPastChangesPrefKey,
                val,
              );
            },
          ),
        _buildSwitchTile(
          "Графік на завтра",
          "Сповіщення у разі публікації чи зміни графіка на наступний день",
          _notifyTomorrowSchedule,
          (val) {
            setState(() => _notifyTomorrowSchedule = val);
            _saveSetting('notify_tomorrow_schedule', val);
          },
        ),
        _buildSwitchTile(
          "Екстрені відключення",
          "Сповіщення у разі запровадження або скасування екстрених відключень",
          _notifyEmergencyOutages,
          (val) {
            setState(() => _notifyEmergencyOutages = val);
            _saveSetting('notify_emergency_outages', val);
            unawaited(FcmService().syncTopicSubscriptions());
          },
        ),
        _buildSwitchTile(
          "Аварійні відключення за адресою",
          "Сповіщення про локальні аварійні та планові роботи з часом відновлення для збережених будинків",
          _notifyHouseOutages,
          (val) {
            setState(() => _notifyHouseOutages = val);
            _saveSetting(AddressStorageService.notifyHouseOutagesPrefKey, val);
          },
        ),
        ListTile(
          leading: Icon(Icons.location_on_outlined, color: colorScheme.primary),
          title: const Text(
            "Мої адреси",
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w500),
          ),
          subtitle: const Text(
            "Додавання будинків, вибір основної адреси та налаштування сповіщень",
            style: TextStyle(fontSize: 12),
          ),
          trailing: const Icon(Icons.chevron_right_rounded),
          onTap: () => AddressManagerSheet.show(context),
        ),
      ],
    );
  }

  Future<void> _openNotificationGroupsPicker() async {
    final knownKem = <String>{..._knownKemGroups};
    var hasKemAddr = _hasKemAddress;
    try {
      final savedAddresses = await AddressStorageService().getAllAddresses();
      for (final addr in savedAddresses) {
        if (addr.region == DtekRegion.kem) {
          hasKemAddr = true;
          knownKem.addAll(addr.groups.where((g) => g.isNotEmpty));
        }
      }
    } catch (_) {}
    try {
      final lastKnown = await HistoryService().getLastKnownSchedules();
      for (final key in lastKnown.keys) {
        final parsed = parseQualifiedGroup(key);
        if (parsed.region == DtekRegion.kem && parsed.group.isNotEmpty) {
          knownKem.add(parsed.group);
        }
      }
    } catch (_) {}
    if (!mounted) return;
    _hasKemAddress = hasKemAddr;
    _knownKemGroups = ParserService.sortGroupIds(knownKem);

    final initialRegion = _notificationGroups.any(
            (g) => parseQualifiedGroup(g).region == DtekRegion.kem) ||
        _hasKemAddress
        ? DtekRegion.kem
        : DtekRegion.krem;
    final selected = await QueuePickerSheet.showMulti(
      context,
      initialRegion: initialRegion,
      selectedQualified: _notificationGroups,
      kremGroups: ParserService.allGroups,
      kemGroups: _knownKemGroups,
      title: 'Черги для сповіщень',
    );
    if (selected == null || !mounted) return;
    setState(() {
      _notificationGroups = selected;
      final kemSet = {..._knownKemGroups};
      for (final g in selected) {
        final parsed = parseQualifiedGroup(g);
        if (parsed.region == DtekRegion.kem && parsed.group.isNotEmpty) {
          kemSet.add(parsed.group);
        }
      }
      _knownKemGroups = ParserService.sortGroupIds(kemSet);
    });
    await _saveGroups();
  }

  Widget _buildNotificationSubBlock({
    required IconData icon,
    required String title,
    required String subtitle,
    required List<Widget> chips,
  }) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    final borderColor = colorScheme.outlineVariant.withValues(
      alpha: isDark ? 0.35 : 0.5,
    );

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: borderColor, width: 1.5),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Icon(
                icon,
                size: 20,
                color: colorScheme.primary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        color: colorScheme.onSurface,
                        letterSpacing: -0.1,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: 11,
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: chips,
          ),
        ],
      ),
    );
  }

  Widget _buildNotificationChip({
    required String label,
    required bool selected,
    required ValueChanged<bool> onSelected,
  }) {
    return FilterChip(
      label: Text(label),
      selected: selected,
      onSelected: onSelected,
    );
  }

  Widget _buildPowerMonitorCard() {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isTelegram =
        _powerMonitorSource == PowerMonitorSource.telegramChannel;

    return SettingsCard(
      key: const ValueKey('card_power_monitor'),
      title: "Моніторинг 220 В",
      subtitle: "Telegram-канал СвітлоБота або власний сенсор",
      icon: Icons.monitor_heart_outlined,
      persistenceKey: 'settings_card_power_monitor_expanded',
      initiallyExpanded: _cardPowerMonitorExpanded,
      children: [
        _buildSwitchTile(
          "Реальний моніторинг",
          isTelegram
              ? "Фактичний статус через публічний Telegram-канал"
              : "Фактичний статус через власний сенсор (Firebase)",
          _powerMonitorEnabled,
          (val) async {
            setState(() => _powerMonitorEnabled = val);
            await _saveSetting('power_monitor_enabled', val);
            await PowerMonitorService().setEnabled(val);
          },
        ),
        if (_powerMonitorEnabled) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Джерело даних',
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 6),
                SizedBox(
                  width: double.infinity,
                  child: SegmentedButton<PowerMonitorSource>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment<PowerMonitorSource>(
                        value: PowerMonitorSource.telegramChannel,
                        label: Text(
                          'Telegram (СвітлоБот)',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        icon: Icon(Icons.send_rounded, size: 16),
                      ),
                      ButtonSegment<PowerMonitorSource>(
                        value: PowerMonitorSource.firebase,
                        label: Text(
                          'Firebase',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        icon: Icon(Icons.storage_rounded, size: 16),
                      ),
                    ],
                    selected: {_powerMonitorSource},
                    onSelectionChanged: _isTestingTelegramChannel
                        ? null
                        : (selection) async {
                            final next = selection.first;
                            if (next == _powerMonitorSource) return;
                            setState(() => _powerMonitorSource = next);
                            await PowerMonitorService().setSource(next);
                            if (mounted) {
                              setState(() {
                                _savedTelegramChannel =
                                    PowerMonitorService().telegramChannel;
                                _savedTelegramTitle =
                                    PowerMonitorService().telegramChannelTitle;
                                _savedTelegramPaused =
                                    PowerMonitorService().isTelegramChannelPaused;
                              });
                            }
                          },
                  ),
                ),
              ],
            ),
          ),
          if (isTelegram) ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: TextField(
                      controller: _telegramChannelController,
                      enabled: !_isTestingTelegramChannel,
                      decoration: InputDecoration(
                        labelText: 'Публічний Telegram-канал',
                        hintText:
                            '@svitlobot_... або https://t.me/svitlobot_...',
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                        isDense: true,
                      ),
                      onSubmitted: (_) => _testAndSaveTelegramChannel(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    style: FilledButton.styleFrom(
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 14, vertical: 12),
                    ),
                    onPressed: _isTestingTelegramChannel
                        ? null
                        : _testAndSaveTelegramChannel,
                    child: _isTestingTelegramChannel
                        ? const SizedBox(
                            width: 18,
                            height: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Text('Зберегти'),
                  ),
                ],
              ),
            ),
            if (_savedTelegramChannel != null) ...[
              Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                child: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: (_savedTelegramPaused
                            ? Colors.orange
                            : colorScheme.primary)
                        .withValues(alpha: 0.08),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: (_savedTelegramPaused
                              ? Colors.orange
                              : colorScheme.primary)
                          .withValues(alpha: 0.3),
                    ),
                  ),
                  child: Row(
                    children: [
                      Icon(
                        _savedTelegramPaused
                            ? Icons.pause_circle_outline
                            : Icons.check_circle_outline,
                        color: _savedTelegramPaused
                            ? Colors.orange
                            : colorScheme.primary,
                        size: 20,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _savedTelegramTitle ?? '@$_savedTelegramChannel',
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            Text(
                              _savedTelegramPaused
                                  ? '@$_savedTelegramChannel · Моніторинг у каналі зупинено'
                                  : '@$_savedTelegramChannel · Активний публічний канал',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        tooltip: 'Відкрити канал у Telegram',
                        icon: const Icon(Icons.open_in_new, size: 18),
                        onPressed: () => _openExternalUrl(
                            'https://t.me/$_savedTelegramChannel'),
                      ),
                    ],
                  ),
                ),
              ),
            ],
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
              child: Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: colorScheme.surfaceContainerHighest
                      .withValues(alpha: 0.45),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Не потребує власного датчика чи Firebase — читає відкриту стрічку каналу СвітлоБота та відновлює історію відключень для звірки з графіком ДТЕК.',
                      style: theme.textTheme.bodySmall,
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Оптимізація батареї: опитування працює лише коли застосунок відкритий (раз на 2 хв) та попутно під час планового оновлення графіка. Для миттєвих пушів увімкніть сповіщення безпосередньо в Telegram.',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 6),
                          ),
                          icon: const Icon(Icons.map_outlined, size: 16),
                          label: const Text('Знайти канал на мапі СвітлоБота'),
                          onPressed: () =>
                              _openExternalUrl('https://svitlobot.in.ua/map'),
                        ),
                        TextButton.icon(
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 6),
                          ),
                          icon: const Icon(Icons.public, size: 16),
                          label: const Text('svitlobot.in.ua'),
                          onPressed: () =>
                              _openExternalUrl('https://svitlobot.in.ua/'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ] else ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _customUrlController,
                      decoration: InputDecoration(
                        labelText: 'URL бази даних Firebase',
                        hintText: 'https://xxx.firebasedatabase.app',
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                        ),
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    style: FilledButton.styleFrom(
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 16, vertical: 12),
                    ),
                    onPressed: _testAndSaveUrl,
                    child: const Text('Зберегти'),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: DropdownButtonFormField<int>(
                initialValue: _powerMonitorTtlMinutes,
                decoration: InputDecoration(
                  labelText: 'Час до застарівання даних (TTL)',
                  helperText:
                      'Якщо сенсор мовчить понад цей час, статус стає UNKNOWN. Для сенсорів без регулярного пінгу оберіть «Вимкнено».',
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                  isDense: true,
                ),
                items: const [
                  DropdownMenuItem(value: 5, child: Text('5 хвилин')),
                  DropdownMenuItem(value: 15, child: Text('15 хвилин')),
                  DropdownMenuItem(
                      value: 25, child: Text('25 хвилин (Рекомендовано)')),
                  DropdownMenuItem(value: 45, child: Text('45 хвилин')),
                  DropdownMenuItem(
                      value: 60, child: Text('60 хвилин (1 година)')),
                  DropdownMenuItem(
                      value: 720, child: Text('12 годин (Рідкісний пінг)')),
                  DropdownMenuItem(
                      value: 1440, child: Text('24 години (1 доба)')),
                  DropdownMenuItem(
                      value: 0, child: Text('Вимкнено (без таймауту)')),
                ],
                onChanged: (val) async {
                  if (val != null) {
                    setState(() => _powerMonitorTtlMinutes = val);
                    await PowerMonitorService().setTtlMinutes(val);
                  }
                },
              ),
            ),
            if (PowerMonitorService.isAuthorizationError(
                PowerMonitorService().lastSyncError)) ...[
              Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                child: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.red.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(
                        color: Colors.redAccent.withValues(alpha: 0.4)),
                  ),
                  child: const Row(
                    children: [
                      Icon(Icons.warning_amber_rounded,
                          color: Colors.redAccent, size: 20),
                      SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          "Помилка доступу до Firebase (HTTP 401/403). Перевірте правила бази даних (.read: true). Опитування тимчасово призупинено для збереження батареї.",
                          style:
                              TextStyle(fontSize: 12, color: Colors.redAccent),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ],
        ListTile(
          leading: Icon(Icons.help_outline, color: colorScheme.primary),
          title: const Text("Як налаштувати моніторинг? (Інструкція)"),
          trailing: const Icon(Icons.arrow_forward_ios, size: 14),
          onTap: () {
            Navigator.push(
              context,
              MaterialPageRoute(
                  builder: (_) => const PowerMonitorGuideScreen()),
            );
          },
        ),
      ],
    );
  }

  Widget _buildBackupCard() {
    return SettingsCard(
      key: const ValueKey('card_backup'),
      title: "Резервне копіювання (Beta)",
      subtitle: "Зберігайте, відновлюйте та переносьте історію",
      icon: Icons.cloud_outlined,
      persistenceKey: 'settings_card_backup_expanded',
      initiallyExpanded: _cardBackupExpanded,
      children: [
        ListTile(
          leading: const Icon(Icons.download),
          title: const Text("Створити резервну копію"),
          subtitle: const Text("Зберегти базу даних у файл"),
          onTap: () async {
            try {
              setState(() => _isLoading = true);
              final path = await BackupService().exportDatabase();
              if (!mounted) return;
              if (path != null) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text("Збережено в: $path")),
                );
              }
            } catch (e) {
              if (!mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text("Помилка експорту: $e")),
              );
            } finally {
              if (mounted) setState(() => _isLoading = false);
            }
          },
        ),
        ListTile(
          leading: const Icon(Icons.upload),
          title: const Text("Відновити з файлу"),
          subtitle: const Text("Замінити поточну базу даних"),
          onTap: () async {
            bool? confirm = await showDialog<bool>(
              context: context,
              builder: (ctx) => AlertDialog(
                title: const Text("Відновлення даних"),
                content: const Text(
                    "УВАГА! Всі поточні дані будуть замінені даними з файлу. Це неможливо скасувати.\n\nПродовжити?"),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    child: const Text("Скасувати"),
                  ),
                  TextButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    child: const Text(
                      "Відновити",
                      style: TextStyle(color: Colors.red),
                    ),
                  ),
                ],
              ),
            );

            if (confirm != true) return;

            try {
              setState(() => _isLoading = true);
              await BackupService().importDatabase();
              if (!mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(
                  content: Text(
                      "Базу даних успішно відновлено! Перезапустіть застосунок для оновлення даних."),
                ),
              );
            } catch (e) {
              if (!mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text("Помилка відновлення: $e")),
              );
            } finally {
              if (mounted) setState(() => _isLoading = false);
            }
          },
        ),
        ListTile(
          leading: const Icon(Icons.date_range),
          title: const Text("Експорт історії за період (JSON)"),
          subtitle: const Text("Зберегти дані до обраної дати"),
          onTap: () async {
            final DateTimeRange? picked = await showDateRangePicker(
              context: context,
              firstDate: DateTime(2024),
              lastDate: DateTime.now(),
              helpText: 'Оберіть період для експорту',
            );

            if (picked != null) {
              try {
                setState(() => _isLoading = true);
                final path = await BackupService().exportPartialHistory(
                  picked.start,
                  picked.end,
                );
                if (!mounted) return;
                if (path != null) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text("Збережено в: $path")),
                  );
                }
              } catch (e) {
                if (!mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text("Помилка: $e")),
                );
              } finally {
                if (mounted) setState(() => _isLoading = false);
              }
            }
          },
        ),
        ListTile(
          leading: const Icon(Icons.data_object),
          title: const Text("Імпорт історії з JSON"),
          subtitle: const Text("Додати збережені раніше події та графіки"),
          onTap: () async {
            try {
              setState(() => _isLoading = true);
              final count = await BackupService().importPartialHistory();
              if (!mounted) return;
              if (count > 0) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                        "Успішно додано записів: $count. Перезапустіть застосунок."),
                  ),
                );
              }
            } catch (e) {
              if (!mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text("Помилка імпорту: $e")),
              );
            } finally {
              if (mounted) setState(() => _isLoading = false);
            }
          },
        ),
        ListTile(
          leading: const Icon(Icons.edit_calendar),
          title: const Text("Ручне редагування графіка"),
          subtitle: const Text("Створити або змінити дані історії"),
          trailing: const Icon(Icons.arrow_forward_ios, size: 14),
          onTap: () {
            Navigator.push(
              context,
              MaterialPageRoute(
                builder: (context) => const ManualScheduleEditor(),
              ),
            );
          },
        ),
      ],
    );
  }

  Widget _buildLocalApiCard() {
    final apiService = LocalApiService();
    final isRunning = _localApiEnabled && apiService.isRunning;
    final lastError = apiService.lastError;
    final activePort = isRunning ? apiService.port : _localApiPort;

    return SettingsCard(
      key: const ValueKey('card_local_api'),
      title: "Локальний REST API (ПК)",
      subtitle: "Швидкий доступ до даних для інших програм (127.0.0.1)",
      icon: Icons.api_outlined,
      persistenceKey: 'settings_card_local_api_expanded',
      initiallyExpanded: _cardLocalApiExpanded,
      children: [
        _buildSwitchTile(
          "Увімкнути локальний API",
          "Швидкий доступ до даних з інших програм на комп'ютері (127.0.0.1)",
          _localApiEnabled,
          (val) async {
            setState(() => _localApiEnabled = val);
            await _saveSetting('local_api_enabled', val);
            if (val) {
              await apiService.start(port: _localApiPort);
            } else {
              await apiService.stop();
            }
            if (mounted) setState(() {});
          },
        ),
        if (_localApiEnabled) ...[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _portController,
                    keyboardType: TextInputType.number,
                    decoration: InputDecoration(
                      labelText: 'Порт сервера',
                      hintText: '18080',
                      helperText: isRunning
                          ? 'Сервер активний: http://127.0.0.1:$activePort/api/v1'
                          : (lastError ?? 'Сервер зупинено'),
                      helperStyle: TextStyle(
                        color: isRunning ? Colors.green : Colors.orange,
                        fontSize: 11,
                      ),
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  style: FilledButton.styleFrom(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                    padding: const EdgeInsets.symmetric(
                        horizontal: 16, vertical: 12),
                  ),
                  onPressed: () async {
                    final newPort =
                        int.tryParse(_portController.text.trim()) ?? 18080;
                    if (newPort < 1024 || newPort > 65535) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                            content: Text('Вкажіть порт від 1024 до 65535')),
                      );
                      return;
                    }
                    setState(() => _localApiPort = newPort);
                    try {
                      final prefs = await PreferencesHelper.getSafeInstance();
                      await prefs.setInt('local_api_port', newPort);
                    } catch (_) {}

                    final success = await apiService.restart(port: newPort);
                    if (mounted) {
                      setState(() {});
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text(
                            success
                                ? 'Сервер перезапущено на порту $newPort'
                                : (apiService.lastError ??
                                    'Помилка перезапуску сервера'),
                          ),
                        ),
                      );
                    }
                  },
                  child: const Text('Застосувати'),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                OutlinedButton.icon(
                  icon: const Icon(Icons.copy, size: 16),
                  label: const Text('Копіювати URL статусу'),
                  onPressed: () {
                    Clipboard.setData(ClipboardData(
                        text: 'http://127.0.0.1:$activePort/api/v1/status'));
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                            'URL скопійовано: http://127.0.0.1:$activePort/api/v1/status'),
                        duration: const Duration(seconds: 2),
                      ),
                    );
                  },
                ),
                OutlinedButton.icon(
                  icon: const Icon(Icons.code, size: 16),
                  label: const Text('Копіювати URL OpenAPI'),
                  onPressed: () {
                    Clipboard.setData(ClipboardData(
                        text:
                            'http://127.0.0.1:$activePort/api/v1/openapi.json'));
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                            'URL скопійовано: http://127.0.0.1:$activePort/api/v1/openapi.json'),
                        duration: const Duration(seconds: 2),
                      ),
                    );
                  },
                ),
                OutlinedButton.icon(
                  icon: const Icon(Icons.menu_book, size: 16),
                  label: const Text('Копіювати URL документації'),
                  onPressed: () {
                    Clipboard.setData(ClipboardData(
                        text: 'http://127.0.0.1:$activePort/api/v1/docs'));
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                            'URL скопійовано: http://127.0.0.1:$activePort/api/v1/docs (Swagger UI)'),
                        duration: const Duration(seconds: 2),
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildUpdateCard() {
    return Consumer(
      builder: (context, ref, child) {
        final updateState = ref.watch(appUpdateProvider);
        final info = updateState.updateInfo;
        final hasUpdate = info != null && info.hasUpdate;
        final isSkipped = hasUpdate && updateState.isIgnored;
        final isChecking = updateState.status == AppUpdateStatus.checking;

        return SettingsCard(
          key: const ValueKey('card_update'),
          title: "Оновлення програми",
          subtitle: isSkipped
              ? "Версію v${info.latestVersion} пропущено"
              : hasUpdate
                  ? "Доступна нова версія v${info.latestVersion}"
                  : "Останні випуски Lumen на GitHub",
          icon: Icons.system_update_alt_rounded,
          persistenceKey: 'settings_card_update_expanded',
          initiallyExpanded: _cardUpdateExpanded,
          children: [
            ListTile(
              leading: Icon(
                isSkipped
                    ? Icons.notifications_off_outlined
                    : hasUpdate
                        ? Icons.new_releases_rounded
                        : Icons.check_circle_outline_rounded,
                color: isSkipped
                    ? Theme.of(context).colorScheme.onSurfaceVariant
                    : hasUpdate
                        ? Colors.orangeAccent
                        : Colors.green,
              ),
              title: Text(
                isSkipped
                    ? "Версію v${info.latestVersion} пропущено"
                    : hasUpdate
                        ? "Доступне оновлення: v${info.latestVersion}"
                        : "Поточна версія: ${_formatDisplayVersion(info?.currentVersion)}",
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              subtitle: Text(
                updateState.status == AppUpdateStatus.error
                    ? (updateState.errorMessage ?? "Помилка перевірки")
                    : (isSkipped
                        ? "Нагадування вимкнено. Натисніть для перегляду випуску"
                        : hasUpdate
                            ? "Натисніть для перегляду опису випуску"
                            : (updateState.status == AppUpdateStatus.idle ||
                                    updateState.status ==
                                        AppUpdateStatus.checking
                                ? "Очікування перевірки останніх випусків..."
                                : "Використовується актуальна версія")),
              ),
              trailing: isChecking
                  ? const SizedBox(
                      width: 24,
                      height: 24,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : IconButton(
                      icon: const Icon(Icons.refresh_rounded),
                      tooltip: "Перевірити оновлення зараз",
                      onPressed: () async {
                        final res = await ref
                            .read(appUpdateProvider.notifier)
                            .checkManually();
                        if (!context.mounted) return;
                        if (res != null && res.hasUpdate) {
                          AppUpdateDialog.show(context, res);
                        } else if (res != null) {
                          ScaffoldMessenger.of(context).hideCurrentSnackBar();
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content:
                                  Text("Встановлено останню версію Lumen!"),
                              duration: Duration(seconds: 2),
                              behavior: SnackBarBehavior.floating,
                            ),
                          );
                        } else {
                          ScaffoldMessenger.of(context).hideCurrentSnackBar();
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text(
                                  "Не вдалося перевірити оновлення. Спробуйте пізніше."),
                              duration: Duration(seconds: 3),
                              behavior: SnackBarBehavior.floating,
                            ),
                          );
                        }
                      },
                    ),
              onTap:
                  hasUpdate ? () => AppUpdateDialog.show(context, info) : null,
            ),
          ],
        );
      },
    );
  }

  String _formatDisplayVersion(String? remoteCurrent) {
    final v = _appVersion.isNotEmpty ? _appVersion : remoteCurrent;
    if (v != null && v.isNotEmpty && v != '0.0.0' && v != 'Unknown') {
      return v.startsWith('v') || v.startsWith('V') ? v : 'v$v';
    }
    return '...';
  }

  Widget _buildLogsCard() {
    return SettingsCard(
      key: const ValueKey('card_logs'),
      title: "Журнал та діагностика",
      subtitle: "Історія роботи та налаштування запису логів",
      icon: Icons.description_outlined,
      persistenceKey: 'settings_card_logs_expanded',
      initiallyExpanded: _cardLogsExpanded,
      children: [
        ListTile(
          leading: const Icon(Icons.list_alt),
          title: const Text("Переглянути логи"),
          subtitle: const Text("Історія роботи фонових завдань"),
          trailing: const Icon(Icons.arrow_forward_ios, size: 14),
          onTap: () {
            Navigator.push(
              context,
              MaterialPageRoute(builder: (context) => const LogsPage()),
            );
          },
        ),
        _buildSwitchTile(
          "Увімкнути логування",
          "Компактний журнал роботи; помилки зберігаються завжди",
          _enableLogging,
          (val) {
            setState(() => _enableLogging = val);
            _saveSetting('enable_logging', val);
          },
        ),
        if (Platform.isAndroid && _enableLogging)
          _buildSwitchTile(
            "Докладна діагностика Android на 2 години",
            "Етапи завантаження та стан системи. Потім — компактний журнал",
            _enableLogging && _verboseAndroidDiagnostics,
            (val) async {
              try {
                await AndroidDiagnosticSettings.setVerbose(val);
                if (!mounted) return;
                setState(() => _verboseAndroidDiagnostics = val);
              } catch (error) {
                AppLogger.e('Cannot change Android diagnostic mode',
                    tag: 'SettingsPage', error: error);
              }
            },
          ),
      ],
    );
  }

  Widget _buildFooterInfo() {
    final theme = Theme.of(context);
    final textTheme = theme.textTheme;

    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (_appVersion.isNotEmpty)
            Text(
              "Lumen v$_appVersion",
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: textTheme.bodyMedium?.color?.withValues(alpha: 0.7) ??
                    Colors.grey,
              ),
            ),
          const SizedBox(height: 6),
          Text(
            "Розробник: @maksim0-debug",
            style: TextStyle(
              fontSize: 12,
              color: textTheme.bodySmall?.color?.withValues(alpha: 0.6) ??
                  Colors.grey,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            "© 2026 maksim0-debug. All rights reserved.",
            style: TextStyle(
              fontSize: 11,
              color: textTheme.bodySmall?.color?.withValues(alpha: 0.4) ??
                  Colors.grey,
            ),
          ),
        ],
      ),
    );
  }

  Future<bool> _confirmAlwaysShowHouseStatusCard() async {
    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: Icon(
          Icons.warning_amber_rounded,
          color: Theme.of(dialogContext).brightness == Brightness.dark
              ? const Color(0xFFFFB74D)
              : const Color(0xFFE65100),
          size: 30,
        ),
        title: const Text('Увага: неточні дані ДТЕК'),
        content: const Text(
          'На дані сайту ДТЕК не можна покладатися для визначення реальної '
          'наявності світла в будинку — інформація оновлюється із запізненням '
          'або занадто часто помиляється.\n\n'
          'Навіть якщо картка показуватиме, що світло є, у реальності '
          'електроенергії може не бути. За цими даними неможливо надійно '
          'визначити, чи є світло в домі — можна відстежувати лише зафіксовані '
          'аварійні, екстрені відключення та ремонтні роботи.\n\n'
          'Для точного контролю наявності світла використовуйте датчик 220 В.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Скасувати'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Увімкнути все одно'),
          ),
        ],
      ),
    );
    return result ?? false;
  }

  Widget _buildScaleSelector() {
    const availableScales = [0.50, 0.75, 0.90, 1.00, 1.15];
    final selectedScale = availableScales.contains(_uiScale) ? _uiScale : 1.00;

    return ListTile(
      title: const Text(
        "Масштаб",
        style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
      ),
      subtitle: Text(
        "Розмір елементів інтерфейсу",
        style: TextStyle(
          fontSize: 12,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
      trailing: DropdownButton<double>(
        value: selectedScale,
        underline: Container(),
        onChanged: (double? newValue) async {
          if (newValue != null) {
            setState(() => _uiScale = newValue);
            try {
              final prefs = await PreferencesHelper.getSafeInstance();
              await prefs.setDouble('ui_scale', newValue);
            } catch (e) {
              AppLogger.e("Error saving ui_scale",
                  tag: 'SettingsPage', error: e);
            }
            if (widget.onScaleChanged != null) widget.onScaleChanged!();
          }
        },
        items: const [
          DropdownMenuItem(value: 0.50, child: Text("50%")),
          DropdownMenuItem(value: 0.75, child: Text("75%")),
          DropdownMenuItem(value: 0.90, child: Text("90%")),
          DropdownMenuItem(value: 1.00, child: Text("100%")),
          DropdownMenuItem(value: 1.15, child: Text("115%")),
        ],
      ),
    );
  }

  Widget _buildSwitchTile(
    String title,
    String subtitle,
    bool value,
    ValueChanged<bool>? onChanged, {
    Key? switchKey,
  }) {
    return SwitchListTile(
      key: switchKey,
      title: Text(
        title,
        style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
      ),
      subtitle: Text(
        subtitle,
        style: TextStyle(
          fontSize: 12,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
      value: value,
      activeThumbColor: Theme.of(context).colorScheme.primary,
      onChanged: onChanged,
    );
  }

  Widget _buildCompactThemeSelector() {
    final themeService = DarknessThemeService();
    final currentMode = themeService.mode;
    final showNewYearOption =
        themeService.isInNewYearSeason || currentMode == 'newYear';

    final items = <DropdownMenuItem<String>>[
      const DropdownMenuItem(
        value: 'off',
        child: Text("Стандартний"),
      ),
      const DropdownMenuItem(
        value: 'auto',
        child: Text("Автоматично"),
      ),
      if (showNewYearOption)
        const DropdownMenuItem(
          value: 'newYear',
          child: Text("🎄 Новий рік"),
        ),
      const DropdownMenuItem(
        value: 'solarpunk',
        child: Text("🌿 Solarpunk"),
      ),
      const DropdownMenuItem(
        value: 'dieselpunk',
        child: Text("⚙️ Dieselpunk"),
      ),
      const DropdownMenuItem(
        value: 'cyberpunk',
        child: Text("🌃 Cyberpunk"),
      ),
      const DropdownMenuItem(
        value: 'stalker',
        child: Text("☢️ Stalker"),
      ),
    ];

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ListTile(
          title: const Text(
            "Стиль оформлення",
            style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
          ),
          subtitle: Text(
            _getModeDescription(currentMode, themeService),
            style: TextStyle(
              fontSize: 12,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          trailing: DropdownButton<String>(
            key: const ValueKey('settings_theme_mode_dropdown'),
            value: currentMode,
            underline: Container(),
            onChanged: (String? newValue) async {
              if (newValue == null) return;
              if (newValue == 'newYear' && !themeService.isInNewYearSeason) {
                if (mounted) {
                  setState(() {});
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('Святкова подія завершилась 2 січня'),
                      behavior: SnackBarBehavior.floating,
                    ),
                  );
                }
                return;
              }
              await themeService.setMode(newValue);
              if (!mounted) return;
              setState(() {});
              widget.onThemeChanged?.call();
            },
            items: items,
          ),
        ),
        if (currentMode == 'newYear')
          ListTile(
            key: const ValueKey('settings_new_year_customize_tile'),
            leading: Icon(
              Icons.auto_awesome,
              color: Theme.of(context).colorScheme.primary,
              size: 20,
            ),
            title: const Text(
              "Святкові ефекти (гірлянда та сніг)",
              style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
            ),
            subtitle: const Text(
              "Налаштувати снігопад, режим гірлянди або вимкнути подію",
              style: TextStyle(fontSize: 12),
            ),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () async {
              await NewYearEventSheet.show(
                context,
                onThemeChanged: () {
                  if (mounted) setState(() {});
                  widget.onThemeChanged?.call();
                },
                darknessService: themeService,
              );
              if (mounted) setState(() {});
            },
          ),
      ],
    );
  }

  String _getModeDescription(String mode, DarknessThemeService service) {
    if (mode == 'off') return "Стандартне світле або темне оформлення";
    if (mode == 'auto') return "Змінюється від часу без світла";
    if (mode == 'newYear') {
      return service.isNewYearAutoActive
          ? "Святкова подія (25 груд. – 2 січ.) · автоувімкнено"
          : "Святкова зимова подія (25 груд. – 2 січ.)";
    }
    return "Фіксована тема";
  }
}
