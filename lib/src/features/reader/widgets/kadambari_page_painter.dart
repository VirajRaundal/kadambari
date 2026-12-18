import 'package:flutter/material.dart';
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
            TextSelection(baseOffset: hl.startUtf16, extentOffset: hl.endUtf16),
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
    }
  }

  @override
  bool shouldRepaint(covariant KadambariPagePainter old) =>
      old.slice != slice ||
      old.highlights != highlights ||
      old.painterPool != painterPool;
}
