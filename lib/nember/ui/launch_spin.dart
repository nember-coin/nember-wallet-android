// Copyright (c) 2026 Nember developers
//
// Launch animation for the Nember wallet.
//
// The native launch screen shows the coin in the middle of a charcoal screen.
// This widget takes over from that exact picture: the coin turns once in 3D,
// its fins light up from top to bottom, "Nember Wallet" appears below it and
// then the app fades in. The turn always finishes; if the app is still
// loading, the coin keeps glowing until it is ready. It plays once per app
// process, so returning to a running app shows no animation.

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

const _charcoal = Color(0xFF14161A);
const _snow = Color(0xFFF2EFEA);
const _amber = Color(0xFFF5A524);

/// Size of the coin in logical pixels. It matches the coin on the native
/// launch screen (192dp), so the hand-over is seamless.
const double kNemberLaunchCoinSize = 192;

class NemberLaunchSpin extends StatefulWidget {
  const NemberLaunchSpin({super.key, required this.ready, required this.child});

  /// True once the app has loaded and [child] can be shown.
  final bool ready;

  /// The first real screen of the app. It is only built when the animation
  /// starts to fade out, so it cannot open dialogs over the animation.
  final Widget child;

  /// Lets tests play the animation again.
  @visibleForTesting
  static void resetForTest() => _NemberLaunchSpinState.resetForTest();

  @override
  State<NemberLaunchSpin> createState() => _NemberLaunchSpinState();
}

class _NemberLaunchSpinState extends State<NemberLaunchSpin>
    with TickerProviderStateMixin {
  static const _introDuration = Duration(milliseconds: 1600);

  // Kept for the whole process: the animation never plays twice, and a
  // rebuild of the app in the middle of it carries on where it was.
  static DateTime? _startedAt;
  static bool _finished = false;

  /// Lets tests play the animation again.
  @visibleForTesting
  static void resetForTest() {
    _startedAt = null;
    _finished = false;
  }

  late final AnimationController _intro;
  late final AnimationController _wait;
  late final AnimationController _out;

  @override
  void initState() {
    super.initState();
    _intro = AnimationController(vsync: this, duration: _introDuration)
      ..addStatusListener((_) => _update());
    _wait = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1400),
    );
    _out =
        AnimationController(
          vsync: this,
          duration: const Duration(milliseconds: 400),
        )..addStatusListener((status) {
          if (status == AnimationStatus.completed) {
            _finished = true;
            if (mounted) setState(() {});
          }
        });

    if (!_finished) {
      _startedAt ??= DateTime.now();
      final elapsed = DateTime.now().difference(_startedAt!);
      _intro.forward(
        from: elapsed.inMicroseconds / _introDuration.inMicroseconds,
      );
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Respect the system setting that turns animations off.
    if (!_finished &&
        MediaQuery.maybeDisableAnimationsOf(context) == true &&
        !_intro.isCompleted) {
      _intro.value = 1;
      _update();
    }
  }

  @override
  void didUpdateWidget(NemberLaunchSpin oldWidget) {
    super.didUpdateWidget(oldWidget);
    _update();
  }

  void _update() {
    if (_finished || !_intro.isCompleted) return;
    if (widget.ready) {
      if (_out.isDismissed) {
        _wait.stop();
        _out.forward();
        if (mounted) setState(() {});
      }
    } else if (!_wait.isAnimating) {
      _wait.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _intro.dispose();
    _wait.dispose();
    _out.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_finished) return widget.child;

    return Stack(
      fit: StackFit.expand,
      children: [
        if (!_out.isDismissed)
          widget.child
        else
          const ColoredBox(color: _charcoal),
        IgnorePointer(
          child: FadeTransition(
            opacity: ReverseAnimation(_out),
            // Material gives the name its text style (no debug underline).
            child: Material(
              color: _charcoal,
              child: AnimatedBuilder(
                animation: Listenable.merge([_intro, _wait]),
                builder: (context, _) =>
                    _frame(_intro.value * 1600, _wait.value),
              ),
            ),
          ),
        ),
      ],
    );
  }

  /// One frame of the intro, [ms] milliseconds after it started.
  Widget _frame(double ms, double wait) {
    double part(double from, double length) =>
        ((ms - from) / length).clamp(0.0, 1.0);

    // One full turn around the vertical axis.
    final turn = Curves.easeInOutCubic.transform(part(0, 1100));
    final angle = turn * 2 * math.pi;
    // The back half is drawn unmirrored, so the N never shows reversed.
    final mirror = math.cos(angle) < 0 ? -1.0 : 1.0;

    // Fins: lit at the start (as on the native screen), dimmed while the
    // coin turns, lit again from top to bottom once it faces forward.
    final dim = Curves.easeOut.transform(part(0, 300));
    final ribs = List<double>.generate(
      9,
      (i) =>
          1 -
          0.8 * dim +
          0.8 * Curves.easeOut.transform(part(900 + i * 40.0, 160)),
    );
    final rim =
        1 - 0.55 * dim + 0.55 * Curves.easeOut.transform(part(950, 350));
    final glow = Curves.easeOut.transform(part(1000, 400)) * (0.8 + 0.2 * wait);

    // The coin moves up and the name appears below it.
    final lift = Curves.easeOutCubic.transform(part(1000, 400));
    final name = Curves.easeOutCubic.transform(part(1050, 400));

    return Center(
      child: Transform.translate(
        offset: Offset(0, -28 * lift),
        child: Stack(
          clipBehavior: Clip.none,
          alignment: Alignment.center,
          children: [
            Transform(
              alignment: Alignment.center,
              transform: Matrix4.identity()
                ..setEntry(3, 2, 0.0012)
                ..rotateY(angle)
                ..scaleByDouble(mirror, 1.0, 1.0, 1.0),
              child: CustomPaint(
                size: const Size.square(kNemberLaunchCoinSize),
                painter: NemberCoinPainter(rim: rim, ribs: ribs, glow: glow),
              ),
            ),
            Positioned(
              top: kNemberLaunchCoinSize + 20 + 10 * (1 - name),
              child: Opacity(
                opacity: name,
                child: Text.rich(
                  TextSpan(
                    children: const [
                      TextSpan(text: "Nember "),
                      TextSpan(
                        text: "Wallet",
                        style: TextStyle(color: _amber),
                      ),
                    ],
                    style: GoogleFonts.spaceGrotesk(
                      color: _snow,
                      fontSize: 30,
                      letterSpacing: 1.8,
                      fontWeight: FontWeight.w400,
                    ),
                  ),
                  textDirection: TextDirection.ltr,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Draws the Nember B1 coin (brand/concepts/coin-b1-small.svg) without text.
/// [rim] and [glow] are 0..1, [ribs] holds one 0..1 brightness per fin of
/// the N, top to bottom.
class NemberCoinPainter extends CustomPainter {
  NemberCoinPainter({
    required this.rim,
    required this.ribs,
    required this.glow,
  });

  final double rim;
  final List<double> ribs;
  final double glow;

  static const _ribColors = [
    Color(0xFFF5A524),
    Color(0xFFF79F25),
    Color(0xFFF99826),
    Color(0xFFFA9027),
    Color(0xFFFB8828),
    Color(0xFFFC7F29),
    Color(0xFFFD762A),
    Color(0xFFFE6D29),
    Color(0xFFFF5A1F),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    // The drawing uses the 200 x 200 units of the brand SVG.
    canvas.save();
    canvas.scale(size.width / 200, size.height / 200);
    const c = Offset(100, 100);

    // Face.
    canvas.drawCircle(
      c,
      98,
      Paint()
        ..shader = const RadialGradient(
          center: Alignment(0, -0.16),
          radius: 0.6,
          colors: [Color(0xFF22262D), _charcoal],
        ).createShader(const Rect.fromLTWH(0, 0, 200, 200)),
    );

    // 90 cooling fins around the edge, amber at the top, orange below.
    final fin = Paint()
      ..strokeWidth = 2.4
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i < 90; i++) {
      final a = i / 90 * 2 * math.pi;
      final s = math.sin(a), co = math.cos(a);
      fin.color = Color.lerp(
        const Color(0xFFF5A524),
        const Color(0xFFFF5A1F),
        (1 - co) / 2,
      )!.withValues(alpha: rim.clamp(0.0, 1.0));
      canvas.drawLine(
        Offset(100 + 80 * s, 100 - 80 * co),
        Offset(100 + 95 * s, 100 - 95 * co),
        fin,
      );
    }

    // Inner disc and the ember glow.
    canvas.drawCircle(c, 75, Paint()..color = _charcoal);
    canvas.drawCircle(
      c,
      75,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5
        ..color = const Color(0xFF2A2E35),
    );
    if (glow > 0) {
      canvas.drawCircle(
        c,
        74,
        Paint()
          ..shader = RadialGradient(
            colors: [
              const Color(0xFFFF6A2B).withValues(alpha: 0.38 * glow),
              const Color(0xFFFF6A2B).withValues(alpha: 0.08 * glow),
              const Color(0x00FF6A2B),
            ],
            stops: const [0, 0.55, 1],
          ).createShader(Rect.fromCircle(center: c, radius: 74)),
      );
    }

    // The N: two posts and nine fins.
    canvas.translate(100, 100);
    canvas.scale(1.2222);
    canvas.translate(-50, -50);
    final post = Paint()..color = _snow;
    for (final x in [20.0, 71.0]) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(x, 14, 9, 72),
          const Radius.circular(1.8),
        ),
        post,
      );
    }
    for (var i = 0; i < 9; i++) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(31 + i * 4.3, 14 + i * 6.75, 3, 18),
          const Radius.circular(1),
        ),
        Paint()
          ..color = _ribColors[i].withValues(alpha: ribs[i].clamp(0.0, 1.0)),
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(NemberCoinPainter old) =>
      old.rim != rim || old.glow != glow || old.ribs != ribs;
}
