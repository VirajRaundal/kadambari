import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:vellum/src/core/theme/reader_theme.dart';
import 'package:vellum/src/features/reader/pagination/models.dart';
import 'package:vellum/src/features/reader/pagination/paginator.dart';
import 'package:vellum/src/features/reader/state/reader_controller.dart';
import 'package:vellum/src/features/reader/widgets/vellum_page_painter.dart';

/// Extracts a concise opening snippet from a paginated [PageSlice] for scrubber previews.
String buildPageSliceExcerpt(VirtualPageRef pageRef) {
  final blocksById = {
    for (final b in pageRef.entry.chapter.blocks) b.id: b,
  };
  final buf = StringBuffer();
  for (final el in pageRef.slice.elements) {
    if (el is! TextBlockSlice) continue;
    final blk = blocksById[el.blockId];
    if (blk == null) continue;
    final txt = switch (blk) {
      HeadingBlock(:final text) => text,
      ParagraphBlock(:final text) => text,
      BlockquoteBlock(:final text) => text,
      CodeBlock(:final text) => text,
      HybridFigureBlock(:final caption) => caption ?? '',
      SceneBreakBlock(:final glyph) => glyph ?? '',
    };
    final start = el.startUtf16.clamp(0, txt.length);
    final end = el.endUtf16.clamp(start, txt.length);
    if (end <= start) continue;
    final slice = txt.substring(start, end).replaceAll(RegExp(r'\s+'), ' ').trim();
    if (slice.isEmpty) continue;
    if (buf.isNotEmpty) buf.write(' ');
    buf.write(slice);
    if (buf.length >= 110) break;
  }
  final out = buf.toString().trim();
  if (out.isEmpty) return pageRef.entry.chapter.title;
  return out.length > 105 ? '${out.substring(0, 102).trimRight()}…' : out;
}

/// Editorial visual page gallery displaying razor-sharp live vector page cards
/// with a synchronized chapter & page scrubber rail.
Future<void> showEditorialPageOverview({
  required BuildContext context,
  required ReaderState state,
  required TextPainterPool painterPool,
  required VellumThemePalette palette,
  required int initialVirtualIndex,
  required ValueChanged<int> onJumpToVirtualPage,
  required ValueChanged<int> onJumpToChapter,
}) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => _EditorialPageOverviewSheet(
      state: state,
      painterPool: painterPool,
      palette: palette,
      initialVirtualIndex: initialVirtualIndex,
      onJumpToVirtualPage: onJumpToVirtualPage,
      onJumpToChapter: onJumpToChapter,
    ),
  );
}

class _EditorialPageOverviewSheet extends StatefulWidget {
  final ReaderState state;
  final TextPainterPool painterPool;
  final VellumThemePalette palette;
  final int initialVirtualIndex;
  final ValueChanged<int> onJumpToVirtualPage;
  final ValueChanged<int> onJumpToChapter;

  const _EditorialPageOverviewSheet({
    required this.state,
    required this.painterPool,
    required this.palette,
    required this.initialVirtualIndex,
    required this.onJumpToVirtualPage,
    required this.onJumpToChapter,
  });

  @override
  State<_EditorialPageOverviewSheet> createState() =>
      _EditorialPageOverviewSheetState();
}

class _EditorialPageOverviewSheetState
    extends State<_EditorialPageOverviewSheet> {
  late final PageController _carouselController;
  late int _focusedIndex;
  late double _sliderIndex;

  @override
  void initState() {
    super.initState();
    final maxIdx = math.max(0, widget.state.virtualPages.length - 1);
    _focusedIndex = widget.initialVirtualIndex.clamp(0, maxIdx);
    _sliderIndex = _focusedIndex.toDouble();
    _carouselController = PageController(
      initialPage: _focusedIndex,
      viewportFraction: 0.62,
    );
  }

  @override
  void dispose() {
    _carouselController.dispose();
    super.dispose();
  }

  bool _pageHasHighlights(VirtualPageRef pageRef) {
    final ids = <int>{
      for (final el in pageRef.slice.elements)
        if (el is TextBlockSlice) el.blockId,
    };
    return pageRef.entry.highlights.any((hl) => ids.contains(hl.blockId));
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final palette = widget.palette;
    final pages = state.virtualPages;
    final currentRef =
        pages.isEmpty ? null : pages[_focusedIndex.clamp(0, pages.length - 1)];
    final originRef =
        pages.isEmpty ? null : pages[widget.initialVirtualIndex.clamp(0, pages.length - 1)];
    final sheetHeight = MediaQuery.sizeOf(context).height * 0.86;

    return Container(
      height: sheetHeight,
      decoration: BoxDecoration(
        color: palette.background.withValues(alpha: 0.98),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        border: Border(
          top: BorderSide(
            color: palette.mutedForeground.withValues(alpha: 0.16),
          ),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(height: 10),
            Center(
              child: Container(
                width: 40,
                height: 4,
                decoration: BoxDecoration(
                  color: palette.mutedForeground.withValues(alpha: 0.32),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 12, 12, 4),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          currentRef?.entry.chapter.title ?? state.manifest.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: palette.foreground,
                            fontSize: 16,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.3,
                          ),
                        ),
                        if (currentRef != null)
                          Text(
                            'Page ${currentRef.slice.pageIndex + 1} of ${currentRef.entry.pages.length} in chapter · ${pages.length} spread pages',
                            style: TextStyle(
                              color: palette.mutedForeground,
                              fontSize: 12,
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (_focusedIndex != widget.initialVirtualIndex &&
                      originRef != null)
                    TextButton.icon(
                      key: const ValueKey('overview_return_btn'),
                      onPressed: () {
                        final int maxValid = math.max(0, pages.length - 1);
                        final int origin =
                            widget.initialVirtualIndex.clamp(0, maxValid);
                        setState(() {
                          _focusedIndex = origin;
                          _sliderIndex = origin.toDouble();
                        });
                        _carouselController.animateToPage(
                          origin,
                          duration: const Duration(milliseconds: 260),
                          curve: Curves.easeOutCubic,
                        );
                      },
                      icon: const Icon(Icons.undo_rounded, size: 16),
                      label: Text(
                        'p. ${originRef.slice.pageIndex + 1}',
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                  IconButton(
                    key: const ValueKey('overview_close_btn'),
                    icon: Icon(Icons.close_rounded, color: palette.foreground),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),

            // Chapter quick selector strip
            SizedBox(
              height: 40,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                itemCount: state.manifest.chapters.length,
                separatorBuilder: (_, __) => const SizedBox(width: 6),
                itemBuilder: (context, idx) {
                  final ch = state.manifest.chapters[idx];
                  final active =
                      currentRef?.entry.chapter.chapterIndex == ch.chapterIndex;
                  return ChoiceChip(
                    label: Text(
                      ch.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: active ? FontWeight.w700 : FontWeight.w500,
                        color: active ? palette.accent : palette.foreground,
                      ),
                    ),
                    selected: active,
                    showCheckmark: false,
                    backgroundColor: palette.hudSurface,
                    selectedColor: palette.accent.withValues(alpha: 0.16),
                    side: BorderSide(
                      color: active
                          ? palette.accent
                          : palette.mutedForeground.withValues(alpha: 0.2),
                    ),
                    onSelected: (_) {
                      // Jump straight within loaded window if present, else switch chapter.
                      final localIdx = pages.indexWhere(
                        (pRef) => pRef.entry.chapter.chapterIndex == ch.chapterIndex,
                      );
                      if (localIdx >= 0) {
                        setState(() {
                          _focusedIndex = localIdx;
                          _sliderIndex = localIdx.toDouble();
                        });
                        _carouselController.animateToPage(
                          localIdx,
                          duration: const Duration(milliseconds: 240),
                          curve: Curves.easeOutCubic,
                        );
                      } else {
                        Navigator.of(context).pop();
                        widget.onJumpToChapter(ch.chapterIndex);
                      }
                    },
                  );
                },
              ),
            ),

            const SizedBox(height: 12),

            // Airy live-rendered vector page card carousel
            Expanded(
              child: pages.isEmpty
                  ? Center(
                      child: Text(
                        'No pages available',
                        style: TextStyle(color: palette.mutedForeground),
                      ),
                    )
                  : PageView.builder(
                      key: const ValueKey('page_overview_carousel'),
                      controller: _carouselController,
                      itemCount: pages.length,
                      onPageChanged: (idx) {
                        setState(() {
                          _focusedIndex = idx;
                          _sliderIndex = idx.toDouble();
                        });
                      },
                      itemBuilder: (context, index) {
                        final pageRef = pages[index];
                        widget.painterPool.warmPage(pageRef.slice);
                        final hasHl = _pageHasHighlights(pageRef);

                        return AnimatedBuilder(
                          animation: _carouselController,
                          builder: (context, child) {
                            final current = _carouselController.hasClients &&
                                    _carouselController.position.haveDimensions
                                ? (_carouselController.page ??
                                    _focusedIndex.toDouble())
                                : _focusedIndex.toDouble();
                            final dist = (current - index).abs().clamp(0.0, 1.0);
                            final scale = 1.0 - (dist * 0.10);
                            final opacity = 1.0 - (dist * 0.34);
                            return Opacity(
                              opacity: opacity,
                              child: Transform.scale(
                                scale: scale,
                                child: child,
                              ),
                            );
                          },
                          child: GestureDetector(
                            key: ValueKey('overview_card_$index'),
                            onTap: () {
                              if (index == _focusedIndex) {
                                Navigator.of(context).pop();
                                widget.onJumpToVirtualPage(index);
                              } else {
                                _carouselController.animateToPage(
                                  index,
                                  duration: const Duration(milliseconds: 220),
                                  curve: Curves.easeOutCubic,
                                );
                              }
                            },
                            child: Container(
                              margin: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 10,
                              ),
                              decoration: BoxDecoration(
                                color: palette.background,
                                borderRadius: BorderRadius.circular(16),
                                border: Border.all(
                                  color: index == _focusedIndex
                                      ? palette.accent
                                      : palette.mutedForeground
                                          .withValues(alpha: 0.24),
                                  width: index == _focusedIndex ? 2.0 : 1.0,
                                ),
                                boxShadow: [
                                  BoxShadow(
                                    color: Colors.black.withValues(
                                      alpha: palette.isDark ? 0.45 : 0.12,
                                    ),
                                    blurRadius: 18,
                                    offset: const Offset(0, 8),
                                  ),
                                ],
                              ),
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(15),
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    FittedBox(
                                      fit: BoxFit.contain,
                                      child: SizedBox(
                                        width: state.viewportSize.width,
                                        height: state.viewportSize.height,
                                        child: CustomPaint(
                                          painter: VellumPagePainter(
                                            slice: pageRef.slice,
                                            chapter: pageRef.entry.chapter,
                                            painterPool: widget.painterPool,
                                            highlights: pageRef.entry.highlights,
                                            highlightColor: palette.accent,
                                          ),
                                        ),
                                      ),
                                    ),
                                    Positioned(
                                      left: 10,
                                      right: 10,
                                      bottom: 10,
                                      child: Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.spaceBetween,
                                        children: [
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 9,
                                              vertical: 3,
                                            ),
                                            decoration: BoxDecoration(
                                              color: palette.hudSurface,
                                              borderRadius:
                                                  BorderRadius.circular(10),
                                              border: Border.all(
                                                color: palette.mutedForeground
                                                    .withValues(alpha: 0.18),
                                              ),
                                            ),
                                            child: Text(
                                              'p. ${pageRef.slice.pageIndex + 1}',
                                              style: TextStyle(
                                                color: palette.foreground,
                                                fontSize: 11,
                                                fontWeight: FontWeight.w700,
                                              ),
                                            ),
                                          ),
                                          if (hasHl)
                                            Container(
                                              width: 8,
                                              height: 8,
                                              decoration: BoxDecoration(
                                                color: palette.accent,
                                                shape: BoxShape.circle,
                                              ),
                                            ),
                                        ],
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        );
                      },
                    ),
            ),

            // Precision scrubber + Open Page button
            if (pages.length > 1)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
                child: SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 3,
                    thumbShape:
                        const RoundSliderThumbShape(enabledThumbRadius: 7),
                    activeTrackColor: palette.accent,
                    inactiveTrackColor:
                        palette.mutedForeground.withValues(alpha: 0.24),
                    thumbColor: palette.accent,
                  ),
                  child: Slider(
                    key: const ValueKey('overview_scrubber_slider'),
                    value: _sliderIndex.clamp(0.0, (pages.length - 1).toDouble()),
                    min: 0.0,
                    max: (pages.length - 1).toDouble(),
                    onChanged: (v) {
                      final target = v.round().clamp(0, pages.length - 1);
                      setState(() {
                        _sliderIndex = v;
                        _focusedIndex = target;
                      });
                      _carouselController.jumpToPage(target);
                    },
                  ),
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 14),
              child: FilledButton(
                key: const ValueKey('overview_jump_btn'),
                style: FilledButton.styleFrom(
                  backgroundColor: palette.accent,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 13),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                onPressed: pages.isEmpty
                    ? null
                    : () {
                        Navigator.of(context).pop();
                        widget.onJumpToVirtualPage(_focusedIndex);
                      },
                child: Text(
                  currentRef == null
                      ? 'Close'
                      : 'Open Page ${currentRef.slice.pageIndex + 1} · ${currentRef.entry.chapter.title}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
