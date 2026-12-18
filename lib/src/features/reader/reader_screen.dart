import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kadambari/src/core/responsive/responsive_layout.dart';
import 'package:kadambari/src/core/theme/reader_theme.dart';
import 'package:kadambari/src/features/library/widgets/global_search_sheet.dart';
import 'package:kadambari/src/features/reader/pagination/models.dart';
import 'package:kadambari/src/features/reader/pagination/paginator.dart';
import 'package:kadambari/src/features/reader/physics/kadambari_page_physics.dart';
import 'package:kadambari/src/features/reader/selection/selection_resolver.dart';
import 'package:kadambari/src/features/reader/selection/selection_toolbar.dart';
import 'package:kadambari/src/features/reader/selection/text_selection_overlay.dart';
import 'package:kadambari/src/features/reader/state/reader_controller.dart';
import 'package:kadambari/src/features/reader/widgets/curl_page_deck.dart';
import 'package:kadambari/src/features/reader/widgets/kadambari_page_painter.dart';
import 'package:kadambari/src/features/reader/widgets/offline_dictionary_sheet.dart';
import 'package:kadambari/src/features/reader/widgets/on_demand_figure_card.dart';
import 'package:kadambari/src/features/reader/widgets/page_scrubber_sheet.dart';
import 'package:kadambari/src/features/reader/widgets/reader_gesture_layer.dart';
import 'package:kadambari/src/features/reader/widgets/typography_sheet.dart';
import 'package:kadambari/src/features/reader/widgets/xray_source_peek_overlay.dart';
import 'package:kadambari/src/features/reflow_studio/reflow_studio_screen.dart';
import 'package:path/path.dart' as p;
import 'package:wakelock_plus/wakelock_plus.dart';

class KadambariReaderScreen extends ConsumerStatefulWidget {
  const KadambariReaderScreen({
    super.key,
    required this.bookId,
    this.initialAnchor,
  });

  final String bookId;
  final ReadingAnchor? initialAnchor;

  @override
  ConsumerState<KadambariReaderScreen> createState() => _KadambariReaderScreenState();
}

class _KadambariReaderScreenState extends ConsumerState<KadambariReaderScreen> {
  static const double _minTopMargin = 56.0;
  static const double _minBottomReserve = 48.0;
  static const double _footerClearance = 40.0;

  late ReaderOpenArgs _openArgs;
  PageController? _pageController;
  ScrollController? _scrollController;
  final Map<int, GlobalKey> _scrollItemKeys = {};
  final ValueNotifier<double?> _hudScrubNotifier = ValueNotifier<double?>(null);

  bool _hudVisible = false;
  bool _initializedOpenArgs = false;
  bool _isSyncingController = false;
  bool _isRebasingScroll = false;
  bool _scrollInitiatedStateUpdate = false;
  int? _deferredRebaseVirtualIndex;

  ActiveTextSelection? _activeSelection;
  int? _selectionVirtualIndex;
  double? _selectionViewportTop;
  ReadingAnchor? _scrubReturnAnchor;
  int? _scrubReturnPageLabel;
  List<_ScrollSliceFrame>? _cachedScrollFrames;
  Object? _cachedScrollKey;

  ReaderController get _controller =>
      ref.read(readerControllerProvider(_openArgs).notifier);

  EdgeInsets _computeReaderInsets(BuildContext context) {
    final viewPad = MediaQuery.viewPaddingOf(context);
    final top = math.max(_minTopMargin, viewPad.top + 18.0);
    final bottomBase = math.max(_minBottomReserve, viewPad.bottom + 8.0);
    return EdgeInsets.fromLTRB(0, top, 0, bottomBase + _footerClearance);
  }

  @override
  void initState() {
    super.initState();
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky));
    _toggleWakelock(true);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_initializedOpenArgs) return;
    _openArgs = ReaderOpenArgs(
      bookId: widget.bookId,
      initialAnchor: widget.initialAnchor,
      initialViewportSize: MediaQuery.sizeOf(context),
      initialContentInsets: _computeReaderInsets(context),
    );
    _initializedOpenArgs = true;
  }

  @override
  void dispose() {
    _pageController?.dispose();
    _scrollController?.dispose();
    _hudScrubNotifier.dispose();
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    _toggleWakelock(false);
    super.dispose();
  }

  void _toggleWakelock(bool enable) {
    try {
      unawaited(enable ? WakelockPlus.enable() : WakelockPlus.disable());
    } on Exception {
      // Platform channel unavailable in widget tests.
    }
  }

  void _withControllerSync(VoidCallback fn) {
    _isSyncingController = true;
    try {
      fn();
    } finally {
      _isSyncingController = false;
    }
  }

  void _clearSelection() => setState(() {
        _activeSelection = null;
        _selectionVirtualIndex = null;
        _selectionViewportTop = null;
      });

  PageController _ensurePageController(int initialPage) =>
      _pageController ??= PageController(initialPage: initialPage);

  ScrollController _ensureScrollController(
    List<_ScrollSliceFrame> frames,
    int initialPage,
  ) {
    if (_scrollController != null) return _scrollController!;
    final offset = frames.isEmpty
        ? 0.0
        : frames[initialPage.clamp(0, frames.length - 1)].startOffset;
    return _scrollController = ScrollController(initialScrollOffset: offset);
  }

  List<_ScrollSliceFrame> _computeScrollFrames(
    ReaderState state,
    double viewportHeight,
  ) {
    final pages = state.virtualPages;
    final key = (
      pages,
      viewportHeight,
      state.contentInsets,
      state.committedTypography.paragraphSpacing,
    );
    if (_cachedScrollFrames != null && _cachedScrollKey == key) {
      return _cachedScrollFrames!;
    }
    final frames = <_ScrollSliceFrame>[];
    var cursor = 0.0;
    for (var i = 0; i < pages.length; i++) {
      final slice = pages[i].slice;
      final dividerH = (i > 0 && slice.pageIndex == 0) ? 44.0 : 0.0;
      var minY = state.contentInsets.top;
      var maxY = minY + 48.0;
      if (slice.elements.isNotEmpty) {
        minY = slice.elements.fold<double>(
          double.infinity,
          (m, e) => math.min(m, e.yOffset),
        );
        maxY = slice.elements.fold<double>(
          0.0,
          (m, e) => math.max(m, e.yOffset + e.height),
        );
      }
      final topTrim = math.max(0.0, minY - 6.0);
      final slotH = math
          .max(48.0, (maxY - topTrim) + state.committedTypography.paragraphSpacing)
          .clamp(48.0, viewportHeight);
      frames.add(
        _ScrollSliceFrame(
          dividerHeight: dividerH,
          topTrim: topTrim,
          slotHeight: slotH,
          startOffset: cursor,
        ),
      );
      cursor += dividerH + slotH;
    }
    _scrollItemKeys.removeWhere((k, _) => k >= pages.length);
    _cachedScrollKey = key;
    return _cachedScrollFrames = frames;
  }

  static int _findActiveScrollIndex(
    List<_ScrollSliceFrame> frames,
    double probeOffset,
  ) {
    var lo = 0;
    var hi = frames.length - 1;
    var best = 0;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (probeOffset >= frames[mid].startOffset) {
        best = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return best;
  }

  void _syncPageController(int targetIndex) {
    final pc = _pageController;
    if (pc != null && pc.hasClients && pc.page?.round() != targetIndex) {
      _withControllerSync(() => pc.jumpToPage(targetIndex));
    }
    final sc = _scrollController;
    final current = ref.read(readerControllerProvider(_openArgs)).valueOrNull;
    if (sc != null && sc.hasClients && current != null) {
      final frames = _computeScrollFrames(current, current.viewportSize.height);
      if (frames.isNotEmpty) {
        final offset = frames[targetIndex.clamp(0, frames.length - 1)]
            .startOffset
            .clamp(sc.position.minScrollExtent, sc.position.maxScrollExtent);
        _withControllerSync(() => sc.jumpTo(offset));
      }
    }
  }

  void _navigateRelative(int delta, ReaderState state) {
    final mode = state.committedTypography.turnMode;
    if (mode == PageTurnMode.scroll) {
      final sc = _scrollController;
      if (sc == null || !sc.hasClients) return;
      if (_hudVisible) setState(() => _hudVisible = false);
      final target = (sc.offset + state.viewportSize.height * 0.72 * delta.sign)
          .clamp(sc.position.minScrollExtent, sc.position.maxScrollExtent);
      unawaited(
        sc.animateTo(
          target,
          duration: const Duration(milliseconds: 240),
          curve: Curves.easeOutCubic,
        ),
      );
      return;
    }

    final pc = _pageController;
    if (pc == null || !pc.hasClients || state.virtualPages.isEmpty) return;
    final target = (state.currentVirtualIndex + delta)
        .clamp(0, state.virtualPages.length - 1);
    if (target == state.currentVirtualIndex) return;
    if (_hudVisible) setState(() => _hudVisible = false);
    switch (mode) {
      case PageTurnMode.instant:
        pc.jumpToPage(target);
      case PageTurnMode.curl:
        unawaited(
          pc.animateToPage(
            target,
            duration: const Duration(milliseconds: 660),
            curve: Curves.easeInOutCubic,
          ),
        );
      case PageTurnMode.slide:
      case PageTurnMode.scroll:
        unawaited(
          pc.animateToPage(
            target,
            duration: const Duration(milliseconds: 240),
            curve: Curves.easeOutCubic,
          ),
        );
    }
  }

  ({int index, VirtualPageRef pageRef, Offset localInSlice, double viewportTop})?
      _resolveInteractionTarget(Offset localPosition, ReaderState state) {
    if (state.committedTypography.turnMode != PageTurnMode.scroll) {
      final pageRef = state.currentPageRef;
      if (pageRef == null) return null;
      return (
        index: state.currentVirtualIndex,
        pageRef: pageRef,
        localInSlice: localPosition,
        viewportTop: 0.0,
      );
    }

    final rootBox = context.findRenderObject() as RenderBox?;
    if (rootBox == null) return null;
    final globalTap = rootBox.localToGlobal(localPosition);
    final frames = _computeScrollFrames(state, state.viewportSize.height);

    for (final entry in _scrollItemKeys.entries) {
      final box = entry.value.currentContext?.findRenderObject() as RenderBox?;
      final idx = entry.key;
      if (box == null ||
          !box.hasSize ||
          !box.attached ||
          idx < 0 ||
          idx >= state.virtualPages.length ||
          idx >= frames.length) {
        continue;
      }
      final frame = frames[idx];
      final top = box.localToGlobal(Offset.zero).dy + frame.dividerHeight;
      if (globalTap.dy >= top && globalTap.dy <= top + frame.slotHeight) {
        final viewportTop =
            box.localToGlobal(Offset(0, frame.dividerHeight), ancestor: rootBox).dy -
                frame.topTrim;
        return (
          index: idx,
          pageRef: state.virtualPages[idx],
          localInSlice: Offset(localPosition.dx, (globalTap.dy - top) + frame.topTrim),
          viewportTop: viewportTop,
        );
      }
    }
    return null;
  }

  bool _handleContentHitTest(Offset localPosition, ReaderState state) {
    if (_activeSelection != null) {
      _clearSelection();
      return true;
    }
    final target = _resolveInteractionTarget(localPosition, state);
    if (target == null) return false;

    final pageRef = target.pageRef;
    final hit = hitTestPageSlice(
      slice: pageRef.slice,
      chapter: pageRef.entry.chapter,
      painterPool: _controller.painterPool,
      localPosition: target.localInSlice,
      viewportWidth: state.viewportSize.width,
    );
    if (hit == null) return false;

    final footnote = hit.footnoteId != null
        ? pageRef.entry.chapter.footnotes[hit.footnoteId!]
        : null;
    if (footnote != null) {
      unawaited(
        _showFootnotePopover(footnote, state.committedTypography.palette),
      );
      return true;
    }

    final tapPoint = SelectionPoint(
      blockId: hit.blockId,
      utf16Offset: hit.utf16Offset,
    );
    for (final hl in pageRef.entry.rawAnnotations) {
      final start = SelectionPoint(
        blockId: hl.startBlockId,
        utf16Offset: hl.startUtf16,
      );
      final end = SelectionPoint(
        blockId: hl.endBlockId,
        utf16Offset: hl.endUtf16,
      );
      if (tapPoint.compareTo(start) >= 0 && tapPoint.compareTo(end) <= 0) {
        setState(() {
          _selectionVirtualIndex = target.index;
          _selectionViewportTop = target.viewportTop;
          _activeSelection = ActiveTextSelection(
            start: start,
            end: end,
            existingAnnotationId: hl.annotationId,
            colorToken: HighlightColorToken.fromToken(hl.colorToken),
            existingNoteMarkdown: hl.noteMarkdown,
          );
        });
        return true;
      }
    }
    return false;
  }

  void _handleLongPressWord(Offset localPosition, ReaderState state) {
    final target = _resolveInteractionTarget(localPosition, state);
    if (target == null) return;
    final wordSelection = SelectionResolver.selectWordAtOffset(
      slice: target.pageRef.slice,
      chapter: target.pageRef.entry.chapter,
      painterPool: _controller.painterPool,
      localPosition: target.localInSlice,
      viewportWidth: state.viewportSize.width,
    );
    if (wordSelection == null) return;

    unawaited(HapticFeedback.mediumImpact());
    setState(() {
      _hudVisible = false;
      _selectionVirtualIndex = target.index;
      _selectionViewportTop = target.viewportTop;
      _activeSelection = wordSelection;
    });
  }

  List<SourceAnchorDto> _resolveSourceAnchors(
    ReaderState state, {
    Offset? tapPosition,
    ActiveTextSelection? selection,
  }) {
    final pageRef = state.currentPageRef;
    final chapter = pageRef?.entry.chapter ?? state.currentChapter.chapter;
    if (selection != null) {
      return SelectionResolver.extractPayload(
        selection: selection,
        chapter: chapter,
      ).sourceAnchors;
    }
    if (pageRef == null) return const [];

    List<SourceAnchorDto> anchorsForBlock(int blockId) {
      for (final b in chapter.blocks) {
        if (b.id == blockId) return b.sourceMap;
      }
      return const [];
    }

    if (tapPosition != null) {
      final hit = hitTestPageSlice(
        slice: pageRef.slice,
        chapter: chapter,
        painterPool: _controller.painterPool,
        localPosition: tapPosition,
        viewportWidth: state.viewportSize.width,
      );
      if (hit != null) {
        final hitAnchors = anchorsForBlock(hit.blockId);
        if (hitAnchors.isNotEmpty) return hitAnchors;
      }
    }

    for (final el in pageRef.slice.elements) {
      final anchors = anchorsForBlock(el.blockId);
      if (anchors.isNotEmpty) return anchors;
    }
    return const [];
  }

  Future<void> _openXRayPeek(
    ReaderState state, {
    Offset? tapPosition,
    ActiveTextSelection? selection,
  }) async {
    if (state.manifest.sourceFormat != BookSourceFormat.pdf) return;
    final anchors = _resolveSourceAnchors(
      state,
      tapPosition: tapPosition,
      selection: selection,
    );
    final fallbackPage = state.currentChapterIndex < state.manifest.chapters.length
        ? state.manifest.chapters[state.currentChapterIndex].startSourcePage
        : 0;
    await showXRaySourcePeekOverlay(
      context: context,
      pdfPath: p.join(state.bookDir, 'source.pdf'),
      initialPageIndex: anchors.isNotEmpty ? anchors.first.page : fallbackPage,
      totalPages: state.manifest.totalSourcePages,
      highlightAnchors: anchors,
      palette: state.committedTypography.palette,
    );
  }

  Future<void> _openInBookSearch(ReaderState state) => showGlobalSearchSheet(
        context: context,
        bookIdFilter: state.manifest.bookId,
        bookTitle: state.manifest.title,
        palette: state.committedTypography.palette,
        onSelectHit: (_, anchor) async {
          final idx = await _controller.jumpToAnchor(anchor);
          if (mounted) {
            setState(() => _hudVisible = false);
            _syncPageController(idx);
          }
        },
      );

  Future<void> _openTocSheet(ReaderState state) {
    final palette = state.committedTypography.palette;
    return showModalBottomSheet<void>(
      context: context,
      backgroundColor: palette.hudSurface,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: KadambariResponsive.sheetConstraints(),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(ctx).height * 0.72,
          ),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
            children: [
              Text(
                'Table of Contents',
                style: TextStyle(
                  color: palette.foreground,
                  fontSize: 18,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 10),
              for (final ch in state.manifest.chapters)
                ListTile(
                  dense: true,
                  title: Text(
                    ch.title,
                    style: TextStyle(
                      color: ch.chapterIndex == state.currentChapterIndex
                          ? palette.accent
                          : palette.foreground,
                      fontWeight: ch.chapterIndex == state.currentChapterIndex
                          ? FontWeight.w700
                          : FontWeight.w500,
                    ),
                  ),
                  trailing: Text(
                    'p. ${ch.startSourcePage + 1}',
                    style: TextStyle(
                      color: palette.mutedForeground,
                      fontSize: 12,
                      fontFeatures: KadambariResponsive.tabularFigures,
                    ),
                  ),
                  onTap: () async {
                    Navigator.of(ctx).pop();
                    final idx = await _controller.jumpToAnchor(
                      ReadingAnchor(chapterIndex: ch.chapterIndex, blockId: 0),
                    );
                    if (mounted) {
                      setState(() => _hudVisible = false);
                      _syncPageController(idx);
                    }
                  },
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _openReflowStudio(ReaderState state) async {
    if (state.manifest.sourceFormat != BookSourceFormat.pdf) return;
    final result = await Navigator.of(context).push<ReflowStudioResult>(
      MaterialPageRoute<ReflowStudioResult>(
        builder: (_) => ReflowStudioScreen(
          bookId: state.manifest.bookId,
          booksRootDir: p.dirname(state.bookDir),
          pdfPath: p.join(state.bookDir, 'source.pdf'),
          totalSourcePages: state.manifest.totalSourcePages,
          initialConfig: state.manifest.reflowConfig,
          palette: state.committedTypography.palette,
        ),
      ),
    );
    if (result == null || !mounted) return;
    final newIdx = await _controller.reloadAfterReflow();
    if (!mounted) return;
    _syncPageController(newIdx);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Re-reflowed (rev ${result.newRevision}) in ${result.elapsedMs}ms',
        ),
      ),
    );
  }

  Future<void> _showFootnotePopover(
    FootnotePayloadDto footnote,
    KadambariThemePalette palette,
  ) =>
      showModalBottomSheet<void>(
        context: context,
        backgroundColor: palette.hudSurface,
        isScrollControlled: true,
        useSafeArea: true,
        constraints: KadambariResponsive.sheetConstraints(),
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        builder: (ctx) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: palette.footnotePill,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        'Note ${footnote.marker}',
                        style: TextStyle(
                          color: palette.accent,
                          fontWeight: FontWeight.w700,
                          fontSize: 12,
                        ),
                      ),
                    ),
                    Text(
                      'Source p. ${footnote.sourcePage + 1}',
                      style: TextStyle(
                        color: palette.mutedForeground,
                        fontSize: 12,
                        fontFeatures: KadambariResponsive.tabularFigures,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Text(
                  footnote.text,
                  style: TextStyle(
                    color: palette.foreground,
                    fontSize: 15,
                    height: 1.5,
                  ),
                ),
              ],
            ),
          ),
        ),
      );

  Future<void> _jumpToVirtualPageFromScrubber(
    int targetVirtualIndex,
    ReaderState state,
  ) async {
    final pages = state.virtualPages;
    if (pages.isEmpty) return;
    final clamped = targetVirtualIndex.clamp(0, pages.length - 1);
    if (_scrubReturnAnchor == null && clamped != state.currentVirtualIndex) {
      _scrubReturnAnchor = state.currentAnchor;
      _scrubReturnPageLabel = state.currentChapterPageNumber;
    }
    _syncPageController(clamped);
    final rebased = await _controller.onVirtualPageSettled(clamped);
    if (rebased != null && mounted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _syncPageController(rebased);
      });
    }
  }

  Future<void> _openTypographySheet(ReaderState state) async {
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black.withValues(alpha: 0.12),
      isScrollControlled: true,
      useSafeArea: true,
      constraints: KadambariResponsive.sheetConstraints(),
      builder: (_) => KadambariTypographySheet(
        initialSettings: state.committedTypography,
        onDragStart: _controller.beginTypographyScrub,
        onLiveChanged: _controller.updateLiveTypographyPreview,
        onCommitted: (next) async {
          final targetIdx = await _controller.commitTypography(next);
          if (targetIdx != null && mounted) _syncPageController(targetIdx);
        },
      ),
    );
    final latest = ref.read(readerControllerProvider(_openArgs)).valueOrNull;
    if (latest != null && latest.isScrubbingTypography) {
      final targetIdx =
          await _controller.commitTypography(latest.livePreviewTypography);
      if (targetIdx != null && mounted) _syncPageController(targetIdx);
    }
  }

  Future<void> _onVirtualPageIndexChanged(int index) async {
    if (_isSyncingController) return;
    final curState = ref.read(readerControllerProvider(_openArgs)).valueOrNull;
    final pc = _pageController;
    final isMidGlide = pc != null &&
        pc.hasClients &&
        pc.position.isScrollingNotifier.value;
    final crossesChapter = curState != null &&
        index >= 0 &&
        index < curState.virtualPages.length &&
        curState.virtualPages[index].slice.chapterIndex !=
            curState.currentChapterIndex;
    if (crossesChapter && isMidGlide) {
      _deferredRebaseVirtualIndex = index;
      return;
    }
    _deferredRebaseVirtualIndex = null;
    final rebased = await _controller.onVirtualPageSettled(index);
    if (rebased != null && mounted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _syncPageController(rebased);
      });
    }
  }

  Future<void> _flushDeferredPageRebase() async {
    final pending = _deferredRebaseVirtualIndex;
    if (pending == null) return;
    _deferredRebaseVirtualIndex = null;
    final rebased = await _controller.onVirtualPageSettled(pending);
    if (rebased != null && mounted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _syncPageController(rebased);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<AsyncValue<ReaderState>>(
      readerControllerProvider(_openArgs),
      (prev, next) {
        final nextVal = next.valueOrNull;
        if (nextVal == null) return;
        final prevVal = prev?.valueOrNull;
        final mode = nextVal.committedTypography.turnMode;
        if (mode == PageTurnMode.scroll) {
          if (_scrollInitiatedStateUpdate) return;
          final modeSwitched = prevVal?.committedTypography.turnMode != mode;
          if (prevVal == null || modeSwitched) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) _syncPageController(nextVal.currentVirtualIndex);
            });
            return;
          }
          // Preserve exact visual pixel scroll offset when prevChapter prepends above.
          if (prevVal.prevChapter == null &&
              nextVal.prevChapter != null &&
              nextVal.prevChapter!.pages.isNotEmpty) {
            final sc = _scrollController;
            if (sc != null && sc.hasClients) {
              final frames = _computeScrollFrames(
                nextVal,
                nextVal.viewportSize.height,
              );
              final prependedCount = nextVal.prevChapter!.pages.length;
              if (prependedCount < frames.length) {
                final shiftY = frames[prependedCount].startOffset;
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (mounted && sc.hasClients) {
                    _withControllerSync(
                      () => sc.jumpTo(
                        (sc.offset + shiftY).clamp(
                          sc.position.minScrollExtent,
                          sc.position.maxScrollExtent,
                        ),
                      ),
                    );
                  }
                });
              }
            }
          }
          return;
        }
        if (prevVal == null ||
            prevVal.currentVirtualIndex != nextVal.currentVirtualIndex ||
            prevVal.virtualPages.length != nextVal.virtualPages.length ||
            prevVal.committedTypography.turnMode != mode) {
          final pc = _pageController;
          final isAlreadyOnTarget = pc != null &&
              pc.hasClients &&
              pc.page?.round() == nextVal.currentVirtualIndex &&
              prevVal?.virtualPages.length == nextVal.virtualPages.length &&
              prevVal?.committedTypography.turnMode == mode;
          if (isAlreadyOnTarget) return;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _syncPageController(nextVal.currentVirtualIndex);
          });
        }
      },
    );

    final asyncState = ref.watch(readerControllerProvider(_openArgs));
    final themePalette = ref.watch(typographyProvider).palette;

    return Scaffold(
      backgroundColor: themePalette.background,
      body: LayoutBuilder(
        builder: (context, constraints) {
          final size = Size(constraints.maxWidth, constraints.maxHeight);
          return asyncState.when(
            loading: () => Center(
              child: CircularProgressIndicator(color: themePalette.accent),
            ),
            error: (err, _) => Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Text(
                  'Unable to open book: $err',
                  style: TextStyle(color: themePalette.foreground),
                  textAlign: TextAlign.center,
                ),
              ),
            ),
            data: (state) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (!mounted) return;
                final latestInsets = _computeReaderInsets(context);
                if ((state.viewportSize.width - size.width).abs() > 1.0 ||
                    (state.viewportSize.height - size.height).abs() > 1.0 ||
                    (state.contentInsets.top - latestInsets.top).abs() > 1.0 ||
                    (state.contentInsets.bottom - latestInsets.bottom).abs() >
                        1.0) {
                  unawaited(
                    _controller.updateViewportSize(size, latestInsets).then(
                      (rebased) {
                        if (rebased != null && mounted) {
                          _syncPageController(rebased);
                        }
                      },
                    ),
                  );
                }
              });

              final palette = state.livePreviewTypography.palette;
              final turnMode = state.committedTypography.turnMode;
              final selectionRef = (_selectionVirtualIndex != null &&
                      _selectionVirtualIndex! >= 0 &&
                      _selectionVirtualIndex! < state.virtualPages.length)
                  ? state.virtualPages[_selectionVirtualIndex!]
                  : state.currentPageRef;

              return Stack(
                children: [
                  ReaderGestureLayer(
                    isHudVisible: _hudVisible,
                    isRtl: state.isRtl,
                    onTryContentHitTest: (pos) =>
                        _handleContentHitTest(pos, state),
                    onToggleHud: () =>
                        setState(() => _hudVisible = !_hudVisible),
                    onPreviousPage: () => _navigateRelative(-1, state),
                    onNextPage: () => _navigateRelative(1, state),
                    onLongPressWord: (pos) => _handleLongPressWord(pos, state),
                    onXRaySourcePeek: (midpoint) => unawaited(
                      _openXRayPeek(state, tapPosition: midpoint),
                    ),
                    child: _buildReaderViewport(state, palette, size, turnMode),
                  ),
                  if (!state.isScrubbingTypography && _activeSelection == null)
                    _buildReadingFooter(state, palette),
                  if (state.scrub case ActiveScrub(
                    :final preview,
                    :final lockedAnchor
                  ))
                    Positioned.fill(
                      child: IgnorePointer(
                        child: AnchorPreviewViewport(
                          chapter: state.currentChapter.chapter,
                          lockedAnchor: lockedAnchor,
                          settings: preview,
                          width: size.width,
                          height: size.height,
                          topPadding: state.contentInsets.top,
                          textDirection: state.manifest
                                  .resolveIsRtl(preview.directionMode)
                              ? TextDirection.rtl
                              : TextDirection.ltr,
                        ),
                      ),
                    ),
                  if (_activeSelection != null && selectionRef != null)
                    _buildSelectionOverlay(
                      state,
                      selectionRef,
                      palette,
                      size,
                      turnMode,
                    ),
                  _FloatingGlassHud(
                    visible: _hudVisible &&
                        !state.isScrubbingTypography &&
                        _activeSelection == null,
                    state: state,
                    palette: palette,
                    scrubListenable: _hudScrubNotifier,
                    returnPageLabel: _scrubReturnPageLabel,
                    onBack: () => unawaited(Navigator.of(context).maybePop()),
                    onOpenToc: () => unawaited(_openTocSheet(state)),
                    onOpenSearch: () => unawaited(_openInBookSearch(state)),
                    onOpenReflow:
                        state.manifest.sourceFormat == BookSourceFormat.pdf
                            ? () => unawaited(_openReflowStudio(state))
                            : null,
                    onOpenXRay:
                        state.manifest.sourceFormat == BookSourceFormat.pdf
                            ? () => unawaited(_openXRayPeek(state))
                            : null,
                    onOpenTypography: () =>
                        unawaited(_openTypographySheet(state)),
                    onScrubChanged: (v) => _hudScrubNotifier.value = v,
                    onScrubCommitted: (v) async {
                      _hudScrubNotifier.value = null;
                      await _jumpToVirtualPageFromScrubber(v.round(), state);
                    },
                    onReturnToOrigin: _scrubReturnAnchor == null
                        ? null
                        : () async {
                            final anchor = _scrubReturnAnchor!;
                            setState(() {
                              _scrubReturnAnchor = null;
                              _scrubReturnPageLabel = null;
                            });
                            final idx = await _controller.jumpToAnchor(anchor);
                            if (mounted) _syncPageController(idx);
                          },
                  ),
                ],
              );
            },
          );
        },
      ),
    );
  }

  Widget _buildReaderViewport(
    ReaderState state,
    KadambariThemePalette palette,
    Size viewportSize,
    PageTurnMode turnMode,
  ) {
    Widget buildPage(BuildContext _, int index) => _KadambariRenderedPage(
          pageRef: state.virtualPages[index],
          bookId: state.manifest.bookId,
          bookDir: state.bookDir,
          painterPool: _controller.painterPool,
          palette: palette,
          viewportWidth: viewportSize.width,
        );

    final locked = _activeSelection != null;
    switch (turnMode) {
      case PageTurnMode.scroll:
        final frames = _computeScrollFrames(state, viewportSize.height);
        final sc = _ensureScrollController(frames, state.currentVirtualIndex);
        return _buildScrollReaderView(
          state: state,
          frames: frames,
          scrollController: sc,
          palette: palette,
          viewportSize: viewportSize,
        );
      case PageTurnMode.curl:
        return NotificationListener<ScrollNotification>(
          onNotification: (n) {
            if (n is ScrollStartNotification && _hudVisible && mounted) {
              setState(() => _hudVisible = false);
            } else if (n is ScrollEndNotification) {
              unawaited(_flushDeferredPageRebase());
            }
            return false;
          },
          child: CurlPageDeck(
            controller: _ensurePageController(state.currentVirtualIndex),
            itemCount: state.virtualPages.length,
            isRtl: state.isRtl,
            physics: locked
                ? const NeverScrollableScrollPhysics()
                : const KadambariCurlPhysics(),
            palette: palette,
            onPageChanged: _onVirtualPageIndexChanged,
            pageBuilder: buildPage,
          ),
        );
      case PageTurnMode.instant:
      case PageTurnMode.slide:
        return NotificationListener<ScrollNotification>(
          onNotification: (n) {
            if (n is ScrollStartNotification && _hudVisible && mounted) {
              setState(() => _hudVisible = false);
            } else if (n is ScrollEndNotification) {
              unawaited(_flushDeferredPageRebase());
            }
            return false;
          },
          child: PageView.builder(
            controller: _ensurePageController(state.currentVirtualIndex),
            reverse: state.isRtl,
            physics: locked
                ? const NeverScrollableScrollPhysics()
                : (turnMode == PageTurnMode.instant
                    ? const ClampingScrollPhysics()
                    : const KadambariPagePhysics()),
            itemCount: state.virtualPages.length,
            onPageChanged: _onVirtualPageIndexChanged,
            itemBuilder: (ctx, i) => RepaintBoundary(child: buildPage(ctx, i)),
          ),
        );
    }
  }

  Widget _buildReadingFooter(ReaderState state, KadambariThemePalette palette) {
    final scaler = KadambariResponsive.clampedChromeScaler(context);
    final textStyle = TextStyle(
      color: palette.mutedForeground,
      fontSize: 11,
      fontWeight: FontWeight.w500,
      fontFeatures: KadambariResponsive.tabularFigures,
    );
    return Positioned(
      left: state.committedTypography.horizontalMargin,
      right: state.committedTypography.horizontalMargin,
      bottom: math.max(8.0, state.contentInsets.bottom - _footerClearance),
      child: Row(
        children: [
          Expanded(
            child: IgnorePointer(
              child: Text(
                '${state.minutesLeftInChapter} min left in chapter',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textScaler: scaler,
                style: textStyle,
              ),
            ),
          ),
          Tooltip(
            message: _hudVisible ? 'Hide controls' : 'Show controls',
            child: InkWell(
              key: const ValueKey('reader_hud_toggle_btn'),
              onTap: () => setState(() => _hudVisible = !_hudVisible),
              borderRadius: BorderRadius.circular(16),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: _hudVisible
                        ? palette.accent.withValues(alpha: 0.16)
                        : palette.hudSurface.withValues(alpha: 0.72),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: (_hudVisible
                              ? palette.accent
                              : palette.mutedForeground)
                          .withValues(alpha: _hudVisible ? 0.45 : 0.24),
                    ),
                  ),
                  child: Icon(
                    _hudVisible
                        ? Icons.close_rounded
                        : Icons.more_horiz_rounded,
                    size: 16,
                    color: _hudVisible
                        ? palette.accent
                        : palette.mutedForeground,
                  ),
                ),
              ),
            ),
          ),
          Expanded(
            child: IgnorePointer(
              child: Text(
                '${state.currentChapterPageNumber}/${state.currentChapterTotalPages} · ${(state.bookProgressRatio * 100).round()}%',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.end,
                textScaler: scaler,
                style: textStyle,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSelectionOverlay(
    ReaderState state,
    VirtualPageRef selectionRef,
    KadambariThemePalette palette,
    Size viewportSize,
    PageTurnMode turnMode,
  ) =>
      Positioned(
        left: 0,
        right: 0,
        top: turnMode == PageTurnMode.scroll ? (_selectionViewportTop ?? 0.0) : 0.0,
        height: viewportSize.height,
        child: KadambariTextSelectionOverlay(
          selection: _activeSelection!,
          slice: selectionRef.slice,
          chapter: selectionRef.entry.chapter,
          painterPool: _controller.painterPool,
          palette: palette,
          viewportWidth: viewportSize.width,
          viewportHeight: viewportSize.height,
          onSelectionChanged: (next) => setState(() => _activeSelection = next),
          onSelectHighlightColor: (color) async {
            final sel = _activeSelection;
            if (sel == null) return;
            await _controller.saveHighlightAnnotation(
              selection: sel,
              color: color,
              noteMarkdown: sel.existingNoteMarkdown,
              chapterIndexOverride: selectionRef.entry.chapter.chapterIndex,
            );
            if (mounted) _clearSelection();
          },
          onDeleteHighlight: _activeSelection!.isExistingHighlight
              ? () async {
                  await _controller.deleteHighlightAnnotation(
                    _activeSelection!.existingAnnotationId!,
                    chapterIndexOverride:
                        selectionRef.entry.chapter.chapterIndex,
                  );
                  if (mounted) _clearSelection();
                }
              : null,
          onOpenNote: () async {
            final sel = _activeSelection;
            if (sel == null) return;
            final payload = SelectionResolver.extractPayload(
              selection: sel,
              chapter: selectionRef.entry.chapter,
            );
            final noteResult = await showHighlightNoteSheet(
              context: context,
              palette: palette,
              quotedText: payload.quotedText,
              initialColor: sel.colorToken,
              initialNoteMarkdown: sel.existingNoteMarkdown,
            );
            if (noteResult == null) return;
            await _controller.saveHighlightAnnotation(
              selection: sel,
              color: noteResult.color,
              noteMarkdown: noteResult.noteMarkdown,
              chapterIndexOverride: selectionRef.entry.chapter.chapterIndex,
            );
            if (mounted) _clearSelection();
          },
          onDefineWord: (word) => showOfflineDictionarySheet(
            context: context,
            word: word,
            palette: palette,
          ),
          onCopy: () {
            final sel = _activeSelection;
            if (sel == null) return;
            final payload = SelectionResolver.extractPayload(
              selection: sel,
              chapter: selectionRef.entry.chapter,
            );
            unawaited(
              Clipboard.setData(ClipboardData(text: payload.quotedText)),
            );
            _clearSelection();
          },
          onSourcePeek: state.manifest.sourceFormat == BookSourceFormat.pdf
              ? () {
                  final sel = _activeSelection;
                  _clearSelection();
                  if (sel != null) {
                    unawaited(_openXRayPeek(state, selection: sel));
                  }
                }
              : null,
          onDismiss: _clearSelection,
        ),
      );

  Widget _buildScrollReaderView({
    required ReaderState state,
    required List<_ScrollSliceFrame> frames,
    required ScrollController scrollController,
    required KadambariThemePalette palette,
    required Size viewportSize,
  }) =>
      NotificationListener<ScrollNotification>(
        onNotification: (notification) {
          if (notification is ScrollStartNotification && _hudVisible && mounted) {
            setState(() => _hudVisible = false);
          }
          if (_isSyncingController || _isRebasingScroll || frames.isEmpty) {
            return false;
          }
          if (notification is! ScrollEndNotification) {
            return false;
          }
          final visibleH = math.max(
            120.0,
            viewportSize.height - state.contentInsets.vertical,
          );
          final activeIdx = _findActiveScrollIndex(
            frames,
            scrollController.offset + visibleH * 0.25,
          );

          final delta = scrollController.offset - frames[activeIdx].startOffset;
          _isRebasingScroll = true;
          _scrollInitiatedStateUpdate = true;
          unawaited(
            _controller.onVirtualPageSettled(activeIdx).then((rebased) {
              if (rebased == null || !mounted || !scrollController.hasClients) {
                return;
              }
              final latest =
                  ref.read(readerControllerProvider(_openArgs)).valueOrNull;
              if (latest == null) return;
              final newFrames =
                  _computeScrollFrames(latest, viewportSize.height);
              if (rebased < newFrames.length) {
                final nextOff = (newFrames[rebased].startOffset + delta).clamp(
                  scrollController.position.minScrollExtent,
                  scrollController.position.maxScrollExtent,
                );
                _withControllerSync(() => scrollController.jumpTo(nextOff));
              }
            }).whenComplete(() {
              _isRebasingScroll = false;
              _scrollInitiatedStateUpdate = false;
            }),
          );
          return false;
        },
        child: Padding(
          padding: EdgeInsets.only(
            top: state.contentInsets.top,
            bottom: math.max(40.0, state.contentInsets.bottom - 8.0),
          ),
          child: ClipRect(
            child: ListView.builder(
              key: const ValueKey('reader_vertical_scroll_list'),
              controller: scrollController,
              scrollCacheExtent: const ScrollCacheExtent.viewport(1.2),
              physics: _activeSelection != null
                  ? const NeverScrollableScrollPhysics()
                  : const BouncingScrollPhysics(
                      parent: AlwaysScrollableScrollPhysics(),
                    ),
              padding: const EdgeInsets.only(top: 4, bottom: 28),
              itemCount: state.virtualPages.length,
              itemBuilder: (_, index) {
                final pageRef = state.virtualPages[index];
                final frame = frames[index];
                return KeyedSubtree(
                  key: _scrollItemKeys.putIfAbsent(index, GlobalKey.new),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (frame.dividerHeight > 0)
                        _ChapterScrollDivider(
                          title: pageRef.entry.chapter.title,
                          height: frame.dividerHeight,
                          margin: state.committedTypography.horizontalMargin,
                          palette: palette,
                        ),
                      SizedBox(
                        height: frame.slotHeight,
                        child: ClipRect(
                          child: OverflowBox(
                            alignment: Alignment.topCenter,
                            minHeight: viewportSize.height,
                            maxHeight: viewportSize.height,
                            child: Transform.translate(
                              offset: Offset(0, -frame.topTrim),
                              child: SizedBox(
                                width: viewportSize.width,
                                height: viewportSize.height,
                                child: RepaintBoundary(
                                  child: _KadambariRenderedPage(
                                    pageRef: pageRef,
                                    bookId: state.manifest.bookId,
                                    bookDir: state.bookDir,
                                    painterPool: _controller.painterPool,
                                    palette: palette,
                                    viewportWidth: viewportSize.width,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      );
}

@immutable
class _ScrollSliceFrame {
  const _ScrollSliceFrame({
    required this.dividerHeight,
    required this.topTrim,
    required this.slotHeight,
    required this.startOffset,
  });

  final double dividerHeight;
  final double topTrim;
  final double slotHeight;
  final double startOffset;
}

class _ChapterScrollDivider extends StatelessWidget {
  const _ChapterScrollDivider({
    required this.title,
    required this.height,
    required this.margin,
    required this.palette,
  });

  final String title;
  final double height;
  final double margin;
  final KadambariThemePalette palette;

  @override
  Widget build(BuildContext context) {
    final line = Divider(color: palette.mutedForeground.withValues(alpha: 0.2));
    return Container(
      height: height,
      padding: EdgeInsets.symmetric(horizontal: margin),
      alignment: Alignment.centerLeft,
      child: Row(
        children: [
          Expanded(child: line),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Text(
              title,
              style: TextStyle(
                color: palette.accent,
                fontSize: 11,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          Expanded(child: line),
        ],
      ),
    );
  }
}

class _KadambariRenderedPage extends StatelessWidget {
  const _KadambariRenderedPage({
    required this.pageRef,
    required this.bookId,
    required this.bookDir,
    required this.painterPool,
    required this.palette,
    required this.viewportWidth,
  });

  final VirtualPageRef pageRef;
  final String bookId;
  final String bookDir;
  final TextPainterPool painterPool;
  final KadambariThemePalette palette;
  final double viewportWidth;

  @override
  Widget build(BuildContext context) {
    final slice = pageRef.slice;
    return Container(
      color: palette.background,
      child: Stack(
        fit: StackFit.expand,
        children: [
          CustomPaint(
            painter: KadambariPagePainter(
              slice: slice,
              chapter: pageRef.entry.chapter,
              painterPool: painterPool,
              highlights: pageRef.entry.highlights,
            ),
          ),
          for (final vis in slice.elements.whereType<VisualBlockSlice>())
            Positioned(
              left: vis.insetLeft,
              top: vis.yOffset,
              width: (viewportWidth - vis.insetLeft * 2).clamp(20.0, 2000.0),
              height: vis.height,
              child: switch (vis.block) {
                HybridFigureBlock() => OnDemandFigureCard(
                    bookId: bookId,
                    bookDir: bookDir,
                    pdfPath: p.join(bookDir, 'source.pdf'),
                    block: vis.block as HybridFigureBlock,
                    palette: palette,
                  ),
                SceneBreakBlock(:final glyph) => Center(
                    child: Text(
                      glyph ?? '*  *  *',
                      style: TextStyle(
                        color: palette.mutedForeground,
                        fontSize: 16,
                        letterSpacing: 3.0,
                      ),
                    ),
                  ),
                _ => const SizedBox.shrink(),
              },
            ),
        ],
      ),
    );
  }
}

class _HudGlassBar extends StatelessWidget {
  const _HudGlassBar({
    required this.visible,
    required this.isTop,
    required this.padding,
    required this.minHeight,
    required this.palette,
    required this.child,
  });

  final bool visible;
  final bool isTop;
  final EdgeInsets padding;
  final double minHeight;
  final KadambariThemePalette palette;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final surface = Container(
      constraints: BoxConstraints(minHeight: minHeight),
      padding: EdgeInsets.symmetric(
        horizontal: isTop ? 6 : 16,
        vertical: isTop ? 4 : 6,
      ),
      color: palette.hudSurface,
      child: child,
    );
    return Positioned(
      top: isTop ? 0 : null,
      bottom: isTop ? null : 0,
      left: 0,
      right: 0,
      child: AnimatedSlide(
        offset: visible ? Offset.zero : Offset(0, isTop ? -1.2 : 1.2),
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        child: AnimatedOpacity(
          opacity: visible ? 1.0 : 0.0,
          duration: const Duration(milliseconds: 180),
          child: IgnorePointer(
            ignoring: !visible,
            child: KadambariConstrainedBody(
              maxWidth: 680,
              child: Padding(
                padding: padding,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(18),
                  child: visible
                      ? BackdropFilter(
                          filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
                          child: surface,
                        )
                      : surface,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _FloatingGlassHud extends StatelessWidget {
  const _FloatingGlassHud({
    required this.visible,
    required this.state,
    required this.palette,
    required this.scrubListenable,
    required this.returnPageLabel,
    required this.onBack,
    required this.onOpenToc,
    required this.onOpenSearch,
    required this.onOpenReflow,
    required this.onOpenXRay,
    required this.onOpenTypography,
    required this.onScrubChanged,
    required this.onScrubCommitted,
    this.onReturnToOrigin,
  });

  final bool visible;
  final ReaderState state;
  final KadambariThemePalette palette;
  final ValueListenable<double?> scrubListenable;
  final int? returnPageLabel;
  final VoidCallback onBack;
  final VoidCallback onOpenToc;
  final VoidCallback onOpenSearch;
  final VoidCallback? onOpenReflow;
  final VoidCallback? onOpenXRay;
  final VoidCallback onOpenTypography;
  final ValueChanged<double> onScrubChanged;
  final ValueChanged<double> onScrubCommitted;
  final VoidCallback? onReturnToOrigin;

  Widget _hudIcon({
    Key? key,
    required IconData icon,
    required String tooltip,
    required VoidCallback onPressed,
    Color? color,
  }) =>
      IconButton(
        key: key,
        constraints: const BoxConstraints(minWidth: 40, minHeight: 44),
        padding: EdgeInsets.zero,
        icon: Icon(icon, color: color ?? palette.foreground, size: 21),
        tooltip: tooltip,
        onPressed: onPressed,
      );

  @override
  Widget build(BuildContext context) {
    final pages = state.virtualPages;
    final maxIdx = math.max(0, pages.length - 1);
    final bottomReserve = math.max(48.0, state.contentInsets.bottom - 2.0);
    final topActions = <Widget>[
      _hudIcon(
        icon: Icons.toc_rounded,
        tooltip: 'Table of Contents',
        onPressed: onOpenToc,
      ),
      _hudIcon(
        icon: Icons.search_rounded,
        tooltip: 'Search Book',
        onPressed: onOpenSearch,
      ),
      if (onOpenReflow != null)
        _hudIcon(
          key: const ValueKey('hud_reflow_btn'),
          icon: Icons.tune_rounded,
          tooltip: 'Reflow Studio',
          onPressed: onOpenReflow!,
        ),
      if (onOpenXRay != null)
        _hudIcon(
          icon: Icons.layers_outlined,
          tooltip: 'X-Ray Source Peek',
          onPressed: onOpenXRay!,
          color: palette.accent,
        ),
    ];

    return ValueListenableBuilder<double?>(
      valueListenable: scrubListenable,
      builder: (context, scrubValue, _) {
        final activeIdx = (scrubValue ?? state.currentVirtualIndex.toDouble())
            .round()
            .clamp(0, maxIdx);
        final previewRef = pages.isEmpty ? null : pages[activeIdx];
        return Stack(
          children: [
            _HudGlassBar(
              visible: visible,
              isTop: true,
              minHeight: 54,
              palette: palette,
              padding: EdgeInsets.fromLTRB(
                12,
                math.max(12.0, MediaQuery.viewPaddingOf(context).top + 6.0),
                12,
                0,
              ),
              child: Row(
                children: [
                  _hudIcon(
                    icon: Icons.arrow_back_ios_new_rounded,
                    tooltip: 'Back',
                    onPressed: onBack,
                  ),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          state.currentChapter.chapter.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: palette.foreground,
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          state.manifest.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: palette.mutedForeground,
                            fontSize: 11,
                          ),
                        ),
                      ],
                    ),
                  ),
                  ...topActions,
                ],
              ),
            ),
            if (visible && scrubValue != null && previewRef != null)
              Positioned(
                left: 16,
                right: 16,
                bottom: bottomReserve + 96,
                child: IgnorePointer(
                  child: KadambariConstrainedBody(
                    maxWidth: 560,
                    child: _ScrubExcerptBubble(
                      previewRef: previewRef,
                      palette: palette,
                    ),
                  ),
                ),
              ),
            _HudGlassBar(
              visible: visible,
              isTop: false,
              minHeight: pages.length > 1 ? 86 : 58,
              palette: palette,
              padding: EdgeInsets.fromLTRB(12, 0, 12, bottomReserve),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  if (pages.length > 1)
                    SizedBox(
                      height: 28,
                      child: SliderTheme(
                        data: SliderTheme.of(context).copyWith(
                          trackHeight: 2.5,
                          thumbShape: const RoundSliderThumbShape(
                            enabledThumbRadius: 6,
                          ),
                          overlayShape: const RoundSliderOverlayShape(
                            overlayRadius: 14,
                          ),
                          activeTrackColor: palette.accent,
                          inactiveTrackColor:
                              palette.mutedForeground.withValues(alpha: 0.24),
                          thumbColor: palette.accent,
                        ),
                        child: Directionality(
                          textDirection: state.textDirection,
                          child: Slider(
                            key: const ValueKey('hud_page_scrubber'),
                            value: (scrubValue ??
                                    state.currentVirtualIndex.toDouble())
                                .clamp(0.0, maxIdx.toDouble()),
                            max: maxIdx.toDouble(),
                            onChanged: onScrubChanged,
                            onChangeEnd: onScrubCommitted,
                          ),
                        ),
                      ),
                    ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Chapter ${state.currentChapterIndex + 1} of ${state.manifest.chapters.length}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: palette.foreground,
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                fontFeatures: KadambariResponsive.tabularFigures,
                              ),
                            ),
                            Text(
                              '${(state.bookProgressRatio * 100).round()}% read · ${state.minutesLeftInChapter} min left',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: palette.mutedForeground,
                                fontSize: 11,
                                fontFeatures: KadambariResponsive.tabularFigures,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (onReturnToOrigin != null && returnPageLabel != null)
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: ActionChip(
                            key: const ValueKey('hud_return_origin_chip'),
                            visualDensity: VisualDensity.compact,
                            avatar: Icon(
                              Icons.undo_rounded,
                              size: 14,
                              color: palette.accent,
                            ),
                            label: Text(
                              'p. $returnPageLabel',
                              style: TextStyle(
                                color: palette.accent,
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            onPressed: onReturnToOrigin,
                          ),
                        ),
                      FilledButton.tonalIcon(
                        onPressed: onOpenTypography,
                        style: FilledButton.styleFrom(
                          backgroundColor:
                              palette.accent.withValues(alpha: 0.16),
                          foregroundColor: palette.accent,
                          visualDensity: VisualDensity.compact,
                        ),
                        icon: const Icon(Icons.text_fields_rounded, size: 17),
                        label: const Text('Aa'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

class _ScrubExcerptBubble extends StatelessWidget {
  const _ScrubExcerptBubble({
    required this.previewRef,
    required this.palette,
  });

  final VirtualPageRef previewRef;
  final KadambariThemePalette palette;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: palette.hudSurface.withValues(alpha: 0.98),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: palette.accent.withValues(alpha: 0.35)),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.22),
              blurRadius: 18,
              offset: const Offset(0, 6),
            ),
          ],
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(
                    previewRef.entry.chapter.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: palette.accent,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  'Page ${previewRef.slice.pageIndex + 1} / ${previewRef.entry.pages.length}',
                  style: TextStyle(
                    color: palette.foreground,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              buildPageSliceExcerpt(previewRef),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: palette.mutedForeground,
                fontSize: 12.5,
                height: 1.4,
              ),
            ),
          ],
        ),
      );
}
