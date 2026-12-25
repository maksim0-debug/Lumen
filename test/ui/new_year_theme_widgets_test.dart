import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:lumen/models/schedule_status.dart';
import 'package:lumen/services/app_info_service.dart';
import 'package:lumen/services/darkness_theme_service.dart';
import 'package:lumen/services/power_monitor_service.dart';
import 'package:lumen/ui/settings_page.dart';
import 'package:lumen/ui/widgets/festive/festive_decorations.dart';
import 'package:lumen/ui/widgets/festive/festive_garland_bar.dart';
import 'package:lumen/ui/widgets/festive/new_year_snow_overlay.dart';
import 'package:lumen/ui/widgets/home/countdown_card.dart';
import 'package:lumen/ui/widgets/home/darkness_stage_banner.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    DarknessThemeService().resetForTesting();
    AppInfoService.setMockPackageInfo(
      PackageInfo(
        appName: 'Lumen',
        packageName: 'lumen',
        version: '1.7.2',
        buildNumber: '23',
        buildSignature: '',
      ),
    );
  });

  tearDown(() {
    DarknessThemeService().resetForTesting();
    AppInfoService.setMockPackageInfo(null);
    PowerMonitorService().stopPolling();
  });

  group('NewYearSnowOverlay battery & lifecycle safety', () {
    testWidgets('stops ticker immediately when app is backgrounded and resumes cleanly',
        (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: Stack(
              children: [
                Center(child: Text('Schedule')),
                Positioned.fill(
                  child: NewYearSnowOverlay(
                    animationsEnabled: true,
                    intensity: SnowfallIntensity.gentle,
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      final state = tester.state<NewYearSnowOverlayState>(
        find.byType(NewYearSnowOverlay),
      );
      expect(state.isTickerActive, isTrue);
      expect(state.activeFlakeCount, greaterThan(0));

      // Simulate app going to background (paused / hidden / inactive)
      for (final bgState in [
        AppLifecycleState.inactive,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(bgState);
        await tester.pump();
        expect(state.isTickerActive, isFalse,
            reason: 'Ticker must stop on $bgState for zero background drain');
      }

      // Return to foreground
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(state.isTickerActive, isTrue);

      // Advance a few frames and ensure zero exceptions
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.takeException(), isNull);
    });

    testWidgets('keeps ticker stopped when animations or snowfall are disabled or OS reduce-motion is on',
        (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: NewYearSnowOverlay(
              animationsEnabled: false,
              intensity: SnowfallIntensity.snowfall,
            ),
          ),
        ),
      );
      var state = tester.state<NewYearSnowOverlayState>(
        find.byType(NewYearSnowOverlay),
      );
      expect(state.isTickerActive, isFalse);

      // SnowfallIntensity.off
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: NewYearSnowOverlay(
              animationsEnabled: true,
              intensity: SnowfallIntensity.off,
            ),
          ),
        ),
      );
      state = tester.state<NewYearSnowOverlayState>(
        find.byType(NewYearSnowOverlay),
      );
      expect(state.isTickerActive, isFalse);
      expect(state.activeFlakeCount, 0);

      // OS reduce motion (disableAnimations: true)
      await tester.pumpWidget(
        const MediaQuery(
          data: MediaQueryData(disableAnimations: true),
          child: MaterialApp(
            home: Scaffold(
              body: NewYearSnowOverlay(
                animationsEnabled: true,
                intensity: SnowfallIntensity.gentle,
              ),
            ),
          ),
        ),
      );
      state = tester.state<NewYearSnowOverlayState>(
        find.byType(NewYearSnowOverlay),
      );
      expect(state.isTickerActive, isFalse);
      expect(
        find.descendant(
          of: find.byType(NewYearSnowOverlay),
          matching: find.byType(CustomPaint),
        ),
        findsNothing,
        reason: 'Frozen snowflakes must not cover UI when animations are off',
      );
    });

    testWidgets(
        'constant Stack in MaterialApp.builder preserves open routes and home state when toggling snow',
        (tester) async {
      int homeInits = 0;
      int homeDisposes = 0;
      bool showSnow = false;
      late StateSetter updateApp;

      await tester.pumpWidget(
        StatefulBuilder(
          builder: (context, setState) {
            updateApp = setState;
            return MaterialApp(
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context),
                child: Stack(
                  children: [
                    child!,
                    if (showSnow)
                      const Positioned.fill(
                        child: NewYearSnowOverlay(
                          animationsEnabled: true,
                          intensity: SnowfallIntensity.gentle,
                        ),
                      ),
                  ],
                ),
              ),
              home: _LifecycleProbeScreen(
                onInit: () => homeInits++,
                onDispose: () => homeDisposes++,
              ),
            );
          },
        ),
      );

      await tester.tap(find.text('Open Child Route'));
      await tester.pumpAndSettle();
      expect(find.text('Child Route Open'), findsOneWidget);

      updateApp(() => showSnow = true);
      await tester.pump();
      expect(homeInits, 1);
      expect(homeDisposes, 0);
      expect(find.text('Child Route Open'), findsOneWidget);

      updateApp(() => showSnow = false);
      await tester.pump();
      expect(homeInits, 1);
      expect(homeDisposes, 0);
      expect(find.text('Child Route Open'), findsOneWidget);
    });

    testWidgets(
        'pull-to-refresh snowShake burst and Jan 1 4-burst firework cascade run strictly on Ticker',
        (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: NewYearSnowOverlay(
              animationsEnabled: true,
              intensity: SnowfallIntensity.gentle,
            ),
          ),
        ),
      );

      final state = tester.state<NewYearSnowOverlayState>(
        find.byType(NewYearSnowOverlay),
      );
      expect(state.activeSparkCount, 0);

      // Pull-to-refresh snow shake emits top flurry particles immediately
      NewYearSnowBurstHub.triggerBurst(
        normalizedOrigin: const Offset(0.5, 0.12),
        style: SnowBurstStyle.snowShake,
      );
      expect(state.activeSparkCount, greaterThan(0));
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.takeException(), isNull);

      // Jan 1 firework cascade pops burst 1 immediately and schedules 3 more over ~1.75s
      NewYearSnowBurstHub.triggerFireworkCascade();
      expect(state.pendingFireworkBurstCount, 3);
      expect(state.activeSparkCount, greaterThan(15));

      // Duplicate call while cascade is in progress is ignored
      NewYearSnowBurstHub.triggerFireworkCascade();
      expect(state.pendingFireworkBurstCount, 3);

      // Step through ~2 seconds of frames in 50ms increments so Ticker fires all 3 queued pops
      for (int i = 0; i < 42; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(state.pendingFireworkBurstCount, 0);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
        'Jan 1 firework flag is NOT consumed while hidden in tray or under Reduce Motion, and fires once resumed',
        (tester) async {
      final service = DarknessThemeService();
      service.setNowProviderForTesting(() => DateTime(2027, 1, 1, 0, 0));
      await service.init();
      expect(service.shouldTriggerNewYearFirework, isTrue);

      // No overlay mounted yet -> must NOT consume the season flag
      expect(await NewYearSnowBurstHub.triggerFireworkIfDue(service), isFalse);
      expect(service.shouldTriggerNewYearFirework, isTrue);

      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: NewYearSnowOverlay(
              animationsEnabled: true,
              intensity: SnowfallIntensity.gentle,
            ),
          ),
        ),
      );

      // App hidden in Windows tray / background -> must NOT burn the flag
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await tester.pump();
      expect(await NewYearSnowBurstHub.triggerFireworkIfDue(service), isFalse);
      expect(service.shouldTriggerNewYearFirework, isTrue);

      // User restores window -> cascade plays and consumes season flag once
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(await NewYearSnowBurstHub.triggerFireworkIfDue(service), isTrue);
      expect(service.shouldTriggerNewYearFirework, isFalse);

      final state = tester.state<NewYearSnowOverlayState>(
        find.byType(NewYearSnowOverlay),
      );
      expect(state.pendingFireworkBurstCount, 3);
      expect(state.activeSparkCount, greaterThan(0));
    });
  });

  group('Festive frost corners & starry AppBar background', () {
    testWidgets('CountdownCard shows frost corners only during New Year theme',
        (tester) async {
      final schedule = FullSchedule(
        today: DailySchedule(
          List.generate(24, (h) => h.isEven ? LightStatus.on : LightStatus.off),
        ),
        tomorrow: DailySchedule(List.filled(24, LightStatus.on)),
        lastUpdatedSource: '25.12.2026 09:00',
      );

      final service = DarknessThemeService();
      service.setNowProviderForTesting(() => DateTime(2026, 12, 25, 10, 0));
      await service.init();

      await tester.pumpWidget(
        MaterialApp(
          theme: service.getThemeForStage(DarknessStage.newYear),
          home: Scaffold(
            body: CountdownCard(fullSchedule: schedule),
          ),
        ),
      );
      expect(find.byKey(const ValueKey('countdown_frost_corners')), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Disable New Year theme -> frost corners disappear
      await service.dismissNewYearEvent();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CountdownCard(fullSchedule: schedule),
          ),
        ),
      );
      expect(find.byKey(const ValueKey('countdown_frost_corners')), findsNothing);
    });

    testWidgets('FestiveAppBarStarryBackground renders cleanly across phone and desktop sizes',
        (tester) async {
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      for (final size in [
        const Size(320, 640),
        const Size(375, 812),
        const Size(1280, 720),
      ]) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;

        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              appBar: AppBar(
                title: const Text('Черга 2.1'),
                flexibleSpace: const FestiveAppBarStarryBackground(),
              ),
              body: const SizedBox.shrink(),
            ),
          ),
        );
        await tester.pump();
        expect(find.byKey(const ValueKey('festive_appbar_starry_bg')), findsOneWidget);
        expect(tester.takeException(), isNull, reason: 'No overflow on $size');
      }
    });
  });

  group('FestiveGarlandBar & DarknessStageBanner interaction', () {
    testWidgets('tapping garland cycles lighting mode and renders cleanly across sizes',
        (tester) async {
      final service = DarknessThemeService();
      service.setNowProviderForTesting(() => DateTime(2026, 12, 25, 19, 0));
      await service.init();
      await service.setAnimationsEnabled(false);

      for (final size in [
        const Size(320, 640),
        const Size(375, 812),
        const Size(900, 430),
      ]) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;

        await tester.pumpWidget(
          MaterialApp(
            theme: service.getThemeForStage(DarknessStage.newYear),
            home: const Scaffold(
              body: Column(
                children: [
                  FestiveGarlandBar(),
                  DarknessStageBanner(),
                ],
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull,
            reason: 'No layout overflow on $size');
      }
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();

      expect(service.garlandMode, FestiveGarlandMode.wave);
      await tester.tap(find.byKey(const ValueKey('festive_garland_bar')));
      await tester.pump();
      expect(service.garlandMode, FestiveGarlandMode.twinkle);
    });

    testWidgets(
        'event sheet allows hiding festive banner card while keeping theme active',
        (tester) async {
      final service = DarknessThemeService();
      service.setNowProviderForTesting(() => DateTime(2026, 12, 25, 11, 0));
      await service.init();
      await service.setAnimationsEnabled(false);

      await tester.pumpWidget(
        MaterialApp(
          theme: service.getThemeForStage(DarknessStage.newYear),
          home: StatefulBuilder(
            builder: (context, setState) => Scaffold(
              body: Center(
                child: DarknessStageBanner(
                  darknessService: service,
                  onThemeChanged: () => setState(() {}),
                ),
              ),
            ),
          ),
        ),
      );

      expect(find.byKey(const ValueKey('new_year_stage_banner')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('new_year_stage_banner')));
      await tester.pumpAndSettle();

      await tester.ensureVisible(
        find.byKey(const ValueKey('toggle_hide_new_year_banner_button')),
      );
      await tester.tap(
        find.byKey(const ValueKey('toggle_hide_new_year_banner_button')),
      );
      await tester.pumpAndSettle();

      expect(service.hideNewYearBanner, isTrue);
      expect(service.isNewYearThemeActive, isTrue);
      expect(find.byKey(const ValueKey('new_year_stage_banner')), findsNothing);
      expect(find.text('Повернути'), findsOneWidget);

      // Tapping Undo restores the banner immediately
      await tester.tap(find.text('Повернути'));
      await tester.pumpAndSettle();
      expect(service.hideNewYearBanner, isFalse);
      expect(find.byKey(const ValueKey('new_year_stage_banner')), findsOneWidget);
    });

    testWidgets('tapping New Year banner opens event sheet with wish shuffle, controls, and one-tap dismiss',
        (tester) async {
      final service = DarknessThemeService();
      service.setNowProviderForTesting(() => DateTime(2026, 12, 25, 11, 0));
      await service.init();
      await service.setAnimationsEnabled(false);

      var themeChangedCalls = 0;

      await tester.pumpWidget(
        MaterialApp(
          theme: service.getThemeForStage(DarknessStage.newYear),
          home: Scaffold(
            body: Center(
              child: DarknessStageBanner(
                darknessService: service,
                onThemeChanged: () => themeChangedCalls++,
              ),
            ),
          ),
        ),
      );

      expect(find.text('🎄 З Різдвом!'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('new_year_stage_banner')));
      await tester.pumpAndSettle();

      // Sheet opens with festive wish, frost corners, and controls
      expect(find.text('Святкове побажання світла'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('new_year_sheet_frost_corners')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('new_year_wish_frost_corners')),
        findsOneWidget,
      );
      final initialWish = tester
          .widget<Text>(find.byKey(const ValueKey('festive_wish_text')))
          .data;

      await tester.tap(find.byKey(const ValueKey('festive_next_wish_button')));
      await tester.pump();
      final nextWish = tester
          .widget<Text>(find.byKey(const ValueKey('festive_wish_text')))
          .data;
      expect(nextWish, isNot(equals(initialWish)));

      // Switch snowfall intensity to off
      await tester.tap(find.byKey(const ValueKey('snow_intensity_off')));
      await tester.pump();
      expect(service.snowfallIntensity, SnowfallIntensity.off);

      // One-tap dismiss disables the seasonal event
      await tester.ensureVisible(
        find.byKey(const ValueKey('dismiss_new_year_event_button')),
      );
      await tester.tap(
        find.byKey(const ValueKey('dismiss_new_year_event_button')),
      );
      await tester.pumpAndSettle();

      expect(service.isEnabled, isFalse);
      expect(service.isNewYearAutoActive, isFalse);
      expect(themeChangedCalls, greaterThan(0));
    });
  });

  group('SettingsPage seasonal New Year option', () {
    testWidgets('shows New Year option and customize tile during Dec 25 – Jan 2',
        (tester) async {
      tester.view.physicalSize = const Size(1200, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final service = DarknessThemeService();
      service.setNowProviderForTesting(() => DateTime(2026, 12, 25, 10, 0));
      await service.init();

      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            theme: service.getThemeForCurrentStage(),
            home: const SettingsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('🎄 Новий рік'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('settings_new_year_customize_tile')),
        findsOneWidget,
      );
      expect(find.textContaining('25 груд. – 2 січ.'), findsOneWidget);
    });

    testWidgets('hides New Year customize tile outside Dec 25 – Jan 2',
        (tester) async {
      tester.view.physicalSize = const Size(1200, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final service = DarknessThemeService();
      service.setNowProviderForTesting(() => DateTime(2027, 1, 5, 10, 0));
      await service.init();

      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(
            home: SettingsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('settings_new_year_customize_tile')),
        findsNothing,
      );
      expect(find.text('🎄 Новий рік'), findsNothing);
    });
  });
}

class _LifecycleProbeScreen extends StatefulWidget {
  final VoidCallback onInit;
  final VoidCallback onDispose;

  const _LifecycleProbeScreen({
    required this.onInit,
    required this.onDispose,
  });

  @override
  State<_LifecycleProbeScreen> createState() => _LifecycleProbeScreenState();
}

class _LifecycleProbeScreenState extends State<_LifecycleProbeScreen> {
  @override
  void initState() {
    super.initState();
    widget.onInit();
  }

  @override
  void dispose() {
    widget.onDispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Center(
          child: TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => const Scaffold(
                  body: Center(child: Text('Child Route Open')),
                ),
              ),
            ),
            child: const Text('Open Child Route'),
          ),
        ),
      );
}
