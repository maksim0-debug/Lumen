import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../../../services/darkness_theme_service.dart';

/// Coordinates transient celebratory sparkle bursts (e.g. when tapping the
/// garland or rolling a festive wish) without adding any timers or controllers.
class NewYearSnowBurstHub {
  NewYearSnowBurstHub._();

  static final List<void Function(Offset? normalizedOrigin)> _listeners = [];

  static void addListener(void Function(Offset? normalizedOrigin) listener) {
    if (!_listeners.contains(listener)) {
      _listeners.add(listener);
    }
  }

  static void removeListener(void Function(Offset? normalizedOrigin) listener) {
    _listeners.remove(listener);
  }

  /// Triggers a short burst of golden sparkles and snow crystals.
  /// [normalizedOrigin] is in `[0..1, 0..1]` viewport coordinates.
  static void triggerBurst({Offset? normalizedOrigin}) {
    for (final listener in List.of(_listeners)) {
      listener(normalizedOrigin);
    }
  }
}

/// Battery-safe, foreground-only multi-depth snowfall overlay for the
/// Christmas & New Year theme.
///
/// Guarantees zero background CPU/GPU drain:
/// - Uses a single [Ticker] (no background Dart [Timer]s).
/// - Immediately pauses via [WidgetsBindingObserver] on any non-resumed
///   [AppLifecycleState] (`inactive`, `paused`, `hidden`, `detached`).
/// - Stops completely when [animationsEnabled] is false, OS Reduce Motion
///   ([MediaQuery.disableAnimationsOf]) is enabled, or [intensity] is
///   [SnowfallIntensity.off].
/// - Isolated in a single [RepaintBoundary] and wrapped in [IgnorePointer].
class NewYearSnowOverlay extends StatefulWidget {
  final bool animationsEnabled;
  final SnowfallIntensity intensity;

  const NewYearSnowOverlay({
    super.key,
    required this.animationsEnabled,
    required this.intensity,
  });

  @override
  State<NewYearSnowOverlay> createState() => NewYearSnowOverlayState();
}

@visibleForTesting
class NewYearSnowOverlayState extends State<NewYearSnowOverlay>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final Ticker _ticker;
  final ValueNotifier<int> _frameNotifier = ValueNotifier<int>(0);
  final Random _rng = Random(20261225);

  final List<_Snowflake> _flakes = [];
  final List<_SparkParticle> _sparks = [];

  static const Duration _minFrameInterval = Duration(milliseconds: 33);

  bool _isAppResumed = true;
  bool _reduceMotion = false;
  bool _tickerModeEnabled = true;
  Duration _lastSteppedElapsed = Duration.zero;
  double _elapsedSeconds = 0.0;

  @visibleForTesting
  bool get isTickerActive => _ticker.isActive;

  @visibleForTesting
  int get activeFlakeCount => _flakes.length;

  bool get _shouldAnimate =>
      widget.animationsEnabled &&
      widget.intensity != SnowfallIntensity.off &&
      _isAppResumed &&
      !_reduceMotion &&
      _tickerModeEnabled;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    NewYearSnowBurstHub.addListener(_handleBurst);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    _isAppResumed = lifecycle == null || lifecycle == AppLifecycleState.resumed;

    _ticker = createTicker(_onTick);
    _rebuildFlakes();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
    _tickerModeEnabled = TickerMode.valuesOf(context).enabled;
    _syncTickerState();
  }

  @override
  void didUpdateWidget(covariant NewYearSnowOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.intensity != widget.intensity) {
      _rebuildFlakes();
      _frameNotifier.value++;
    }
    if (oldWidget.animationsEnabled != widget.animationsEnabled ||
        oldWidget.intensity != widget.intensity) {
      _syncTickerState();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final resumed = state == AppLifecycleState.resumed;
    if (resumed == _isAppResumed) return;
    _isAppResumed = resumed;
    _syncTickerState();
  }

  void _syncTickerState() {
    if (_shouldAnimate) {
      if (!_ticker.isActive) {
        _lastSteppedElapsed = Duration.zero;
        _ticker.start();
      }
    } else {
      if (_ticker.isActive) {
        _ticker.stop();
        _lastSteppedElapsed = Duration.zero;
      }
    }
  }

  int _targetFlakeCount() {
    switch (widget.intensity) {
      case SnowfallIntensity.off:
        return 0;
      case SnowfallIntensity.gentle:
        return 34;
      case SnowfallIntensity.snowfall:
        return 64;
    }
  }

  void _rebuildFlakes() {
    final target = _targetFlakeCount();
    _flakes.clear();
    if (target == 0) return;

    for (int i = 0; i < target; i++) {
      // Distribute across 3 parallax depth layers: 0 = far, 1 = mid, 2 = near.
      final layer = i % 7 == 0 ? 2 : (i % 3 == 0 ? 1 : 0);
      final isCrystal = layer == 2 && i % 2 == 0;
      final baseRadius = switch (layer) {
        0 => 1.0 + _rng.nextDouble() * 1.1,
        1 => 1.9 + _rng.nextDouble() * 1.3,
        _ => 3.0 + _rng.nextDouble() * 1.8,
      };
      final fallSpeed = switch (layer) {
        0 => 0.028 + _rng.nextDouble() * 0.020,
        1 => 0.052 + _rng.nextDouble() * 0.032,
        _ => 0.082 + _rng.nextDouble() * 0.042,
      };
      final opacity = switch (layer) {
        0 => 0.22 + _rng.nextDouble() * 0.18,
        1 => 0.38 + _rng.nextDouble() * 0.24,
        _ => 0.50 + _rng.nextDouble() * 0.28,
      };

      _flakes.add(_Snowflake(
        x: _rng.nextDouble(),
        y: _rng.nextDouble(),
        radius: baseRadius,
        fallSpeed: fallSpeed,
        swayAmplitude: 0.008 + _rng.nextDouble() * 0.022,
        swayFrequency: 0.6 + _rng.nextDouble() * 1.1,
        phase: _rng.nextDouble() * pi * 2,
        opacity: opacity,
        isCrystal: isCrystal,
        rotation: _rng.nextDouble() * pi,
        rotationSpeed: (_rng.nextDouble() - 0.5) * 1.1,
        warmTint: layer == 2 && i % 4 == 0,
      ));
    }
  }

  void _handleBurst(Offset? normalizedOrigin) {
    if (!mounted || !_shouldAnimate) return;
    final origin = normalizedOrigin ?? const Offset(0.5, 0.12);
    // Keep spark pool strictly bounded for smooth performance.
    if (_sparks.length > 48) {
      _sparks.removeRange(0, _sparks.length - 30);
    }
    for (int i = 0; i < 16; i++) {
      final angle = _rng.nextDouble() * pi * 2;
      final speed = 0.08 + _rng.nextDouble() * 0.18;
      _sparks.add(_SparkParticle(
        x: origin.dx,
        y: origin.dy,
        vx: cos(angle) * speed,
        vy: sin(angle) * speed - 0.05,
        radius: 1.6 + _rng.nextDouble() * 2.2,
        life: 1.0,
        decay: 0.75 + _rng.nextDouble() * 0.55,
        isGold: i % 3 != 0,
      ));
    }
  }

  void _onTick(Duration elapsed) {
    if (!mounted || !_shouldAnimate) {
      _ticker.stop();
      return;
    }

    // Throttle snow updates to ~30 FPS to cut GPU overdraw on 60/120/144Hz screens.
    final deltaDuration = _lastSteppedElapsed == Duration.zero
        ? _minFrameInterval
        : elapsed - _lastSteppedElapsed;
    if (_lastSteppedElapsed != Duration.zero &&
        deltaDuration < _minFrameInterval) {
      return;
    }
    _lastSteppedElapsed = elapsed;

    // Clamp delta to prevent jumps after minor frame hiccups.
    final dt = (deltaDuration.inMicroseconds / 1000000.0).clamp(0.001, 0.08);
    _elapsedSeconds += dt;

    for (int i = 0; i < _flakes.length; i++) {
      final f = _flakes[i];
      f.y += f.fallSpeed * dt;
      f.x += sin(_elapsedSeconds * f.swayFrequency + f.phase) *
          f.swayAmplitude *
          dt;
      if (f.isCrystal) {
        f.rotation += f.rotationSpeed * dt;
      }

      if (f.y > 1.04) {
        f.y = -0.04;
        f.x = _rng.nextDouble();
      }
      if (f.x < -0.04) {
        f.x = 1.04;
      } else if (f.x > 1.04) {
        f.x = -0.04;
      }
    }

    for (int i = _sparks.length - 1; i >= 0; i--) {
      final s = _sparks[i];
      s.x += s.vx * dt;
      s.y += s.vy * dt;
      s.vy += 0.22 * dt; // Gentle gravity
      s.life -= s.decay * dt;
      if (s.life <= 0) {
        _sparks.removeAt(i);
      }
    }

    _frameNotifier.value++;
  }

  @override
  void dispose() {
    NewYearSnowBurstHub.removeListener(_handleBurst);
    WidgetsBinding.instance.removeObserver(this);
    _ticker.dispose();
    _frameNotifier.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Do not render frozen white dots over the UI when animations are disabled
    // or OS Reduce Motion is enabled.
    if (!widget.animationsEnabled ||
        _reduceMotion ||
        widget.intensity == SnowfallIntensity.off) {
      return const SizedBox.shrink();
    }

    return IgnorePointer(
      child: Stack(
        children: [
          // Static frosted winter moonlight haze (rendered once, zero shader churn).
          const Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: 72,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Color(0x1880D8FF),
                    Color(0x0080D8FF),
                  ],
                ),
              ),
            ),
          ),
          Positioned.fill(
            child: RepaintBoundary(
              child: CustomPaint(
                painter: _SnowfallPainter(
                  flakes: _flakes,
                  sparks: _sparks,
                  repaint: _frameNotifier,
                ),
                size: Size.infinite,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Snowflake {
  double x;
  double y;
  final double radius;
  final double fallSpeed;
  final double swayAmplitude;
  final double swayFrequency;
  final double phase;
  final double opacity;
  final bool isCrystal;
  double rotation;
  final double rotationSpeed;
  final bool warmTint;

  _Snowflake({
    required this.x,
    required this.y,
    required this.radius,
    required this.fallSpeed,
    required this.swayAmplitude,
    required this.swayFrequency,
    required this.phase,
    required this.opacity,
    required this.isCrystal,
    required this.rotation,
    required this.rotationSpeed,
    required this.warmTint,
  });
}

class _SparkParticle {
  double x;
  double y;
  double vx;
  double vy;
  final double radius;
  double life;
  final double decay;
  final bool isGold;

  _SparkParticle({
    required this.x,
    required this.y,
    required this.vx,
    required this.vy,
    required this.radius,
    required this.life,
    required this.decay,
    required this.isGold,
  });
}

class _SnowfallPainter extends CustomPainter {
  final List<_Snowflake> flakes;
  final List<_SparkParticle> sparks;

  // Pre-allocated Paints to avoid per-frame GC churn.
  final Paint _dotPaint = Paint()..style = PaintingStyle.fill;
  final Paint _crystalPaint = Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = 0.9
    ..strokeCap = StrokeCap.round;

  _SnowfallPainter({
    required this.flakes,
    required this.sparks,
    required Listenable repaint,
  }) : super(repaint: repaint);

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 0 || size.height <= 0) return;

    // Snowflakes
    for (int i = 0; i < flakes.length; i++) {
      final f = flakes[i];
      final cx = f.x * size.width;
      final cy = f.y * size.height;
      final baseColor =
          f.warmTint ? const Color(0xFFFFF3C4) : const Color(0xFFEAF6FF);

      if (f.isCrystal) {
        _crystalPaint.color = baseColor.withValues(alpha: f.opacity);
        _drawCrystal(canvas, cx, cy, f.radius * 1.35, f.rotation);
      } else {
        _dotPaint.color = baseColor.withValues(alpha: f.opacity);
        canvas.drawCircle(Offset(cx, cy), f.radius, _dotPaint);
      }
    }

    // Transient celebration sparkles
    for (int i = 0; i < sparks.length; i++) {
      final s = sparks[i];
      final alpha = s.life.clamp(0.0, 1.0);
      final color = s.isGold
          ? const Color(0xFFFFD54F).withValues(alpha: alpha * 0.9)
          : const Color(0xFFB3E5FC).withValues(alpha: alpha * 0.85);
      _dotPaint.color = color;
      canvas.drawCircle(
        Offset(s.x * size.width, s.y * size.height),
        s.radius * (0.4 + 0.6 * alpha),
        _dotPaint,
      );
    }
  }

  void _drawCrystal(
      Canvas canvas, double cx, double cy, double r, double angle) {
    // 3 intersecting axes = delicate 6-pointed snowflake.
    for (int arm = 0; arm < 3; arm++) {
      final a = angle + arm * (pi / 3);
      final dx = cos(a) * r;
      final dy = sin(a) * r;
      canvas.drawLine(
        Offset(cx - dx, cy - dy),
        Offset(cx + dx, cy + dy),
        _crystalPaint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _SnowfallPainter oldDelegate) =>
      oldDelegate.flakes != flakes || oldDelegate.sparks != sparks;
}
