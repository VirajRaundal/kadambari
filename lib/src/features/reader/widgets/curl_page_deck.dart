import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:vellum/src/core/theme/reader_theme.dart';

/// Interactive Kindle-style book page-curl deck layered cleanly on top of a
/// standard [PageView] physics/controller surface.
///
/// The next page lies flat and stationary underneath while the active page peels
/// away along a gently curved conical crease with a translucent cylindrical
/// paper flap, mirrored backside bleed-through, and a feathered cast shadow.
class CurlPageDeck extends StatefulWidget {
  final PageController controller;
  final int itemCount;
  final ScrollPhysics physics;
  final ValueChanged<int> onPageChanged;
  final VellumThemePalette palette;
  final Widget Function(BuildContext context, int index) pageBuilder;

  const CurlPageDeck({
    super.key,
    required this.controller,
    required this.itemCount,
    required this.physics,
    required this.onPageChanged,
    required this.palette,
    required this.pageBuilder,
  });

  @override
  State<CurlPageDeck> createState() => _CurlPageDeckState();
}

class _CurlPageDeckState extends State<CurlPageDeck> {
  // Normalized vertical anchor (0..1). Defaults to a subtle thumb-height tilt
  // so tap turns also trace a natural curved paper arc.
  final ValueNotifier<double> _dragAnchorY = ValueNotifier<double>(0.62);
  bool _pointerActive = false;

  @override
  void dispose() {
    _dragAnchorY.dispose();
    super.dispose();
  }

  void _updateAnchorFromLocalY(double localY, double height) {
    if (height <= 0) return;
    final normalized = (localY / height).clamp(0.18, 0.82);
    // Exponential smoothing prevents micro-jitter while keeping 1:1 corner pull.
    _dragAnchorY.value = _dragAnchorY.value * 0.45 + normalized * 0.55;
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        return Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: (event) {
            _pointerActive = true;
            _updateAnchorFromLocalY(event.localPosition.dy, size.height);
          },
          onPointerMove: (event) {
            if (_pointerActive) {
              _updateAnchorFromLocalY(event.localPosition.dy, size.height);
            }
          },
          onPointerUp: (_) => _pointerActive = false,
          onPointerCancel: (_) => _pointerActive = false,
          child: Stack(
            fit: StackFit.expand,
            children: [
              IgnorePointer(
                child: AnimatedBuilder(
                  animation: Listenable.merge([widget.controller, _dragAnchorY]),
                  builder: (context, _) => _buildCurlFrame(context, size),
                ),
              ),
              PageView.builder(
                controller: widget.controller,
                physics: widget.physics,
                itemCount: widget.itemCount,
                onPageChanged: widget.onPageChanged,
                itemBuilder: (context, index) => const SizedBox.expand(
                  child: ColoredBox(color: Colors.transparent),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildCurlFrame(BuildContext context, Size size) {
    if (widget.itemCount <= 0) return const SizedBox.shrink();

    final maxIndex = widget.itemCount - 1;
    final rawPage =
        widget.controller.hasClients && widget.controller.position.haveDimensions
            ? (widget.controller.page ??
                widget.controller.initialPage.toDouble())
            : widget.controller.initialPage.toDouble();
    final page = rawPage.clamp(0.0, maxIndex.toDouble());

    final baseIndex = page.floor().clamp(0, maxIndex);
    final nextIndex = (baseIndex + 1).clamp(0, maxIndex);
    final t = (page - baseIndex).clamp(0.0, 1.0);

    if (t <= 0.001 || baseIndex == nextIndex) {
      return RepaintBoundary(child: widget.pageBuilder(context, baseIndex));
    }
    if (t >= 0.999) {
      return RepaintBoundary(child: widget.pageBuilder(context, nextIndex));
    }

    final geometry = _CurlGeometry.compute(
      size: size,
      progress: t,
      anchorY: _dragAnchorY.value,
    );
    final topPage = widget.pageBuilder(context, baseIndex);
    final underPage = widget.pageBuilder(context, nextIndex);
    final isDark = widget.palette.background.computeLuminance() < 0.30;

    return Stack(
      fit: StackFit.expand,
      children: [
        // 1. Flat, stationary incoming page underneath (never scales or shifts).
        Positioned.fill(child: RepaintBoundary(child: underPage)),

        // 2. Soft feathered shadow cast from the lifting fold onto underPage.
        Positioned.fill(
          child: ClipPath(
            clipper: _AfterCreaseClipper(geometry),
            child: CustomPaint(
              painter: _UnderPageCastShadowPainter(
                geometry: geometry,
                isDark: isDark,
              ),
            ),
          ),
        ),

        // 3. Active page front face clipped neatly along the curved fold crease,
        //    plus subtle shadow cast by the curled flap hovering above it.
        Positioned.fill(
          child: ClipPath(
            clipper: _FrontPageClipper(geometry),
            child: Stack(
              fit: StackFit.expand,
              children: [
                RepaintBoundary(child: topPage),
                CustomPaint(
                  painter: _FrontPageFoldShadowPainter(
                    geometry: geometry,
                    isDark: isDark,
                  ),
                ),
              ],
            ),
          ),
        ),

        // 4. Curved backside of the turning paper flap with mirrored text
        //    bleed-through and cylindrical sheen gradient.
        Positioned.fill(
          child: ClipPath(
            clipper: _FlapClipper(geometry),
            child: Stack(
              fit: StackFit.expand,
              children: [
                ColoredBox(color: _flapBaseColor(widget.palette.background)),
                Opacity(
                  opacity: isDark ? 0.08 : 0.09,
                  child: Transform(
                    alignment: Alignment.topLeft,
                    transform: Matrix4.diagonal3Values(-1.0, 1.0, 1.0)
                      ..setTranslationRaw(geometry.midCreaseX * 2.0, 0.0, 0.0),
                    child: topPage,
                  ),
                ),
                CustomPaint(
                  painter: _FlapSheenPainter(
                    geometry: geometry,
                    isDark: isDark,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Color _flapBaseColor(Color background) {
    final isDark = background.computeLuminance() < 0.30;
    if (isDark) {
      return Color.lerp(background, const Color(0xFF282C34), 0.28) ??
          background;
    }
    return Color.lerp(background, const Color(0xFFF6F1E7), 0.30) ?? background;
  }
}

class _CurlGeometry {
  final double progress;
  final double anchorY;
  final double topCreaseX;
  final double midCreaseX;
  final double botCreaseX;
  final double topTipX;
  final double midTipX;
  final double botTipX;
  final double intensity;

  const _CurlGeometry({
    required this.progress,
    required this.anchorY,
    required this.topCreaseX,
    required this.midCreaseX,
    required this.botCreaseX,
    required this.topTipX,
    required this.midTipX,
    required this.botTipX,
    required this.intensity,
  });

  factory _CurlGeometry.compute({
    required Size size,
    required double progress,
    required double anchorY,
  }) {
    final w = size.width;
    final t = progress.clamp(0.0, 1.0);
    final env = math.sin(math.pi * t);
    final centerCreaseX = w * (1.0 - t);

    // Organic slant biased toward where the user pulls vertically.
    final verticalDelta = (anchorY - 0.5).clamp(-0.35, 0.35);
    final slant = verticalDelta * 0.38 * w * env;

    final topCreaseX = (centerCreaseX + slant).clamp(0.0, w);
    final botCreaseX = (centerCreaseX - slant).clamp(0.0, w);
    final bellyShift = slant.abs() * 0.24 + w * 0.015 * env;
    final midCreaseX =
        ((topCreaseX + botCreaseX) * 0.5 - bellyShift).clamp(0.0, w);

    // Cylindrical foreshortened flap width: peaks around ~15% of screen width.
    final rollWidth = w * 0.15 * math.sin(math.pi * math.pow(t, 0.85));
    final leadTop = 0.98 - verticalDelta * 0.55;
    final leadBot = 0.98 + verticalDelta * 0.55;

    final topPeeled = (w - topCreaseX).clamp(0.0, w);
    final midPeeled = (w - midCreaseX).clamp(0.0, w);
    final botPeeled = (w - botCreaseX).clamp(0.0, w);

    final topFlapW = math.min(topPeeled * 0.92, rollWidth * leadTop);
    final midFlapW = math.min(midPeeled * 0.92, rollWidth * 1.04);
    final botFlapW = math.min(botPeeled * 0.92, rollWidth * leadBot);

    return _CurlGeometry(
      progress: t,
      anchorY: anchorY,
      topCreaseX: topCreaseX,
      midCreaseX: midCreaseX,
      botCreaseX: botCreaseX,
      topTipX: (topCreaseX - topFlapW).clamp(0.0, w),
      midTipX: (midCreaseX - midFlapW).clamp(0.0, w),
      botTipX: (botCreaseX - botFlapW).clamp(0.0, w),
      intensity: env,
    );
  }

  /// Control X computed so a quadratic curve passing from [topCreaseX] to
  /// [botCreaseX] meets [midCreaseX] at `t = 0.5` (`mid = 0.25*a + 0.5*c + 0.25*b`).
  double get creaseCtrlX =>
      2.0 * midCreaseX - 0.5 * (topCreaseX + botCreaseX);

  double get tipCtrlX => 2.0 * midTipX - 0.5 * (topTipX + botTipX);

  double get flapSpan => math.max(
        1.0,
        math.max(
          topCreaseX - topTipX,
          math.max(midCreaseX - midTipX, botCreaseX - botTipX),
        ),
      );

  Path buildCreaseStrokePath(Size size, {double dx = 0.0}) {
    final h = size.height;
    return Path()
      ..moveTo(topCreaseX + dx, -8.0)
      ..lineTo(topCreaseX + dx, 0.0)
      ..quadraticBezierTo(
        creaseCtrlX + dx,
        h * anchorY,
        botCreaseX + dx,
        h,
      )
      ..lineTo(botCreaseX + dx, h + 8.0);
  }

  Path buildTipStrokePath(Size size, {double dx = 0.0}) {
    final h = size.height;
    return Path()
      ..moveTo(topTipX + dx, -8.0)
      ..lineTo(topTipX + dx, 0.0)
      ..quadraticBezierTo(
        tipCtrlX + dx,
        h * anchorY,
        botTipX + dx,
        h,
      )
      ..lineTo(botTipX + dx, h + 8.0);
  }
}

class _FrontPageClipper extends CustomClipper<Path> {
  final _CurlGeometry geometry;
  const _FrontPageClipper(this.geometry);

  @override
  Path getClip(Size size) {
    final h = size.height;
    return Path()
      ..moveTo(0.0, 0.0)
      ..lineTo(geometry.topCreaseX, 0.0)
      ..quadraticBezierTo(
        geometry.creaseCtrlX,
        h * geometry.anchorY,
        geometry.botCreaseX,
        h,
      )
      ..lineTo(0.0, h)
      ..close();
  }

  @override
  bool shouldReclip(covariant _FrontPageClipper old) =>
      old.geometry.progress != geometry.progress ||
      old.geometry.anchorY != geometry.anchorY;
}

class _AfterCreaseClipper extends CustomClipper<Path> {
  final _CurlGeometry geometry;
  const _AfterCreaseClipper(this.geometry);

  @override
  Path getClip(Size size) {
    final w = size.width;
    final h = size.height;
    return Path()
      ..moveTo(geometry.topCreaseX, 0.0)
      ..lineTo(w, 0.0)
      ..lineTo(w, h)
      ..lineTo(geometry.botCreaseX, h)
      ..quadraticBezierTo(
        geometry.creaseCtrlX,
        h * geometry.anchorY,
        geometry.topCreaseX,
        0.0,
      )
      ..close();
  }

  @override
  bool shouldReclip(covariant _AfterCreaseClipper old) =>
      old.geometry.progress != geometry.progress ||
      old.geometry.anchorY != geometry.anchorY;
}

class _FlapClipper extends CustomClipper<Path> {
  final _CurlGeometry geometry;
  const _FlapClipper(this.geometry);

  @override
  Path getClip(Size size) {
    final h = size.height;
    return Path()
      ..moveTo(geometry.topTipX, 0.0)
      ..lineTo(geometry.topCreaseX, 0.0)
      ..quadraticBezierTo(
        geometry.creaseCtrlX,
        h * geometry.anchorY,
        geometry.botCreaseX,
        h,
      )
      ..lineTo(geometry.botTipX, h)
      ..quadraticBezierTo(
        geometry.tipCtrlX,
        h * geometry.anchorY,
        geometry.topTipX,
        0.0,
      )
      ..close();
  }

  @override
  bool shouldReclip(covariant _FlapClipper old) =>
      old.geometry.progress != geometry.progress ||
      old.geometry.anchorY != geometry.anchorY;
}

class _UnderPageCastShadowPainter extends CustomPainter {
  final _CurlGeometry geometry;
  final bool isDark;

  const _UnderPageCastShadowPainter({
    required this.geometry,
    required this.isDark,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final fade = geometry.intensity;
    if (fade <= 0.01) return;

    final path = geometry.buildCreaseStrokePath(size, dx: 2.0);
    // Wide feathered shadow under the curved page lift.
    canvas.drawPath(
      path,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 28.0 + 18.0 * fade
        ..color = Colors.black.withValues(alpha: (isDark ? 0.55 : 0.16) * fade)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 20.0),
    );
    // Crisp contact shadow right at the fold seam.
    canvas.drawPath(
      geometry.buildCreaseStrokePath(size, dx: 1.0),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 6.0
        ..color = Colors.black.withValues(alpha: (isDark ? 0.65 : 0.22) * fade)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 4.0),
    );
  }

  @override
  bool shouldRepaint(covariant _UnderPageCastShadowPainter old) =>
      old.geometry.progress != geometry.progress ||
      old.geometry.anchorY != geometry.anchorY ||
      old.isDark != isDark;
}

class _FrontPageFoldShadowPainter extends CustomPainter {
  final _CurlGeometry geometry;
  final bool isDark;

  const _FrontPageFoldShadowPainter({
    required this.geometry,
    required this.isDark,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final fade = geometry.intensity;
    if (fade <= 0.01) return;

    // Soft shadow beneath the outer floating edge of the curled flap.
    canvas.drawPath(
      geometry.buildTipStrokePath(size, dx: -3.0),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 14.0
        ..color = Colors.black.withValues(alpha: (isDark ? 0.45 : 0.12) * fade)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 10.0),
    );
  }

  @override
  bool shouldRepaint(covariant _FrontPageFoldShadowPainter old) =>
      old.geometry.progress != geometry.progress ||
      old.geometry.anchorY != geometry.anchorY ||
      old.isDark != isDark;
}

class _FlapSheenPainter extends CustomPainter {
  final _CurlGeometry geometry;
  final bool isDark;

  const _FlapSheenPainter({
    required this.geometry,
    required this.isDark,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final fade = geometry.intensity;
    if (fade <= 0.01) return;

    final left = math.min(geometry.topTipX, geometry.botTipX);
    final right = math.max(geometry.topCreaseX, geometry.botCreaseX);
    if (right <= left + 0.5) return;

    final shader = ui.Gradient.linear(
      Offset(left, 0),
      Offset(right, 0),
      [
        Colors.black.withValues(alpha: isDark ? 0.12 : 0.03),
        Colors.white.withValues(alpha: isDark ? 0.05 : 0.16),
        Colors.black.withValues(alpha: 0.01),
        Colors.black.withValues(alpha: isDark ? 0.30 : 0.09),
      ],
      const [0.0, 0.32, 0.70, 1.0],
    );

    canvas.drawRect(
      Offset.zero & size,
      Paint()..shader = shader,
    );

    // Subtle paper edge definition along the curled lip.
    canvas.drawPath(
      geometry.buildTipStrokePath(size),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.8
        ..color = (isDark ? Colors.white : Colors.black)
            .withValues(alpha: (isDark ? 0.14 : 0.12) * fade),
    );
  }

  @override
  bool shouldRepaint(covariant _FlapSheenPainter old) =>
      old.geometry.progress != geometry.progress ||
      old.geometry.anchorY != geometry.anchorY ||
      old.isDark != isDark;
}
