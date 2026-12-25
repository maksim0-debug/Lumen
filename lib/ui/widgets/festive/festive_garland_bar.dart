import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../services/darkness_theme_service.dart';
import 'new_year_snow_overlay.dart';

/// Interactive glowing multicolor Christmas garland draped below the AppBar.
///
/// Modes:
/// - [FestiveGarlandMode.wave]: vivid multicolor running light wave.
/// - [FestiveGarlandMode.twinkle]: classic alternating multicolor twinkle.
/// - [FestiveGarlandMode.frost]: icy winter & aurora shimmer.
/// - [FestiveGarlandMode.steady]: static multicolor glow (0 FPS).
///
/// Strictly battery-safe: pauses its [AnimationController] immediately when
/// the app leaves [AppLifecycleState.resumed] or when animations are disabled.
class FestiveGarlandBar extends StatefulWidget {
  final VoidCallback? onModeChanged;

  const FestiveGarlandBar({
    super.key,
    this.onModeChanged,
  });

  static String modeLabel(FestiveGarlandMode mode) {
    switch (mode) {
      case FestiveGarlandMode.wave:
        return 'Святкова хвиля';
      case FestiveGarlandMode.twinkle:
        return 'Мерехтіння';
      case FestiveGarlandMode.frost:
        return 'Морозне сяйво';
      case FestiveGarlandMode.steady:
        return 'Спокійне світло';
    }
  }

  @override
  State<FestiveGarlandBar> createState() => _FestiveGarlandBarState();
}

class _FestiveGarlandBarState extends State<FestiveGarlandBar>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final AnimationController _controller;
  final ValueNotifier<int> _configNotifier = ValueNotifier<int>(0);
  late final Listenable _repaintListenable;
  late final _GarlandPainter _painter;
  bool _isAppResumed = true;
  bool _reduceMotion = false;

  DarknessThemeService get _themeService => DarknessThemeService();

  bool get _shouldAnimate {
    final mode = _themeService.garlandMode;
    return _themeService.areAnimationsEnabled &&
        mode != FestiveGarlandMode.steady &&
        _isAppResumed &&
        !_reduceMotion;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _isAppResumed = lifecycle == null || lifecycle == AppLifecycleState.resumed;

    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 2800),
    );
    _repaintListenable = Listenable.merge([_controller, _configNotifier]);
    _painter = _GarlandPainter(
      animation: _controller,
      repaint: _repaintListenable,
      modeProvider: () => _themeService.garlandMode,
      isAnimatedProvider: () => _shouldAnimate,
    );
    _themeService.addStageListener(_onThemeUpdated);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    _syncController();
  }

  void _onThemeUpdated(DarknessStage _) {
    if (!mounted) return;
    _syncController();
    _configNotifier.value++;
    setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final resumed = state == AppLifecycleState.resumed;
    if (resumed == _isAppResumed) return;
    _isAppResumed = resumed;
    _syncController();
  }

  void _syncController() {
    if (_shouldAnimate) {
      if (!_controller.isAnimating) {
        _controller.repeat();
      }
    } else {
      if (_controller.isAnimating) {
        _controller.stop();
      }
    }
  }

  Future<void> _handleTap(TapUpDetails details) async {
    HapticFeedback.selectionClick();
    final nextMode = await _themeService.cycleGarlandMode();
    if (!mounted) return;

    // Emit a cheerful sparkle burst right at the tapped garland position.
    final size = MediaQuery.sizeOf(context);
    if (size.width > 0 && size.height > 0) {
      NewYearSnowBurstHub.triggerBurst(
        normalizedOrigin: Offset(
          (details.globalPosition.dx / size.width).clamp(0.05, 0.95),
          (details.globalPosition.dy / size.height).clamp(0.04, 0.4),
        ),
      );
    }

    _syncController();
    widget.onModeChanged?.call();

    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger != null) {
      messenger.hideCurrentSnackBar();
      messenger.showSnackBar(
        SnackBar(
          content: Text('✨ Гірлянда: ${FestiveGarlandBar.modeLabel(nextMode)}'),
          duration: const Duration(milliseconds: 1400),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  @override
  void dispose() {
    _themeService.removeStageListener(_onThemeUpdated);
    WidgetsBinding.instance.removeObserver(this);
    _controller.dispose();
    _configNotifier.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final mode = _themeService.garlandMode;

    return Tooltip(
      message:
          'Гірлянда (${FestiveGarlandBar.modeLabel(mode)}) · Натисніть, щоб змінити режим',
      child: GestureDetector(
        key: const ValueKey('festive_garland_bar'),
        behavior: HitTestBehavior.opaque,
        onTapUp: _handleTap,
        child: RepaintBoundary(
          child: SizedBox(
            height: 24,
            width: double.infinity,
            child: CustomPaint(
              painter: _painter,
            ),
          ),
        ),
      ),
    );
  }
}

class _GarlandPainter extends CustomPainter {
  final Animation<double> animation;
  final FestiveGarlandMode Function() modeProvider;
  final bool Function() isAnimatedProvider;

  static const List<Color> _multicolorPalette = [
    Color(0xFFFFD54F), // Warm Gold
    Color(0xFFFF5252), // Ruby Red
    Color(0xFF34D058), // Festive Emerald
    Color(0xFF40C4FF), // Ice Cyan
    Color(0xFFFF79B0), // Festive Berry Pink
    Color(0xFFFFAB40), // Warm Tangerine
  ];

  static const List<Color> _frostPalette = [
    Color(0xFF80D8FF), // Ice Cyan
    Color(0xFFE1F5FE), // Snow White
    Color(0xFFB388FF), // Aurora Violet
    Color(0xFF4FC3F7), // Crystal Blue
  ];

  final Paint _wirePaint = Paint()
    ..color = const Color(0xFF234239)
    ..strokeWidth = 1.4
    ..style = PaintingStyle.stroke;

  final Paint _socketPaint = Paint()
    ..color = const Color(0xFF2E5246)
    ..style = PaintingStyle.fill;

  final Paint _bulbPaint = Paint()..style = PaintingStyle.fill;
  final Paint _glowPaint = Paint()..style = PaintingStyle.fill;

  // Cached static wire geometry per viewport width (zero Path churn per frame).
  double _cachedWidth = -1;
  int _cachedBulbCount = 0;
  Path? _cachedWirePath;

  _GarlandPainter({
    required this.animation,
    required Listenable repaint,
    required this.modeProvider,
    required this.isAnimatedProvider,
  }) : super(repaint: repaint);

  void _ensureWireGeometry(double width) {
    if (_cachedWidth == width && _cachedWirePath != null) return;
    _cachedWidth = width;
    _cachedBulbCount = (width / 34).round().clamp(7, 26);
    final step = width / _cachedBulbCount;
    final path = Path()..moveTo(0, 3);
    for (int i = 0; i < _cachedBulbCount; i++) {
      final x0 = i * step;
      final x1 = (i + 1) * step;
      final midX = (x0 + x1) * 0.5;
      path.quadraticBezierTo(midX, 11.5, x1, 3);
    }
    _cachedWirePath = path;
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;

    _ensureWireGeometry(size.width);
    final bulbCount = _cachedBulbCount;
    final step = size.width / bulbCount;
    final mode = modeProvider();
    final phase = isAnimatedProvider() ? animation.value : 0.25;

    canvas.drawPath(_cachedWirePath!, _wirePaint);

    final palette =
        mode == FestiveGarlandMode.frost ? _frostPalette : _multicolorPalette;

    for (int i = 0; i < bulbCount; i++) {
      final cx = (i + 0.5) * step;
      const wireY = 7.4;
      final bulbCenter = Offset(cx, wireY + 5.2);

      // Compute bulb intensity according to the active garland mode.
      final double brightness;
      switch (mode) {
        case FestiveGarlandMode.steady:
          brightness = 0.94;
          break;
        case FestiveGarlandMode.wave:
          // Crisp traveling wave sweeping continuously from left to right.
          final raw = 0.5 + 0.5 * sin((phase * 2 * pi) - i * 0.72);
          brightness = 0.18 + 0.82 * (raw * raw);
          break;
        case FestiveGarlandMode.twinkle:
          // Classic alternating odd/even fairy-light cross-fade + organic shimmer.
          final alt =
              0.5 + 0.5 * sin((phase * 4 * pi) + (i.isEven ? 0.0 : pi));
          final shimmer = 0.86 + 0.14 * sin((phase * 2 * pi) + i * 1.9);
          brightness = (0.16 + 0.84 * alt) * shimmer;
          break;
        case FestiveGarlandMode.frost:
          // Smooth northern-lights frost shimmer.
          final aurora = 0.5 + 0.5 * sin((phase * 2 * pi) + i * 0.55);
          brightness = 0.34 + 0.66 * aurora;
          break;
      }

      final color = palette[i % palette.length];

      // Soft outer glow halo (cheap translucent circles — zero blur shader cost).
      _glowPaint.color = color.withValues(alpha: 0.28 * brightness);
      canvas.drawCircle(bulbCenter, 8.6, _glowPaint);
      _glowPaint.color = color.withValues(alpha: 0.46 * brightness);
      canvas.drawCircle(bulbCenter, 5.4, _glowPaint);

      // Tiny bulb socket
      canvas.drawRect(
        Rect.fromCenter(
          center: Offset(cx, wireY + 1.4),
          width: 3.4,
          height: 2.8,
        ),
        _socketPaint,
      );

      // Bulb glass body
      _bulbPaint.color = Color.lerp(
        color.withValues(alpha: 0.32),
        color,
        brightness,
      )!;
      canvas.drawOval(
        Rect.fromCenter(center: bulbCenter, width: 5.2, height: 7.0),
        _bulbPaint,
      );

      // Bright filament specular dot
      _bulbPaint.color = Colors.white.withValues(alpha: 0.85 * brightness);
      canvas.drawCircle(
        Offset(cx - 0.8, wireY + 4.2),
        1.2,
        _bulbPaint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _GarlandPainter old) => false;
}
