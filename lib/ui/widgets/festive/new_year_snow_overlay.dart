import 'dart:math';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../../../services/darkness_theme_service.dart';

/// Visual preset for transient celebratory bursts emitted via [NewYearSnowBurstHub].
enum SnowBurstStyle {
  /// Compact radial sparkle burst (garland tap, festive wish shuffle).
  sparkle,

  /// Wide downward fresh-snow flurry (pull-to-refresh shake).
  snowShake,

  /// Celebratory gold & emerald radial firework pop (January 1 greeting).
  firework,
}

/// Payload dispatched through [NewYearSnowBurstHub].
class SnowBurstEvent {
  final Offset? normalizedOrigin;
  final SnowBurstStyle style;
  final bool isFireworkCascade;

  const SnowBurstEvent({
    this.normalizedOrigin,
    this.style = SnowBurstStyle.sparkle,
    this.isFireworkCascade = false,
  });
}

/// Coordinates transient celebratory sparkle bursts (e.g. when tapping the
/// garland, pulling to refresh, or celebrating midnight on Jan 1) without
/// adding any background timers or controllers.
class NewYearSnowBurstHub {
  NewYearSnowBurstHub._();

  static final List<bool Function(SnowBurstEvent event)> _listeners = [];

  static void addListener(bool Function(SnowBurstEvent event) listener) {
    if (!_listeners.contains(listener)) {
      _listeners.add(listener);
    }
  }

  static void removeListener(bool Function(SnowBurstEvent event) listener) {
    _listeners.remove(listener);
  }

  /// Triggers a short burst of sparkles or freshly shaken snow crystals.
  /// [normalizedOrigin] is in `[0..1, 0..1]` viewport coordinates.
  /// Returns `true` if at least one active overlay accepted the burst.
  static bool triggerBurst({
    Offset? normalizedOrigin,
    SnowBurstStyle style = SnowBurstStyle.sparkle,
  }) {
    final event = SnowBurstEvent(
      normalizedOrigin: normalizedOrigin,
      style: style,
    );
    var handled = false;
    for (final listener in List.of(_listeners)) {
      if (listener(event)) {
        handled = true;
      }
    }
    return handled;
  }

  /// Triggers a 2-second celebratory cascade of 4 gold & emerald firework pops
  /// driven strictly by [NewYearSnowOverlay]'s foreground [Ticker] (0 timers).
  /// Returns `true` only if an active, visible overlay accepted the cascade.
  static bool triggerFireworkCascade() {
    const event = SnowBurstEvent(
      style: SnowBurstStyle.firework,
      isFireworkCascade: true,
    );
    var handled = false;
    for (final listener in List.of(_listeners)) {
      if (listener(event)) {
        handled = true;
      }
    }
    return handled;
  }

  /// Atomically triggers the January 1 celebratory firework cascade if due and
  /// persists the season flag ONLY when a visible overlay actually accepted it.
  static Future<bool> triggerFireworkIfDue(
    DarknessThemeService service,
  ) async {
    if (!service.shouldTriggerNewYearFirework) return false;
    if (!triggerFireworkCascade()) return false;
    return service.consumeNewYearFirework();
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
  final List<_ScheduledFireworkBurst> _pendingFireworkBursts = [];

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

  @visibleForTesting
  int get activeSparkCount => _sparks.length;

  @visibleForTesting
  int get pendingFireworkBurstCount => _pendingFireworkBursts.length;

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

  static const List<({double delaySeconds, Offset origin})>
      _fireworkCascadePlan = [
    (delaySeconds: 0.0, origin: Offset(0.28, 0.22)),
    (delaySeconds: 0.55, origin: Offset(0.72, 0.20)),
    (delaySeconds: 1.15, origin: Offset(0.48, 0.16)),
    (delaySeconds: 1.75, origin: Offset(0.62, 0.28)),
  ];

  bool _handleBurst(SnowBurstEvent event) {
    if (!mounted || !_shouldAnimate) return false;
    if (event.isFireworkCascade) {
      return _enqueueFireworkCascade();
    }
    _spawnBurst(
      origin: event.normalizedOrigin ?? const Offset(0.5, 0.12),
      style: event.style,
    );
    return true;
  }

  bool _enqueueFireworkCascade() {
    // Avoid stacking duplicate cascades if triggered twice in quick succession.
    if (_pendingFireworkBursts.isNotEmpty) return false;
    for (final step in _fireworkCascadePlan) {
      if (step.delaySeconds == 0.0) {
        _spawnBurst(origin: step.origin, style: SnowBurstStyle.firework);
      } else {
        _pendingFireworkBursts.add(
          _ScheduledFireworkBurst(
            triggerAtSeconds: _elapsedSeconds + step.delaySeconds,
            origin: step.origin,
          ),
        );
      }
    }
    _frameNotifier.value++;
    return true;
  }

  void _spawnBurst({
    required Offset origin,
    required SnowBurstStyle style,
  }) {
    // Keep spark pool strictly bounded for smooth performance.
    const maxSparks = 96;
    if (_sparks.length > maxSparks - 24) {
      _sparks.removeRange(0, _sparks.length - (maxSparks - 24));
    }

    switch (style) {
      case SnowBurstStyle.sparkle:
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
            color: i % 3 != 0
                ? const Color(0xFFFFD54F)
                : const Color(0xFFB3E5FC),
          ));
        }
        break;
      case SnowBurstStyle.snowShake:
        // Wide downward sprinkle along the top edge like fresh snow shaken loose.
        for (int i = 0; i < 22; i++) {
          final spreadX = (origin.dx + (_rng.nextDouble() - 0.5) * 0.68)
              .clamp(0.06, 0.94);
          final startY =
              (origin.dy + (_rng.nextDouble() - 0.5) * 0.05).clamp(0.03, 0.25);
          _sparks.add(_SparkParticle(
            x: spreadX,
            y: startY,
            vx: (_rng.nextDouble() - 0.5) * 0.14,
            vy: 0.05 + _rng.nextDouble() * 0.16,
            radius: 1.5 + _rng.nextDouble() * 2.3,
            life: 1.0,
            decay: 0.65 + _rng.nextDouble() * 0.45,
            color: i % 5 == 0
                ? const Color(0xFFFFE082)
                : (i.isEven
                    ? const Color(0xFFFFFFFF)
                    : const Color(0xFFB3E5FC)),
          ));
        }
        break;
      case SnowBurstStyle.firework:
        // Festive gold & emerald firework pop with lively radial scatter.
        const fireworkPalette = [
          Color(0xFFFFD54F), // Warm Gold
          Color(0xFF34D058), // Festive Emerald
          Color(0xFFFFE082), // Champagne Gold
          Color(0xFF23B26D), // Pine Emerald
          Color(0xFFFFF8E1), // Starlight Ivory
        ];
        for (int i = 0; i < 22; i++) {
          final angle =
              (i / 22.0) * pi * 2 + (_rng.nextDouble() - 0.5) * 0.22;
          final speed = 0.10 + _rng.nextDouble() * 0.22;
          _sparks.add(_SparkParticle(
            x: origin.dx,
            y: origin.dy,
            vx: cos(angle) * speed,
            vy: sin(angle) * speed - 0.06,
            radius: 1.8 + _rng.nextDouble() * 2.4,
            life: 1.0,
            decay: 0.62 + _rng.nextDouble() * 0.42,
            color: fireworkPalette[i % fireworkPalette.length],
          ));
        }
        break;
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

    if (_pendingFireworkBursts.isNotEmpty) {
      for (int i = _pendingFireworkBursts.length - 1; i >= 0; i--) {
        final burst = _pendingFireworkBursts[i];
        if (_elapsedSeconds >= burst.triggerAtSeconds) {
          _pendingFireworkBursts.removeAt(i);
          _spawnBurst(origin: burst.origin, style: SnowBurstStyle.firework);
        }
      }
    }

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
    _pendingFireworkBursts.clear();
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

class _ScheduledFireworkBurst {
  final double triggerAtSeconds;
  final Offset origin;

  const _ScheduledFireworkBurst({
    required this.triggerAtSeconds,
    required this.origin,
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
  final Color color;

  _SparkParticle({
    required this.x,
    required this.y,
    required this.vx,
    required this.vy,
    required this.radius,
    required this.life,
    required this.decay,
    required this.color,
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
      _dotPaint.color = s.color.withValues(alpha: alpha * 0.9);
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
