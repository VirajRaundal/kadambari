import 'package:kadambari/src/features/reader/pagination/models.dart';
import 'package:kadambari/src/features/reader/state/reader_controller.dart';

/// Extracts a concise opening snippet from a paginated [PageSlice] for scrubber previews.
String buildPageSliceExcerpt(VirtualPageRef pageRef) {
  final chapter = pageRef.entry.chapter;
  final buf = StringBuffer();
  for (final el in pageRef.slice.elements) {
    if (el is! TextBlockSlice) continue;
    final blk = chapter.blockById(el.blockId);
    if (blk == null) continue;
    final txt = blk.plainText;
    final start = el.startUtf16.clamp(0, txt.length);
    final end = el.endUtf16.clamp(start, txt.length);
    if (end <= start) continue;
    final slice =
        txt.substring(start, end).replaceAll(RegExp(r'\s+'), ' ').trim();
    if (slice.isEmpty) continue;
    if (buf.isNotEmpty) buf.write(' ');
    buf.write(slice);
    if (buf.length >= 110) break;
  }
  final out = buf.toString().trim();
  if (out.isEmpty) return chapter.title;
  return out.length > 105 ? '${out.substring(0, 102).trimRight()}…' : out;
}
