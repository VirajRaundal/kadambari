import 'package:flutter/material.dart';
import 'package:kadambari/src/features/reader/pagination/hyphenator.dart';
import 'package:kadambari/src/features/reader/pagination/models.dart';
import 'package:kadambari/src/features/reader/pagination/paginator.dart';

class KadambariPagePainter extends CustomPainter {

  KadambariPagePainter({
    required this.slice,
    required this.chapter,
    required this.painterPool,
    required this.highlights,
  });
  final PageSlice slice;
  final ChapterDoc chapter;
  final TextPainterPool painterPool;
  final List<HighlightRange> highlights;

  @override
  void paint(Canvas canvas, Size size) {
    final hlPaint = highlights.isEmpty ? null : Paint();
    for (final el in slice.elements) {
      if (el is! TextBlockSlice) continue;

      final tp = painterPool.acquire(chapter.chapterIndex, el.blockId);
      final map = painterPool.acquireMap(chapter.chapterIndex, el.blockId);
      final clipRect = Rect.fromLTWH(
        el.insetLeft,
        el.yOffset,
        size.width - (el.insetLeft * 2),
        el.height,
      );

      canvas.save();
      canvas.clipRect(clipRect);
      canvas.translate(el.insetLeft, el.yOffset - el.clipTop);

      if (hlPaint != null) {
        for (final hl in highlights) {
          if (hl.blockId != el.blockId) continue;
          hlPaint.color = hl.color.withValues(alpha: 0.35);
          final boxes = tp.getBoxesForSelection(
            TextSelection(
              baseOffset: map.toDisplay(hl.startUtf16),
              extentOffset: map.toDisplay(hl.endUtf16),
            ),
          );
          for (final box in boxes) {
            canvas.drawRRect(
              RRect.fromRectAndRadius(box.toRect(), const Radius.circular(3)),
              hlPaint,
            );
          }
        }
      }

      tp.paint(canvas, Offset.zero);
      canvas.restore();

      // Paint crisp hanging hyphens for lines wrapped at U+00AD soft hyphens
      // (Flutter's SkParagraph breaks at U+00AD without emitting a visible '-').
      if (map.hasHyphens && tp.text is TextSpan) {
        _paintSoftHyphens(canvas, tp, map, el);
      }
    }
  }

  void _paintSoftHyphens(
    Canvas canvas,
    TextPainter tp,
    DisplayTextMap map,
    TextBlockSlice el,
  ) {
    final lines = tp.computeLineMetrics();
    if (lines.length <= 1) return;
    final text = map.displayText;
    final baseStyle = (tp.text! as TextSpan).style;
    if (baseStyle == null) return;

    TextPainter? hyphenTp;
    final visibleTop = el.clipTop - 2.0;
    final visibleBottom = el.clipTop + el.height + 2.0;
    final isRtl = tp.textDirection == TextDirection.rtl;

    for (var i = 0; i < lines.length - 1; i++) {
      final line = lines[i];
      if (line.baseline < visibleTop || line.baseline - line.ascent > visibleBottom) {
        continue;
      }
      final midY = line.baseline - (line.ascent * 0.35);
      final endX = isRtl ? line.left : line.left + line.width;
      final endPos = tp.getPositionForOffset(Offset(endX, midY)).offset;
      final nextLine = lines[i + 1];
      final nextStartX = isRtl ? nextLine.left + nextLine.width : nextLine.left;
      final nextMidY = nextLine.baseline - (nextLine.ascent * 0.35);
      final nextStart = tp.getPositionForOffset(Offset(nextStartX, nextMidY)).offset;

      final textIdxA = endPos - map.leadingShift;
      final textIdxB = nextStart - map.leadingShift;
      final brokeAtSoftHyphen = _hasSoftHyphenAt(text, textIdxA) ||
          _hasSoftHyphenAt(text, textIdxA - 1) ||
          _hasSoftHyphenAt(text, textIdxB) ||
          _hasSoftHyphenAt(text, textIdxB - 1);
      if (!brokeAtSoftHyphen) continue;

      hyphenTp ??= TextPainter(
        text: TextSpan(text: '-', style: baseStyle),
        textDirection: tp.textDirection,
      )..layout();

      final drawX = isRtl
          ? el.insetLeft + line.left - hyphenTp.width
          : el.insetLeft + line.left + line.width;
      final drawY = el.yOffset - el.clipTop + line.baseline - hyphenTp.computeDistanceToActualBaseline(TextBaseline.alphabetic);
      hyphenTp.paint(canvas, Offset(drawX, drawY));
    }
    hyphenTp?.dispose();
  }

  static bool _hasSoftHyphenAt(String text, int index) =>
      index >= 0 && index < text.length && text.codeUnitAt(index) == kSoftHyphenCodeUnit;

  @override
  bool shouldRepaint(covariant KadambariPagePainter old) =>
      old.slice != slice ||
      old.highlights != highlights ||
      old.painterPool != painterPool;
}
