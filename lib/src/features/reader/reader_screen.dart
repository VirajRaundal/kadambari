import 'dart:async';
import 'dart:math' as math;
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:vellum/src/core/theme/reader_theme.dart';
import 'package:vellum/src/features/library/widgets/global_search_sheet.dart';
import 'package:vellum/src/features/reader/pagination/models.dart';
import 'package:vellum/src/features/reader/pagination/paginator.dart';
import 'package:vellum/src/features/reader/physics/vellum_page_physics.dart';
import 'package:vellum/src/features/reader/selection/selection_resolver.dart';
import 'package:vellum/src/features/reader/selection/selection_toolbar.dart';
import 'package:vellum/src/features/reader/selection/text_selection_overlay.dart';
import 'package:vellum/src/features/reader/state/reader_controller.dart';
import 'package:vellum/src/features/reader/widgets/offline_dictionary_sheet.dart';
import 'package:vellum/src/features/reader/widgets/on_demand_figure_card.dart';
import 'package:vellum/src/features/reader/widgets/page_scrubber_sheet.dart';
import 'package:vellum/src/features/reader/widgets/reader_gesture_layer.dart';
import 'package:vellum/src/features/reader/widgets/typography_sheet.dart';
import 'package:vellum/src/features/reader/widgets/vellum_page_painter.dart';
import 'package:vellum/src/features/reader/widgets/xray_source_peek_overlay.dart';
import 'package:vellum/src/features/reflow_studio/models/reflow_config_dto.dart';
import 'package:vellum/src/features/reflow_studio/reflow_studio_screen.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

class VellumReaderScreen extends ConsumerStatefulWidget {
  final String bookId;
  final ReadingAnchor? initialAnchor;
  final VoidCallback? onOpenToc;
  final VoidCallback? onOpenSearch;
  final void Function(ReaderState state, Offset midpoint)? onOpenXRayPeek;

  const VellumReaderScreen({
    super.key,
    required this.bookId,
    this.initialAnchor,
    this.onOpenToc,
    this.onOpenSearch,
    this.onOpenXRayPeek,
  });

  @override
  ConsumerState<VellumReaderScreen> createState() => _VellumReaderScreenState();
}

class _VellumReaderScreenState extends ConsumerState<VellumReaderScreen> {
  late ReaderOpenArgs _openArgs;
  PageController? _pageController;
  ScrollController? _verticalScrollController;
  final Map<int, GlobalKey> _scrollItemKeys = {};
  bool _hudVisible = false;
  bool _initializedOpenArgs = false;
  bool _isSyncingPageController = false;
  bool _isRebasingScroll = false;
  ActiveTextSelection? _activeSelection;
  int? _selectionVirtualIndex;
  double? _selectionViewportTop;
  double? _hudScrubValue;
  ReadingAnchor? _scrubReturnAnchor;
  int? _scrubReturnPageLabel;

  static const double _minTopReadingMargin = 56.0;
  static const double _minBottomNavReserve = 48.0;
  static const double _footerContentClearance = 40.0;

  EdgeInsets _computeReaderInsets(BuildContext context) {
    final viewPad = MediaQuery.viewPaddingOf(context);
    final topMargin = math.max(_minTopReadingMargin, viewPad.top + 18.0);
    final bottomFooterBase =
        math.max(_minBottomNavReserve, viewPad.bottom + 8.0);
    return EdgeInsets.fromLTRB(
      0,
      topMargin,
      0,
      bottomFooterBase + _footerContentClearance,
    );
  }

  @override
  void initState() {
    super.initState();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    try {
      WakelockPlus.enable();
    } catch (_) {
      // Ignore in test environments without platform channels.
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initializedOpenArgs) {
      final size = MediaQuery.sizeOf(context);
      _openArgs = ReaderOpenArgs(
        bookId: widget.bookId,
        initialAnchor: widget.initialAnchor,
        initialViewportSize: size,
        initialContentInsets: _computeReaderInsets(context),
      );
      _initializedOpenArgs = true;
    }
  }

  @override
  void dispose() {
    _pageController?.dispose();
    _verticalScrollController?.dispose();
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    try {
      WakelockPlus.disable();
    } catch (_) {
      // Ignore in test environments without platform channels.
    }
    super.dispose();
  }

  PageController _ensurePageController(int initialPage) {
    return _pageController ??= PageController(initialPage: initialPage);
  }

  ScrollController _ensureScrollController(
    List<_ScrollSliceFrame> frames,
    int initialPage,
  ) {
    if (_verticalScrollController != null) return _verticalScrollController!;
    final idx = frames.isEmpty ? 0 : initialPage.clamp(0, frames.length - 1);
    final initialOffset = frames.isEmpty ? 0.0 : frames[idx].startOffset;
    _verticalScrollController =
        ScrollController(initialScrollOffset: initialOffset);
    return _verticalScrollController!;
  }

  void _clearSelection() {
    setState(() {
      _activeSelection = null;
      _selectionVirtualIndex = null;
      _selectionViewportTop = null;
    });
  }

  List<_ScrollSliceFrame> _computeScrollFrames(
    ReaderState state,
    double viewportHeight,
  ) {
    final pages = state.virtualPages;
    final frames = <_ScrollSliceFrame>[];
    var cursor = 0.0;
    for (var i = 0; i < pages.length; i++) {
      final slice = pages[i].slice;
      final dividerH = (i > 0 && slice.pageIndex == 0) ? 44.0 : 0.0;
      double minY = state.contentInsets.top;
      double maxY = state.contentInsets.top + 48.0;
      if (slice.elements.isNotEmpty) {
        minY = double.infinity;
        maxY = 0.0;
        for (final el in slice.elements) {
          if (el.yOffset < minY) minY = el.yOffset;
          if (el.yOffset + el.height > maxY) maxY = el.yOffset + el.height;
        }
      }
      final topTrim = math.max(0.0, minY - 6.0);
      final slotH = math
          .max(48.0, (maxY - topTrim) + state.committedTypography.paragraphSpacing)
          .clamp(48.0, viewportHeight);
      final start = cursor;
      cursor += dividerH + slotH;
      frames.add(
        _ScrollSliceFrame(
          index: i,
          dividerHeight: dividerH,
          topTrim: topTrim,
          slotHeight: slotH,
          startOffset: start,
          endOffset: cursor,
        ),
      );
    }
    return frames;
  }

  void _syncPageController(int targetIndex) {
    final controller = _pageController;
    if (controller != null && controller.hasClients) {
      final currentPage = controller.page?.round();
      if (currentPage != targetIndex) {
        _isSyncingPageController = true;
        try {
          controller.jumpToPage(targetIndex);
        } finally {
          _isSyncingPageController = false;
        }
      }
    }

    final sc = _verticalScrollController;
    final current = ref.read(readerControllerProvider(_openArgs)).valueOrNull;
    if (sc != null && sc.hasClients && current != null) {
      final frames = _computeScrollFrames(current, current.viewportSize.height);
      if (frames.isNotEmpty) {
        final clamped = targetIndex.clamp(0, frames.length - 1);
        final targetOffset = frames[clamped].startOffset.clamp(
              sc.position.minScrollExtent,
              sc.position.maxScrollExtent,
            );
        _isSyncingPageController = true;
        try {
          sc.jumpTo(targetOffset);
        } finally {
          _isSyncingPageController = false;
        }
      }
    }
  }

  void _navigateRelative(int delta, ReaderState state) {
    if (state.committedTypography.turnMode == PageTurnMode.scroll) {
      final sc = _verticalScrollController;
      if (sc == null || !sc.hasClients) return;
      if (_hudVisible) setState(() => _hudVisible = false);
      final step = state.viewportSize.height * 0.72 * delta.sign;
      final target = (sc.offset + step).clamp(
        sc.position.minScrollExtent,
        sc.position.maxScrollExtent,
      );
      sc.animateTo(
        target,
        duration: const Duration(milliseconds: 240),
        curve: Curves.easeOutCubic,
      );
      return;
    }

    final controller = _pageController;
    if (controller == null || !controller.hasClients) return;
    final target = (state.currentVirtualIndex + delta)
        .clamp(0, state.virtualPages.length - 1);
    if (target == state.currentVirtualIndex) return;
    if (_hudVisible) {
      setState(() => _hudVisible = false);
    }
    final mode = state.committedTypography.turnMode;
    if (mode == PageTurnMode.instant) {
      controller.jumpToPage(target);
    } else if (mode == PageTurnMode.curl) {
      controller.animateToPage(
        target,
        duration: const Duration(milliseconds: 360),
        curve: Curves.easeInOutCubic,
      );
    } else {
      controller.animateToPage(
        target,
        duration: const Duration(milliseconds: 240),
        curve: Curves.easeOutCubic,
      );
    }
  }

  ({
    int index,
    VirtualPageRef pageRef,
    Offset localInSlice,
    double viewportTop,
    double topTrim,
  })? _resolveInteractionTarget(Offset localPosition, ReaderState state) {
    if (state.committedTypography.turnMode != PageTurnMode.scroll) {
      final pageRef = state.currentPageRef;
      if (pageRef == null) return null;
      return (
        index: state.currentVirtualIndex,
        pageRef: pageRef,
        localInSlice: localPosition,
        viewportTop: 0.0,
        topTrim: 0.0,
      );
    }

    final rootBox = context.findRenderObject() as RenderBox?;
    if (rootBox == null) return null;
    final globalTap = rootBox.localToGlobal(localPosition);
    final frames = _computeScrollFrames(state, state.viewportSize.height);

    for (final entry in _scrollItemKeys.entries) {
      final ctx = entry.value.currentContext;
      if (ctx == null) continue;
      final box = ctx.findRenderObject() as RenderBox?;
      if (box == null || !box.hasSize || !box.attached) continue;
      final itemTopLeft = box.localToGlobal(Offset.zero);
      final idx = entry.key;
      if (idx < 0 || idx >= state.virtualPages.length || idx >= frames.length) {
        continue;
      }
      final frame = frames[idx];
      final contentTopGlobal = itemTopLeft.dy + frame.dividerHeight;
      final contentBottomGlobal = contentTopGlobal + frame.slotHeight;
      if (globalTap.dy >= contentTopGlobal && globalTap.dy <= contentBottomGlobal) {
        final sliceOffsetY =
            (globalTap.dy - contentTopGlobal) + frame.topTrim;
        final rootLocalTop =
            box.localToGlobal(Offset(0, frame.dividerHeight), ancestor: rootBox).dy -
                frame.topTrim;
        return (
          index: idx,
          pageRef: state.virtualPages[idx],
          localInSlice: Offset(localPosition.dx, sliceOffsetY),
          viewportTop: rootLocalTop,
          topTrim: frame.topTrim,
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
    final controller = ref.read(readerControllerProvider(_openArgs).notifier);
    final hit = hitTestPageSlice(
      slice: pageRef.slice,
      chapter: pageRef.entry.chapter,
      painterPool: controller.painterPool,
      localPosition: target.localInSlice,
      viewportWidth: state.viewportSize.width,
    );
    if (hit == null) return false;

    if (hit.footnoteId != null) {
      final payload = pageRef.entry.chapter.footnotes[hit.footnoteId!];
      if (payload != null) {
        _showFootnotePopover(payload, state.committedTypography.palette);
        return true;
      }
    }

    // Reopen highlight toolbar when tapping an existing saved highlight.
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
    final pageRef = target.pageRef;
    final controller = ref.read(readerControllerProvider(_openArgs).notifier);
    final wordSelection = SelectionResolver.selectWordAtOffset(
      slice: pageRef.slice,
      chapter: pageRef.entry.chapter,
      painterPool: controller.painterPool,
      localPosition: target.localInSlice,
      viewportWidth: state.viewportSize.width,
    );
    if (wordSelection == null) return;

    HapticFeedback.mediumImpact();
    setState(() {
      _hudVisible = false;
      _selectionVirtualIndex = target.index;
      _selectionViewportTop = target.viewportTop;
      _activeSelection = wordSelection;
    });
  }

  Future<void> _openXRayPeek(
    ReaderState state, {
    Offset? tapPosition,
    ActiveTextSelection? selection,
  }) async {
    if (widget.onOpenXRayPeek != null && selection == null) {
      widget.onOpenXRayPeek!(
        state,
        tapPosition ?? Offset(state.viewportSize.width * 0.5, state.viewportSize.height * 0.5),
      );
      return;
    }

    final pageRef = state.currentPageRef;
    final chapter = pageRef?.entry.chapter ?? state.currentChapter.chapter;
    var anchors = <SourceAnchorDto>[];

    if (selection != null) {
      anchors = SelectionResolver.extractPayload(
        selection: selection,
        chapter: chapter,
      ).sourceAnchors;
    } else if (pageRef != null) {
      if (tapPosition != null) {
        final controller = ref.read(readerControllerProvider(_openArgs).notifier);
        final hit = hitTestPageSlice(
          slice: pageRef.slice,
          chapter: chapter,
          painterPool: controller.painterPool,
          localPosition: tapPosition,
          viewportWidth: state.viewportSize.width,
        );
        if (hit != null) {
          for (final b in chapter.blocks) {
            if (b.id == hit.blockId) {
              anchors = b.sourceMap;
              break;
            }
          }
        }
      }
      if (anchors.isEmpty) {
        for (final el in pageRef.slice.elements) {
          for (final b in chapter.blocks) {
            if (b.id == el.blockId && b.sourceMap.isNotEmpty) {
              anchors = b.sourceMap;
              break;
            }
          }
          if (anchors.isNotEmpty) break;
        }
      }
    }

    final fallbackPage = state.currentChapterIndex < state.manifest.chapters.length
        ? state.manifest.chapters[state.currentChapterIndex].startSourcePage
        : 0;
    final initialPage = anchors.isNotEmpty ? anchors.first.page : fallbackPage;

    await showXRaySourcePeekOverlay(
      context: context,
      pdfPath: p.join(state.bookDir, 'source.pdf'),
      initialPageIndex: initialPage,
      totalPages: state.manifest.totalSourcePages,
      highlightAnchors: anchors,
      palette: state.committedTypography.palette,
    );
  }

  Future<void> _openInBookSearch(ReaderState state) async {
    if (widget.onOpenSearch != null) {
      widget.onOpenSearch!();
      return;
    }
    await showGlobalSearchSheet(
      context: context,
      bookIdFilter: state.manifest.bookId,
      bookTitle: state.manifest.title,
      palette: state.committedTypography.palette,
      onSelectHit: (_, anchor) async {
        final idx = await ref
            .read(readerControllerProvider(_openArgs).notifier)
            .jumpToAnchor(anchor);
        if (mounted) {
          setState(() => _hudVisible = false);
          _syncPageController(idx);
        }
      },
    );
  }

  Future<void> _openTocSheet(ReaderState state) async {
    if (widget.onOpenToc != null) {
      widget.onOpenToc!();
      return;
    }
    final palette = state.committedTypography.palette;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: palette.hudSurface,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) => SafeArea(
        child: SizedBox(
          height: MediaQuery.sizeOf(ctx).height * 0.68,
          child: ListView(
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
                    ),
                  ),
                  onTap: () async {
                    Navigator.of(ctx).pop();
                    final idx = await ref
                        .read(readerControllerProvider(_openArgs).notifier)
                        .jumpToAnchor(
                          ReadingAnchor(
                            chapterIndex: ch.chapterIndex,
                            blockId: 0,
                          ),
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
    final result = await Navigator.of(context).push<ReflowStudioResult>(
      MaterialPageRoute<ReflowStudioResult>(
        builder: (_) => ReflowStudioScreen(
          bookId: state.manifest.bookId,
          booksRootDir: p.dirname(state.bookDir),
          pdfPath: p.join(state.bookDir, 'source.pdf'),
          totalSourcePages: state.manifest.totalSourcePages,
          initialConfig: ReflowConfigDto.fromJson(state.manifest.reflowConfig),
          palette: state.committedTypography.palette,
        ),
      ),
    );
    if (result == null || !mounted) return;
    final newIdx = await ref
        .read(readerControllerProvider(_openArgs).notifier)
        .reloadAfterReflow();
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
    VellumThemePalette palette,
  ) {
    return showModalBottomSheet<void>(
      context: context,
      backgroundColor: palette.hudSurface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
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
                  const SizedBox(width: 8),
                  Text(
                    'Source p. ${footnote.sourcePage + 1}',
                    style: TextStyle(
                      color: palette.mutedForeground,
                      fontSize: 12,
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
  }

  Future<void> _jumpToVirtualPageFromScrubber(
    int targetVirtualIndex,
    ReaderState state, {
    bool recordReturnPoint = true,
  }) async {
    final pages = state.virtualPages;
    if (pages.isEmpty) return;
    final clamped = targetVirtualIndex.clamp(0, pages.length - 1);
    if (recordReturnPoint &&
        _scrubReturnAnchor == null &&
        clamped != state.currentVirtualIndex) {
      _scrubReturnAnchor = state.currentAnchor;
      _scrubReturnPageLabel = state.currentChapterPageNumber;
    }
    final controller = ref.read(readerControllerProvider(_openArgs).notifier);
    _syncPageController(clamped);
    final rebased = await controller.onVirtualPageSettled(clamped);
    if (rebased != null && mounted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _syncPageController(rebased);
      });
    }
  }

  Future<void> _openPageOverview(ReaderState state) async {
    final controller = ref.read(readerControllerProvider(_openArgs).notifier);
    await showEditorialPageOverview(
      context: context,
      state: state,
      painterPool: controller.painterPool,
      palette: state.committedTypography.palette,
      initialVirtualIndex: state.currentVirtualIndex,
      onJumpToVirtualPage: (idx) {
        unawaited(_jumpToVirtualPageFromScrubber(idx, state));
        if (mounted) setState(() => _hudVisible = false);
      },
      onJumpToChapter: (chapterIdx) async {
        final idx = await controller.jumpToAnchor(
          ReadingAnchor(chapterIndex: chapterIdx, blockId: 0, utf16Offset: 0),
        );
        if (mounted) {
          setState(() => _hudVisible = false);
          _syncPageController(idx);
        }
      },
    );
  }

  Future<void> _openTypographySheet(ReaderState state) async {
    final notifier = ref.read(readerControllerProvider(_openArgs).notifier);
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black.withValues(alpha: 0.12),
      isScrollControlled: true,
      builder: (_) => VellumTypographySheet(
        initialSettings: state.committedTypography,
        onDragStart: notifier.beginTypographyScrub,
        onLiveChanged: notifier.updateLiveTypographyPreview,
        onCommitted: (next) async {
          final targetIdx = await notifier.commitTypography(next);
          if (targetIdx != null && mounted) {
            _syncPageController(targetIdx);
          }
        },
      ),
    );

    // Ensure scrub overlay clears if sheet dismissed mid-drag.
    final latest = ref.read(readerControllerProvider(_openArgs)).valueOrNull;
    if (latest != null && latest.isScrubbingTypography) {
      final targetIdx =
          await notifier.commitTypography(latest.livePreviewTypography);
      if (targetIdx != null && mounted) {
        _syncPageController(targetIdx);
      }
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
        if (prevVal == null ||
            prevVal.currentVirtualIndex != nextVal.currentVirtualIndex ||
            prevVal.virtualPages.length != nextVal.virtualPages.length ||
            prevVal.committedTypography.turnMode !=
                nextVal.committedTypography.turnMode) {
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
                final notifier =
                    ref.read(readerControllerProvider(_openArgs).notifier);
                final latestInsets = _computeReaderInsets(context);
                if ((state.viewportSize.width - size.width).abs() > 1.0 ||
                    (state.viewportSize.height - size.height).abs() > 1.0 ||
                    (state.contentInsets.top - latestInsets.top).abs() > 1.0 ||
                    (state.contentInsets.bottom - latestInsets.bottom).abs() >
                        1.0) {
                  notifier
                      .updateViewportSize(size, latestInsets)
                      .then((rebased) {
                    if (rebased != null && mounted) {
                      _syncPageController(rebased);
                    }
                  });
                }
              });

              final controller =
                  ref.read(readerControllerProvider(_openArgs).notifier);
              final palette = state.livePreviewTypography.palette;
              final turnMode = state.committedTypography.turnMode;
              final scrollFrames = turnMode == PageTurnMode.scroll
                  ? _computeScrollFrames(state, size.height)
                  : const <_ScrollSliceFrame>[];
              final pageController = turnMode == PageTurnMode.scroll
                  ? null
                  : _ensurePageController(state.currentVirtualIndex);
              final scrollController = turnMode == PageTurnMode.scroll
                  ? _ensureScrollController(
                      scrollFrames,
                      state.currentVirtualIndex,
                    )
                  : null;
              final selectionRef = (_selectionVirtualIndex != null &&
                      _selectionVirtualIndex! >= 0 &&
                      _selectionVirtualIndex! < state.virtualPages.length)
                  ? state.virtualPages[_selectionVirtualIndex!]
                  : state.currentPageRef;

              return Stack(
                children: [
                  ReaderGestureLayer(
                    isHudVisible: _hudVisible,
                    onTryContentHitTest: (pos) =>
                        _handleContentHitTest(pos, state),
                    onToggleHud: () =>
                        setState(() => _hudVisible = !_hudVisible),
                    onPreviousPage: () => _navigateRelative(-1, state),
                    onNextPage: () => _navigateRelative(1, state),
                    onLongPressWord: (pos) =>
                        _handleLongPressWord(pos, state),
                    onXRaySourcePeek: (midpoint) =>
                        _openXRayPeek(state, tapPosition: midpoint),
                    child: turnMode == PageTurnMode.scroll
                        ? _buildScrollReaderView(
                            state: state,
                            frames: scrollFrames,
                            scrollController: scrollController!,
                            controller: controller,
                            palette: palette,
                            viewportSize: size,
                          )
                        : PageView.builder(
                            controller: pageController,
                            physics: _activeSelection != null
                                ? const NeverScrollableScrollPhysics()
                                : (turnMode == PageTurnMode.instant
                                    ? const ClampingScrollPhysics()
                                    : const VellumPagePhysics()),
                            itemCount: state.virtualPages.length,
                            onPageChanged: (index) async {
                              if (_isSyncingPageController) return;
                              if (_hudVisible && mounted) {
                                setState(() => _hudVisible = false);
                              }
                              final rebased =
                                  await controller.onVirtualPageSettled(index);
                              if (rebased != null && mounted) {
                                WidgetsBinding.instance.addPostFrameCallback((_) {
                                  if (mounted) _syncPageController(rebased);
                                });
                              }
                            },
                            itemBuilder: (context, index) {
                              final pageRef = state.virtualPages[index];
                              controller.painterPool.warmPage(pageRef.slice);
                              final pageWidget = RepaintBoundary(
                                child: _VellumRenderedPage(
                                  pageRef: pageRef,
                                  bookId: state.manifest.bookId,
                                  bookDir: state.bookDir,
                                  painterPool: controller.painterPool,
                                  palette: palette,
                                  viewportWidth: size.width,
                                ),
                              );
                              if (turnMode == PageTurnMode.curl) {
                                return _CurlPageFrame(
                                  controller: pageController!,
                                  index: index,
                                  backgroundColor: palette.background,
                                  child: pageWidget,
                                );
                              }
                              return pageWidget;
                            },
                          ),
                  ),

                  // Minimalist reading footer + always-accessible controls toggle button
                  if (!state.isScrubbingTypography && _activeSelection == null)
                    Positioned(
                      left: state.committedTypography.horizontalMargin,
                      right: state.committedTypography.horizontalMargin,
                      bottom: math.max(
                        8.0,
                        state.contentInsets.bottom - _footerContentClearance,
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                            IgnorePointer(
                              child: Text(
                                '${state.minutesLeftInChapter} min left in chapter',
                                style: TextStyle(
                                  color: palette.mutedForeground,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                            Tooltip(
                              message: _hudVisible
                                  ? 'Hide controls'
                                  : 'Show controls',
                              child: InkWell(
                                key: const ValueKey('reader_hud_toggle_btn'),
                                onTap: () =>
                                    setState(() => _hudVisible = !_hudVisible),
                                borderRadius: BorderRadius.circular(16),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 6,
                                    vertical: 4,
                                  ),
                                  child: AnimatedContainer(
                                    duration: const Duration(milliseconds: 160),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 3,
                                    ),
                                    decoration: BoxDecoration(
                                      color: _hudVisible
                                          ? palette.accent.withValues(alpha: 0.16)
                                          : palette.hudSurface
                                              .withValues(alpha: 0.72),
                                      borderRadius: BorderRadius.circular(14),
                                      border: Border.all(
                                        color: _hudVisible
                                            ? palette.accent
                                                .withValues(alpha: 0.45)
                                            : palette.mutedForeground
                                                .withValues(alpha: 0.24),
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
                            IgnorePointer(
                              child: Text(
                                '${state.currentChapterPageNumber}/${state.currentChapterTotalPages} · ${(state.bookProgressRatio * 100).round()}%',
                                style: TextStyle(
                                  color: palette.mutedForeground,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),

                  // 120fps Anchor-Locked live preview during Reflow slider drag
                  if (state.scrub case ActiveScrub(:final preview, :final lockedAnchor))
                    Positioned.fill(
                      child: IgnorePointer(
                        child: AnchorPreviewViewport(
                          chapter: state.currentChapter.chapter,
                          lockedAnchor: lockedAnchor,
                          settings: preview,
                          width: size.width,
                          height: size.height,
                          topPadding: state.contentInsets.top,
                        ),
                      ),
                    ),

                  // Text selection overlay + handles + floating highlight toolbar
                  if (_activeSelection != null && selectionRef != null)
                    Positioned(
                      left: 0,
                      right: 0,
                      top: turnMode == PageTurnMode.scroll
                          ? (_selectionViewportTop ?? 0.0)
                          : 0.0,
                      height: size.height,
                      child: VellumTextSelectionOverlay(
                        selection: _activeSelection!,
                        slice: selectionRef.slice,
                        chapter: selectionRef.entry.chapter,
                        painterPool: controller.painterPool,
                        palette: palette,
                        viewportWidth: size.width,
                        viewportHeight: size.height,
                        onSelectionChanged: (next) =>
                            setState(() => _activeSelection = next),
                        onSelectHighlightColor: (color) async {
                          final sel = _activeSelection;
                          if (sel == null) return;
                          await controller.saveHighlightAnnotation(
                            selection: sel,
                            color: color,
                            noteMarkdown: sel.existingNoteMarkdown,
                            chapterIndexOverride: selectionRef.entry.chapter.chapterIndex,
                          );
                          if (mounted) {
                            _clearSelection();
                          }
                        },
                        onDeleteHighlight: _activeSelection!.isExistingHighlight
                            ? () async {
                                final id = _activeSelection!.existingAnnotationId!;
                                await controller.deleteHighlightAnnotation(
                                  id,
                                  chapterIndexOverride:
                                      selectionRef.entry.chapter.chapterIndex,
                                );
                                if (mounted) {
                                  _clearSelection();
                                }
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
                          await controller.saveHighlightAnnotation(
                            selection: sel,
                            color: noteResult.color,
                            noteMarkdown: noteResult.noteMarkdown,
                            chapterIndexOverride:
                                selectionRef.entry.chapter.chapterIndex,
                          );
                          if (mounted) {
                            _clearSelection();
                          }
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
                          Clipboard.setData(
                            ClipboardData(text: payload.quotedText),
                          );
                          _clearSelection();
                        },
                        onSourcePeek: () {
                          final sel = _activeSelection;
                          _clearSelection();
                          if (sel != null) {
                            _openXRayPeek(state, selection: sel);
                          }
                        },
                        onDismiss: _clearSelection,
                      ),
                    ),

                  // Top & Bottom Floating Glass HUD + Precision Scrubber
                  _FloatingGlassHud(
                    visible: _hudVisible &&
                        !state.isScrubbingTypography &&
                        _activeSelection == null,
                    state: state,
                    palette: palette,
                    scrubValue: _hudScrubValue,
                    returnPageLabel: _scrubReturnPageLabel,
                    onBack: () => Navigator.of(context).maybePop(),
                    onOpenToc: () => _openTocSheet(state),
                    onOpenSearch: () => _openInBookSearch(state),
                    onOpenOverview: () => _openPageOverview(state),
                    onOpenReflow: () => _openReflowStudio(state),
                    onOpenXRay: () => _openXRayPeek(state),
                    onOpenTypography: () => _openTypographySheet(state),
                    onScrubChanged: (v) => setState(() => _hudScrubValue = v),
                    onScrubCommitted: (v) async {
                      setState(() => _hudScrubValue = null);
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
                            final idx = await controller.jumpToAnchor(anchor);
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

  Widget _buildScrollReaderView({
    required ReaderState state,
    required List<_ScrollSliceFrame> frames,
    required ScrollController scrollController,
    required ReaderController controller,
    required VellumThemePalette palette,
    required Size viewportSize,
  }) {
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (_isSyncingPageController || _isRebasingScroll || frames.isEmpty) {
          return false;
        }
        if (notification is ScrollEndNotification ||
            notification is ScrollUpdateNotification) {
          final visibleScrollH =
              math.max(120.0, viewportSize.height - state.contentInsets.vertical);
          final probe = scrollController.offset + visibleScrollH * 0.25;
          var activeIdx = 0;
          for (var i = 0; i < frames.length; i++) {
            if (probe >= frames[i].startOffset) {
              activeIdx = i;
            } else {
              break;
            }
          }
          final nearEdge = activeIdx <= 1 || activeIdx >= frames.length - 2;
          if (notification is ScrollEndNotification || nearEdge) {
            final currentOffsetDelta =
                scrollController.offset - frames[activeIdx].startOffset;
            _isRebasingScroll = true;
            controller.onVirtualPageSettled(activeIdx).then((rebased) {
              _isRebasingScroll = false;
              if (rebased != null && mounted && scrollController.hasClients) {
                final latest =
                    ref.read(readerControllerProvider(_openArgs)).valueOrNull;
                if (latest != null) {
                  final newFrames =
                      _computeScrollFrames(latest, viewportSize.height);
                  if (rebased < newFrames.length) {
                    final nextOff = (newFrames[rebased].startOffset +
                            currentOffsetDelta)
                        .clamp(
                      scrollController.position.minScrollExtent,
                      scrollController.position.maxScrollExtent,
                    );
                    _isSyncingPageController = true;
                    try {
                      scrollController.jumpTo(nextOff);
                    } finally {
                      _isSyncingPageController = false;
                    }
                  }
                }
              }
            });
          }
        }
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
            physics: _activeSelection != null
                ? const NeverScrollableScrollPhysics()
                : const BouncingScrollPhysics(),
            padding: const EdgeInsets.only(top: 4, bottom: 28),
        itemCount: state.virtualPages.length,
        itemBuilder: (context, index) {
          final pageRef = state.virtualPages[index];
          final frame = frames[index];
          controller.painterPool.warmPage(pageRef.slice);
          final itemKey = _scrollItemKeys.putIfAbsent(index, GlobalKey.new);

          return KeyedSubtree(
            key: itemKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (frame.dividerHeight > 0)
                  Container(
                    height: frame.dividerHeight,
                    padding: EdgeInsets.symmetric(
                      horizontal: state.committedTypography.horizontalMargin,
                    ),
                    alignment: Alignment.centerLeft,
                    child: Row(
                      children: [
                        Expanded(
                          child: Divider(
                            color: palette.mutedForeground.withValues(alpha: 0.2),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          child: Text(
                            pageRef.entry.chapter.title,
                            style: TextStyle(
                              color: palette.accent,
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        Expanded(
                          child: Divider(
                            color: palette.mutedForeground.withValues(alpha: 0.2),
                          ),
                        ),
                      ],
                    ),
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
                            child: _VellumRenderedPage(
                              pageRef: pageRef,
                              bookId: state.manifest.bookId,
                              bookDir: state.bookDir,
                              painterPool: controller.painterPool,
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
}

@immutable
class _ScrollSliceFrame {
  final int index;
  final double dividerHeight;
  final double topTrim;
  final double slotHeight;
  final double startOffset;
  final double endOffset;

  const _ScrollSliceFrame({
    required this.index,
    required this.dividerHeight,
    required this.topTrim,
    required this.slotHeight,
    required this.startOffset,
    required this.endOffset,
  });
}

class _CurlPageFrame extends StatelessWidget {
  final PageController controller;
  final int index;
  final Color backgroundColor;
  final Widget child;

  const _CurlPageFrame({
    required this.controller,
    required this.index,
    required this.backgroundColor,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: controller,
      builder: (context, builtChild) {
        final page = controller.hasClients && controller.position.haveDimensions
            ? (controller.page ?? controller.initialPage.toDouble())
            : controller.initialPage.toDouble();
        final delta = page - index;

        if (delta <= -1.0 || delta >= 1.0) {
          return const SizedBox.shrink();
        }
        if (delta > 0) {
          final depth = delta.clamp(0.0, 1.0);
          return Transform.scale(
            scale: 0.96 + 0.04 * (1.0 - depth),
            child: Stack(
              fit: StackFit.expand,
              children: [
                builtChild!,
                IgnorePointer(
                  child: Container(
                    color: Colors.black.withValues(alpha: depth * 0.24),
                  ),
                ),
              ],
            ),
          );
        }

        // Turning page lifts & folds away around the left spine edge.
        final fold = (-delta).clamp(0.0, 1.0);
        final angle = -fold * (math.pi * 0.46);
        return Transform(
          alignment: Alignment.centerLeft,
          transform: Matrix4.identity()
            ..setEntry(3, 2, 0.0014)
            ..rotateY(angle),
          child: Stack(
            fit: StackFit.expand,
            children: [
              builtChild!,
              IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.centerLeft,
                      end: Alignment.centerRight,
                      colors: [
                        Colors.black.withValues(alpha: fold * 0.14),
                        Colors.transparent,
                        Colors.black.withValues(alpha: fold * 0.36),
                      ],
                      stops: const [0.0, 0.72, 1.0],
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
      child: child,
    );
  }
}

class _VellumRenderedPage extends StatelessWidget {
  final VirtualPageRef pageRef;
  final String bookId;
  final String bookDir;
  final TextPainterPool painterPool;
  final VellumThemePalette palette;
  final double viewportWidth;

  const _VellumRenderedPage({
    required this.pageRef,
    required this.bookId,
    required this.bookDir,
    required this.painterPool,
    required this.palette,
    required this.viewportWidth,
  });

  @override
  Widget build(BuildContext context) {
    final slice = pageRef.slice;
    final visualElements = slice.elements.whereType<VisualBlockSlice>();

    return Container(
      color: palette.background,
      child: Stack(
        fit: StackFit.expand,
        children: [
          CustomPaint(
            painter: VellumPagePainter(
              slice: slice,
              chapter: pageRef.entry.chapter,
              painterPool: painterPool,
              highlights: pageRef.entry.highlights,
              highlightColor: palette.accent,
            ),
          ),
          for (final vis in visualElements)
            Positioned(
              left: vis.insetLeft,
              top: vis.yOffset,
              width: (viewportWidth - vis.insetLeft * 2).clamp(20.0, 2000.0),
              height: vis.height,
              child: _buildVisualWidget(vis.block),
            ),
        ],
      ),
    );
  }

  Widget _buildVisualWidget(SemanticBlock block) {
    switch (block) {
      case HybridFigureBlock():
        return OnDemandFigureCard(
          bookId: bookId,
          pdfPath: p.join(bookDir, 'source.pdf'),
          block: block,
          palette: palette,
        );

      case SceneBreakBlock(:final glyph):
        return Center(
          child: Text(
            glyph ?? '*  *  *',
            style: TextStyle(
              color: palette.mutedForeground,
              fontSize: 16,
              letterSpacing: 3.0,
            ),
          ),
        );

      default:
        return const SizedBox.shrink();
    }
  }
}

class _HudGlassBar extends StatelessWidget {
  final bool visible;
  final bool isTop;
  final EdgeInsets padding;
  final double height;
  final VellumThemePalette palette;
  final Widget child;

  const _HudGlassBar({
    required this.visible,
    required this.isTop,
    required this.padding,
    required this.height,
    required this.palette,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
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
            child: Padding(
              padding: padding,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(18),
                child: BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
                  child: Container(
                    height: height,
                    padding: EdgeInsets.symmetric(horizontal: isTop ? 6 : 16),
                    color: palette.hudSurface,
                    child: child,
                  ),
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
  final bool visible;
  final ReaderState state;
  final VellumThemePalette palette;
  final double? scrubValue;
  final int? returnPageLabel;
  final VoidCallback onBack;
  final VoidCallback? onOpenToc;
  final VoidCallback? onOpenSearch;
  final VoidCallback onOpenOverview;
  final VoidCallback onOpenReflow;
  final VoidCallback onOpenXRay;
  final VoidCallback onOpenTypography;
  final ValueChanged<double> onScrubChanged;
  final ValueChanged<double> onScrubCommitted;
  final VoidCallback? onReturnToOrigin;

  const _FloatingGlassHud({
    required this.visible,
    required this.state,
    required this.palette,
    required this.scrubValue,
    required this.returnPageLabel,
    required this.onBack,
    required this.onOpenToc,
    required this.onOpenSearch,
    required this.onOpenOverview,
    required this.onOpenReflow,
    required this.onOpenXRay,
    required this.onOpenTypography,
    required this.onScrubChanged,
    required this.onScrubCommitted,
    this.onReturnToOrigin,
  });

  @override
  Widget build(BuildContext context) {
    final pages = state.virtualPages;
    final maxIdx = math.max(0, pages.length - 1);
    final activeScrubIdx = (scrubValue ?? state.currentVirtualIndex.toDouble())
        .round()
        .clamp(0, maxIdx);
    final previewRef = pages.isEmpty ? null : pages[activeScrubIdx];
    final bottomReserve = math.max(48.0, state.contentInsets.bottom - 2.0);

    return Stack(
      children: [
        _HudGlassBar(
          visible: visible,
          isTop: true,
          height: 54,
          palette: palette,
          padding: EdgeInsets.fromLTRB(
            12,
            math.max(12.0, MediaQuery.viewPaddingOf(context).top + 6.0),
            12,
            0,
          ),
          child: Row(
            children: [
              IconButton(
                constraints: const BoxConstraints(minWidth: 36, minHeight: 40),
                padding: EdgeInsets.zero,
                icon: Icon(
                  Icons.arrow_back_ios_new_rounded,
                  color: palette.foreground,
                  size: 19,
                ),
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
              IconButton(
                constraints: const BoxConstraints(minWidth: 38, minHeight: 40),
                padding: EdgeInsets.zero,
                icon: Icon(Icons.toc_rounded, color: palette.foreground, size: 22),
                tooltip: 'Table of Contents',
                onPressed: onOpenToc,
              ),
              IconButton(
                key: const ValueKey('hud_overview_btn'),
                constraints: const BoxConstraints(minWidth: 38, minHeight: 40),
                padding: EdgeInsets.zero,
                icon: Icon(
                  Icons.auto_stories_outlined,
                  color: palette.foreground,
                  size: 21,
                ),
                tooltip: 'Page Overview',
                onPressed: onOpenOverview,
              ),
              IconButton(
                constraints: const BoxConstraints(minWidth: 38, minHeight: 40),
                padding: EdgeInsets.zero,
                icon: Icon(Icons.search_rounded, color: palette.foreground, size: 22),
                tooltip: 'Search Book',
                onPressed: onOpenSearch,
              ),
              IconButton(
                key: const ValueKey('hud_reflow_btn'),
                constraints: const BoxConstraints(minWidth: 38, minHeight: 40),
                padding: EdgeInsets.zero,
                icon: Icon(Icons.tune_rounded, color: palette.foreground, size: 21),
                tooltip: 'Reflow Studio',
                onPressed: onOpenReflow,
              ),
              IconButton(
                constraints: const BoxConstraints(minWidth: 38, minHeight: 40),
                padding: EdgeInsets.zero,
                icon: Icon(Icons.layers_outlined, color: palette.accent, size: 21),
                tooltip: 'X-Ray Source Peek',
                onPressed: onOpenXRay,
              ),
            ],
          ),
        ),
        if (visible && scrubValue != null && previewRef != null)
          Positioned(
            left: 16,
            right: 16,
            bottom: bottomReserve + 96,
            child: IgnorePointer(
              child: Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: palette.hudSurface.withValues(alpha: 0.98),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(
                    color: palette.accent.withValues(alpha: 0.35),
                  ),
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
              ),
            ),
          ),
        _HudGlassBar(
          visible: visible,
          isTop: false,
          height: pages.length > 1 ? 86 : 58,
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
                      thumbShape:
                          const RoundSliderThumbShape(enabledThumbRadius: 6),
                      overlayShape:
                          const RoundSliderOverlayShape(overlayRadius: 14),
                      activeTrackColor: palette.accent,
                      inactiveTrackColor:
                          palette.mutedForeground.withValues(alpha: 0.24),
                      thumbColor: palette.accent,
                    ),
                    child: Slider(
                      key: const ValueKey('hud_page_scrubber'),
                      value: (scrubValue ?? state.currentVirtualIndex.toDouble())
                          .clamp(0.0, maxIdx.toDouble()),
                      min: 0.0,
                      max: maxIdx.toDouble(),
                      onChanged: onScrubChanged,
                      onChangeEnd: onScrubCommitted,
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
                          ),
                        ),
                        Text(
                          '${(state.bookProgressRatio * 100).round()}% read · ${state.minutesLeftInChapter} min left',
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
                      backgroundColor: palette.accent.withValues(alpha: 0.16),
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
  }
}
