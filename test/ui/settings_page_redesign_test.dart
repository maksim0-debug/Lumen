import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:lumen/services/app_info_service.dart';
import 'package:lumen/services/power_monitor_service.dart';
import 'package:lumen/services/preferences_helper.dart';
import 'package:lumen/ui/settings_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({
      'is_dark_mode': true,
      'notify_1h_before_off': true,
      'notify_30m_before_off': true,
      'notify_5m_before_off': true,
      'notify_1h_before_on': true,
      'notify_30m_before_on': true,
      'selected_group': '1.1',
      'notification_groups': ['1.1'],
    });
    AppInfoService.setMockPackageInfo(
      PackageInfo(
        appName: 'Lumen',
        packageName: 'lumen',
        version: '1.8.0',
        buildNumber: '24',
        buildSignature: '',
      ),
    );
  });

  tearDown(() {
    AppInfoService.setMockPackageInfo(null);
    PowerMonitorService().stopPolling();
  });

  testWidgets(
      'SettingsPage renders all modular cards and preserves all settings',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 3000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(
          home: SettingsPage(),
        ),
      ),
    );

    await tester.pump();
    await tester.pumpAndSettle();

    // Verify main card headers exist
    expect(find.text('Оформлення та інтерфейс'), findsOneWidget);
    expect(find.text('Сповіщення'), findsOneWidget);
    expect(find.text('Моніторинг 220 В'), findsOneWidget);
    expect(find.text('Telegram-канал СвітлоБота або власний сенсор'),
        findsOneWidget);
    expect(find.text('Резервне копіювання (Beta)'), findsOneWidget);
    expect(find.text('Журнал та діагностика'), findsOneWidget);

    // Verify "Оформлення та інтерфейс" contents (expanded by default)
    expect(find.text('Темна тема'), findsOneWidget);
    expect(find.text('Стиль оформлення'), findsOneWidget);
    expect(find.text('Анімації'), findsOneWidget);
    expect(find.text('Масштаб'), findsOneWidget);
    expect(find.text('Приховувати версії без змін'), findsOneWidget);

    // Verify "Оповіщення" contents with horizontal sub-cards
    expect(find.text('Черги для сповіщень'), findsOneWidget);
    expect(find.text('До відключення світла'), findsOneWidget);
    expect(find.text('До відновлення світла'), findsOneWidget);

    // Verify chips inside sub-cards
    expect(find.text('1 година'), findsNWidgets(2));
    expect(find.text('30 хвилин'), findsNWidgets(2));
    expect(find.text('5 хвилин'), findsOneWidget);

    // Toggle 5 хвилин chip
    await tester.tap(find.text('5 хвилин'));
    await tester.pumpAndSettle();

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('notify_5m_before_off'), false);

    expect(find.text('Зміна графіка'), findsOneWidget);
    expect(find.text('Графік на завтра'), findsOneWidget);

    // "Моніторинг 220 В" is collapsed by default when disabled
    expect(find.text('Реальний моніторинг'), findsNothing);

    // Tap to expand "Моніторинг 220 В"
    await tester.tap(find.text('Моніторинг 220 В'));
    await tester.pumpAndSettle();

    expect(find.text('Реальний моніторинг'), findsOneWidget);
    // Guide MUST be visible even when power monitoring is disabled!
    expect(find.text('Як налаштувати моніторинг? (Інструкція)'), findsOneWidget);

    // Toggle "Реальний моніторинг" on to verify configuration fields appear
    await tester.tap(find.text('Реальний моніторинг'));
    await tester.pumpAndSettle();

    expect(find.text('URL бази даних Firebase'), findsOneWidget);
    expect(find.text('Зберегти'), findsOneWidget);
    expect(find.text('Telegram (СвітлоБот)'), findsOneWidget);
    expect(find.text('Як налаштувати моніторинг? (Інструкція)'), findsOneWidget);

    // Switch to Telegram (СвітлоБот) and verify its input and SvitloBot attribution
    await tester.tap(find.text('Telegram (СвітлоБот)'));
    await tester.pumpAndSettle();
    expect(find.text('Публічний Telegram-канал'), findsOneWidget);
    expect(find.text('Знайти канал на мапі СвітлоБота'), findsOneWidget);
    expect(find.text('svitlobot.in.ua'), findsOneWidget);

    // Toggle "Реальний моніторинг" off to cancel timers
    await tester.tap(find.text('Реальний моніторинг'));
    await tester.pumpAndSettle();

    // Initially collapsed "Резервне копіювання"
    expect(find.text('Створити резервну копію'), findsNothing);

    // Tap to expand "Резервне копіювання (Beta)"
    await tester.tap(find.text('Резервне копіювання (Beta)'));
    await tester.pumpAndSettle();

    expect(find.text('Створити резервну копію'), findsOneWidget);
    expect(find.text('Відновити з файлу'), findsOneWidget);
    expect(find.text('Експорт історії за період (JSON)'), findsOneWidget);
    expect(find.text('Імпорт історії з JSON'), findsOneWidget);
    expect(find.text('Ручне редагування графіка'), findsOneWidget);

    // Tap to expand "Журнал та діагностика"
    await tester.tap(find.text('Журнал та діагностика'));
    await tester.pumpAndSettle();

    expect(find.text('Переглянути логи'), findsOneWidget);
    expect(find.text('Увімкнути логування'), findsOneWidget);

    // Verify footer
    expect(find.text('Lumen v1.8.0+24'), findsOneWidget);
    expect(find.text('Розробник: @maksim0-debug'), findsOneWidget);
  });

  testWidgets(
      'alwaysShowHouseStatusCard switch defaults to false, warns on enable, and respects confirmation',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 3000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(
          home: SettingsPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final switchFinder =
        find.byKey(const ValueKey('always_show_house_status_card_switch'));
    expect(switchFinder, findsOneWidget);
    expect(tester.widget<SwitchListTile>(switchFinder).value, isFalse);

    // Tapping to enable opens the DTEK unreliability warning dialog.
    await tester.tap(switchFinder);
    await tester.pumpAndSettle();

    expect(find.text('Увага: неточні дані ДТЕК'), findsOneWidget);
    expect(find.textContaining('не можна покладатися'), findsOneWidget);

    // Canceling leaves the switch OFF and does not persist true.
    await tester.tap(find.text('Скасувати'));
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(switchFinder).value, isFalse);
    var prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool(PreferencesHelper.alwaysShowHouseStatusCardKey),
        isNot(true));

    // Tapping again and confirming turns the switch ON and persists true.
    await tester.tap(switchFinder);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Увімкнути все одно'));
    await tester.pumpAndSettle();

    expect(tester.widget<SwitchListTile>(switchFinder).value, isTrue);
    prefs = await SharedPreferences.getInstance();
    expect(
        prefs.getBool(PreferencesHelper.alwaysShowHouseStatusCardKey), isTrue);

    // Turning it back OFF does not require confirmation.
    await tester.tap(switchFinder);
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(switchFinder).value, isFalse);
    expect(
        prefs.getBool(PreferencesHelper.alwaysShowHouseStatusCardKey), isFalse);

    // Enabling complete hide disables the always-show switch.
    await tester.tap(find.text('Приховати картку будинку'));
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(switchFinder).onChanged, isNull);
  });

  testWidgets(
      'all SwitchListTile widgets in SettingsPage share uniform styling',
      (WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 3000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      const ProviderScope(
        child: MaterialApp(
          home: SettingsPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final primary = Theme.of(
      tester.element(find.byType(SettingsPage)),
    ).colorScheme.primary;

    final tiles = tester.widgetList<SwitchListTile>(find.byType(SwitchListTile));
    expect(tiles, isNotEmpty);
    for (final tile in tiles) {
      expect(tile.activeThumbColor, primary);
      final title = tile.title as Text;
      expect(title.style?.fontSize, 14);
      expect(title.style?.fontWeight, FontWeight.w500);
      final subtitle = tile.subtitle as Text;
      expect(subtitle.style?.fontSize, 12);
    }
  });
}
