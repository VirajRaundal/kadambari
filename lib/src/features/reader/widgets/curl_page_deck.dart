import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:kadambari/src/core/theme/reader_theme.dart';

/// Zero-saveLayer Kindle-style page-curl deck layered over a standard
/// [PageView] scroll physics surface.
///
/// The incoming page rests stationary underneath while the outgoing page peels
/// away along a thumb-tracked curved crease with a GPU gradient cast shadow
/// and matte cylindrical paper curl flap.
class CurlPageDeck extends StatefulWidget {

  const CurlPageDeck({
    super.key,
    required this.controller,
    required this.itemCount,
    required this.physics,
    required this.onPageChanged,
    required this.palette,
    required this.pageBuilder,
    this.isRtl = false,
  });
  final PageController controller;
  final int itemCount;
  final ScrollPhysics physics;
  final ValueChanged<int> onPageChanged;
  final KadambariThemePalette palette;
  final Widget Function(BuildContext context, int index) pageBuilder;
  final bool isRtl;

  @override
  State<CurlPageDeck> createState() => _CurlPageDeckState();
}

class _CurlPageDeckState extends State<CurlPageDeck> {
  final ValueNotifier<double> _dragAnchorY = ValueNotifier<double>(0.62);
  bool _pointerActive = false;
  int? _cachedBaseIndex;
  Widget? _cachedBaseWidget;
  int? _cachedNextIndex;
  Widget? _cachedNextWidget;

  @override
  void didUpdateWidget(covariant CurlPageDeck oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Invalidate cached page subtrees when item count, theme, or builder changes.
    if (oldWidget.itemCount != widget.itemCount ||
        oldWidget.isRtl != widget.isRtl ||
        oldWidget.palette != widget.palette ||
        oldWidget.pageBuilder != widget.pageBuilder) {
      _cachedBaseIndex = null;
      _cachedBaseWidget = null;
      _cachedNextIndex = null;
      _cachedNextWidget = null;
    }
  }

  Widget _cachedPageFor(BuildContext context, int index, {required bool isBase}) {
    if (isBase) {
      if (_cachedBaseIndex == index && _cachedBaseWidget != null) {
        return _cachedBaseWidget!;
      }
      _cachedBaseIndex = index;
      return _cachedBaseWidget = RepaintBoundary(
        child: widget.pageBuilder(context, index),
      );
    }
    if (_cachedNextIndex == index && _cachedNextWidget != null) {
      return _cachedNextWidget!;
    }
    _cachedNextIndex = index;
    return _cachedNextWidget = RepaintBoundary(
      child: widget.pageBuilder(context, index),
    );
  }

  @override
  void dispose() {
    _dragAnchorY.dispose();
    super.dispose();
  }

  void _updateAnchor(double localY, double height) {
    if (height <= 0) return;
    final norm = (localY / height).clamp(0.18, 0.82);
    _dragAnchorY.value = _dragAnchorY.value * 0.45 + norm * 0.55;
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
      builder: (context, constraints) {
        final size = constraints.biggest;
        return Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: (e) {
            _pointerActive = true;
            _updateAnchor(e.localPosition.dy, size.height);
          },
          onPointerMove: (e) {
            if (_pointerActive) {
              _updateAnchor(e.localPosition.dy, size.height);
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
                  builder: (context, _) => _buildFrame(context, size),
                ),
              ),
              PageView.builder(
                controller: widget.controller,
                reverse: widget.isRtl,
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

  Widget _buildFrame(BuildContext context, Size size) {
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
      return _cachedPageFor(context, baseIndex, isBase: true);
    }
    if (t >= 0.999) {
      return _cachedPageFor(context, nextIndex, isBase: false);
    }

    final geom = _CurlGeometry.compute(
      size: size,
      progress: t,
      anchorY: _dragAnchorY.value,
    );
    final bg = widget.palette.background;
    final isDark = bg.computeLuminance() < 0.30;

    return Stack(
      fit: StackFit.expand,
      children: [
        // 1. Flat, stationary incoming page underneath.
        Positioned.fill(
          child: _cachedPageFor(context, nextIndex, isBase: false),
        ),

        // 2. Fast GPU linear-gradient shadow cast right onto the incoming page.
        Positioned.fill(
          child: CustomPaint(
            painter: _CurlOverlayPainter(
              geometry: geom,
              paperColor: bg,
              isDark: isDark,
              drawCastShadowOnly: true,
              isRtl: widget.isRtl,
            ),
          ),
        ),

        // 3. Active page front clipped cleanly along the curved fold crease.
        Positioned.fill(
          child: ClipPath(
            clipper: _FrontPageClipper(geom, isRtl: widget.isRtl),
            child: _cachedPageFor(context, baseIndex, isBase: true),
          ),
        ),

        // 4. Matte paper curl flap + floating lip shadow drawn in one GPU pass
        //    (no offscreen saveLayer, no duplicate page widget tree).
        Positioned.fill(
          child: CustomPaint(
            painter: _CurlOverlayPainter(
              geometry: geom,
              paperColor: bg,
              isDark: isDark,
              drawCastShadowOnly: false,
              isRtl: widget.isRtl,
            ),
          ),
        ),
      ],
    );
  }
}

class _CurlGeometry {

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

    final verticalDelta = (anchorY - 0.5).clamp(-0.35, 0.35);
    final slant = verticalDelta * 0.36 * w * env;

    final topCreaseX = (centerCreaseX + slant).clamp(0.0, w);
    final botCreaseX = (centerCreaseX - slant).clamp(0.0, w);
    final bellyShift = slant.abs() * 0.24 + w * 0.015 * env;
    final midCreaseX =
        ((topCreaseX + botCreaseX) * 0.5 - bellyShift).clamp(0.0, w);

    final rollWidth = w * 0.145 * math.sin(math.pi * math.pow(t, 0.85));
    final leadTop = 0.98 - verticalDelta * 0.55;
    final leadBot = 0.98 + verticalDelta * 0.55;

    final topFlapW = math.min((w - topCreaseX).clamp(0.0, w) * 0.92, rollWidth * leadTop);
    final midFlapW = math.min((w - midCreaseX).clamp(0.0, w) * 0.92, rollWidth * 1.04);
    final botFlapW = math.min((w - botCreaseX).clamp(0.0, w) * 0.92, rollWidth * leadBot);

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
  final double progress;
  final double anchorY;
  final double topCreaseX;
  final double midCreaseX;
  final double botCreaseX;
  final double topTipX;
  final double midTipX;
  final double botTipX;
  final double intensity;

  double get creaseCtrlX =>
      2.0 * midCreaseX - 0.5 * (topCreaseX + botCreaseX);

  double get tipCtrlX => 2.0 * midTipX - 0.5 * (topTipX + botTipX);

  Path buildCreaseClipAfter(Size size, double shadowWidth) {
    final h = size.height;
    return Path()
      ..moveTo(topCreaseX, 0.0)
      ..lineTo(topCreaseX + shadowWidth, 0.0)
      ..quadraticBezierTo(
        creaseCtrlX + shadowWidth,
        h * anchorY,
        botCreaseX + shadowWidth,
        h,
      )
      ..lineTo(botCreaseX, h)
      ..quadraticBezierTo(creaseCtrlX, h * anchorY, topCreaseX, 0.0)
      ..close();
  }

  Path buildFlapPath(Size size) {
    final h = size.height;
    return Path()
      ..moveTo(topTipX, 0.0)
      ..lineTo(topCreaseX, 0.0)
      ..quadraticBezierTo(creaseCtrlX, h * anchorY, botCreaseX, h)
      ..lineTo(botTipX, h)
      ..quadraticBezierTo(tipCtrlX, h * anchorY, topTipX, 0.0)
      ..close();
  }

  Path buildTipShadowStrip(Size size, double width) {
    final h = size.height;
    return Path()
      ..moveTo((topTipX - width).clamp(0.0, size.width), 0.0)
      ..lineTo(topTipX, 0.0)
      ..quadraticBezierTo(tipCtrlX, h * anchorY, botTipX, h)
      ..lineTo((botTipX - width).clamp(0.0, size.width), h)
      ..quadraticBezierTo(
        (tipCtrlX - width).clamp(0.0, size.width),
        h * anchorY,
        (topTipX - width).clamp(0.0, size.width),
        0.0,
      )
      ..close();
  }
}

class _FrontPageClipper extends CustomClipper<Path> {
  const _FrontPageClipper(this.geometry, {this.isRtl = false});
  final _CurlGeometry geometry;
  final bool isRtl;

  @override
  Path getClip(Size size) {
    final w = size.width;
    final h = size.height;
    if (!isRtl) {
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
    return Path()
      ..moveTo(w, 0.0)
      ..lineTo(w - geometry.topCreaseX, 0.0)
      ..quadraticBezierTo(
        w - geometry.creaseCtrlX,
        h * geometry.anchorY,
        w - geometry.botCreaseX,
        h,
      )
      ..lineTo(w, h)
      ..close();
  }

  @override
  bool shouldReclip(covariant _FrontPageClipper old) =>
      old.geometry.progress != geometry.progress ||
      old.geometry.anchorY != geometry.anchorY ||
      old.isRtl != isRtl;
}

class _CurlOverlayPainter extends CustomPainter {

  const _CurlOverlayPainter({
    required this.geometry,
    required this.paperColor,
    required this.isDark,
    required this.drawCastShadowOnly,
    this.isRtl = false,
  });
  final _CurlGeometry geometry;
  final Color paperColor;
  final bool isDark;
  final bool drawCastShadowOnly;
  final bool isRtl;

  @override
  void paint(Canvas canvas, Size size) {
    final fade = geometry.intensity;
    if (fade <= 0.01) return;
    if (isRtl) {
      canvas.save();
      canvas.translate(size.width, 0);
      canvas.scale(-1, 1);
    }

    if (drawCastShadowOnly) {
      final shadowW = 36.0 * (0.4 + 0.6 * fade);
      final left = geometry.midCreaseX;
      canvas.drawPath(
        geometry.buildCreaseClipAfter(size, shadowW),
        Paint()
          ..shader = ui.Gradient.linear(
            Offset(left, 0),
            Offset(left + shadowW, 0),
            [
              Colors.black.withValues(alpha: (isDark ? 0.52 : 0.20) * fade),
              Colors.black.withValues(alpha: (isDark ? 0.22 : 0.08) * fade),
              Colors.transparent,
            ],
            const [0.0, 0.35, 1.0],
          ),
      );
      if (isRtl) canvas.restore();
      return;
    }

    // Soft floating shadow cast to the left of the curled flap lip onto topPage.
    final tipShadowW = 14.0 * fade;
    canvas.drawPath(
      geometry.buildTipShadowStrip(size, tipShadowW),
      Paint()
        ..shader = ui.Gradient.linear(
          Offset(geometry.midTipX - tipShadowW, 0),
          Offset(geometry.midTipX, 0),
          [
            Colors.transparent,
            Colors.black.withValues(alpha: (isDark ? 0.36 : 0.11) * fade),
          ],
        ),
    );

    final flapPath = geometry.buildFlapPath(size);
    final baseFlap = isDark
        ? (Color.lerp(paperColor, const Color(0xFF282C34), 0.30) ?? paperColor)
        : (Color.lerp(paperColor, const Color(0xFFF6F1E7), 0.35) ?? paperColor);
    final left = math.min(geometry.topTipX, geometry.botTipX);
    final right = math.max(geometry.topCreaseX, geometry.botCreaseX);
    if (right <= left + 0.5) {
      if (isRtl) canvas.restore();
      return;
    }

    canvas.drawPath(flapPath, Paint()..color = baseFlap);
    canvas.drawPath(
      flapPath,
      Paint()
        ..shader = ui.Gradient.linear(
          Offset(left, 0),
          Offset(right, 0),
          [
            Colors.black.withValues(alpha: isDark ? 0.12 : 0.03),
            Colors.white.withValues(alpha: isDark ? 0.05 : 0.16),
            Colors.black.withValues(alpha: 0.01),
            Colors.black.withValues(alpha: isDark ? 0.30 : 0.09),
          ],
          const [0.0, 0.32, 0.70, 1.0],
        ),
    );

    final h = size.height;
    final tipOutline = Path()
      ..moveTo(geometry.topTipX, 0.0)
      ..quadraticBezierTo(
        geometry.tipCtrlX,
        h * geometry.anchorY,
        geometry.botTipX,
        h,
      );
    canvas.drawPath(
      tipOutline,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.75
        ..color = (isDark ? Colors.white : Colors.black)
            .withValues(alpha: (isDark ? 0.14 : 0.10) * fade),
    );
    if (isRtl) canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _CurlOverlayPainter old) =>
      old.geometry.progress != geometry.progress ||
      old.geometry.anchorY != geometry.anchorY ||
      old.paperColor != paperColor ||
      old.isDark != isDark ||
      old.drawCastShadowOnly != drawCastShadowOnly ||
      old.isRtl != isRtl;
}
