import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:kadambari/src/core/theme/reader_theme.dart';
import 'package:kadambari/src/features/reader/pagination/models.dart';
import 'package:kadambari/src/features/reader/pagination/paginator.dart';
import 'package:kadambari/src/features/reader/selection/selection_resolver.dart';
import 'package:kadambari/src/rust/api/engine.dart' as rust_engine;
import 'package:kadambari/src/rust/api/library.dart' as rust_lib;
import 'package:kadambari/src/rust/storage/catalog.dart';
import 'package:kadambari/src/rust/storage/db.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

@immutable
class ReaderOpenArgs {

  const ReaderOpenArgs({
    required this.bookId,
    this.initialAnchor,
    this.initialViewportSize = const Size(390, 844),
    this.initialContentInsets = const EdgeInsets.fromLTRB(0, 64, 0, 88),
  });
  final String bookId;
  final ReadingAnchor? initialAnchor;
  final Size initialViewportSize;
  final EdgeInsets initialContentInsets;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ReaderOpenArgs &&
          bookId == other.bookId &&
          initialAnchor == other.initialAnchor;

  @override
  int get hashCode => Object.hash(bookId, initialAnchor);
}

@immutable
class VirtualPageRef {

  const VirtualPageRef({required this.entry, required this.slice});
  final ChapterWindowEntry entry;
  final PageSlice slice;
}

@immutable
class ChapterWindowEntry {

  const ChapterWindowEntry({
    required this.chapter,
    required this.pages,
    required this.highlights,
    this.rawAnnotations = const [],
    required this.isComplete,
  });
  final ChapterDoc chapter;
  final List<PageSlice> pages;
  final List<HighlightRange> highlights;
  final List<StoredHighlight> rawAnnotations;
  final bool isComplete;

  ChapterWindowEntry copyWith({
    ChapterDoc? chapter,
    List<PageSlice>? pages,
    List<HighlightRange>? highlights,
    List<StoredHighlight>? rawAnnotations,
    bool? isComplete,
  }) => ChapterWindowEntry(
      chapter: chapter ?? this.chapter,
      pages: pages ?? this.pages,
      highlights: highlights ?? this.highlights,
      rawAnnotations: rawAnnotations ?? this.rawAnnotations,
      isComplete: isComplete ?? this.isComplete,
    );
}

@immutable
sealed class ScrubState {
  const ScrubState();
}

final class IdleScrub extends ScrubState {
  const IdleScrub();
}

final class ActiveScrub extends ScrubState {

  const ActiveScrub({required this.preview, required this.lockedAnchor});
  final TypographySettings preview;
  final ReadingAnchor lockedAnchor;
}

@immutable
class ReaderState {

  const ReaderState({
    required this.manifest,
    required this.bookDir,
    required this.currentChapterIndex,
    required this.prevChapter,
    required this.currentChapter,
    required this.nextChapter,
    required this.virtualPages,
    required this.currentVirtualIndex,
    required this.currentAnchor,
    required this.committedTypography,
    this.scrub = const IdleScrub(),
    required this.viewportSize,
    this.contentInsets = const EdgeInsets.fromLTRB(0, 64, 0, 88),
  });
  final BookManifest manifest;
  final String bookDir;
  final int currentChapterIndex;
  final ChapterWindowEntry? prevChapter;
  final ChapterWindowEntry currentChapter;
  final ChapterWindowEntry? nextChapter;
  final List<VirtualPageRef> virtualPages;
  final int currentVirtualIndex;
  final ReadingAnchor currentAnchor;
  final TypographySettings committedTypography;
  final ScrubState scrub;
  final Size viewportSize;
  final EdgeInsets contentInsets;

  bool get isScrubbingTypography => scrub is ActiveScrub;
  bool get isRtl => manifest.resolveIsRtl(committedTypography.directionMode);
  TextDirection get textDirection =>
      isRtl ? TextDirection.rtl : TextDirection.ltr;

  TypographySettings get livePreviewTypography => switch (scrub) {
        ActiveScrub(:final preview) => preview,
        IdleScrub() => committedTypography,
      };

  ReadingAnchor? get lockedPreviewAnchor => switch (scrub) {
        ActiveScrub(:final lockedAnchor) => lockedAnchor,
        IdleScrub() => null,
      };

  VirtualPageRef? get currentPageRef =>
      (currentVirtualIndex >= 0 && currentVirtualIndex < virtualPages.length)
          ? virtualPages[currentVirtualIndex]
          : null;

  int get currentChapterPageNumber {
    final prevLen = prevChapter?.pages.length ?? 0;
    final idx = (currentVirtualIndex - prevLen)
        .clamp(0, math.max(0, currentChapter.pages.length - 1))
        .toInt();
    return idx + 1;
  }

  int get currentChapterTotalPages =>
      math.max(1, currentChapter.pages.length);

  int get minutesLeftInChapter {
    final total = currentChapterTotalPages;
    final current = currentChapterPageNumber;
    final remainingFraction = ((total - current + 1) / total).clamp(0.0, 1.0);
    final remainingWords = currentChapter.chapter.wordCount * remainingFraction;
    return math.max(1, (remainingWords / 235.0).ceil());
  }

  int _chapterWeight(int wordCount) => math.max(1, wordCount);

  int get _totalScrubWeight => manifest.chapters
      .fold<int>(0, (sum, meta) => sum + _chapterWeight(meta.wordCount));

  /// Normalized `[0.0, 1.0]` slider position spanning page 1 of chapter 1
  /// (`0.0`) through the last page of the last chapter (`1.0`).
  double get bookScrubRatio {
    final chapters = manifest.chapters;
    if (chapters.isEmpty) return 0.0;
    final totalCh = chapters.length;
    if (totalCh == 1 && currentChapterTotalPages <= 1) return 0.0;
    final totalWeight = _totalScrubWeight;
    if (totalWeight <= 0) return 0.0;
    var before = 0;
    for (final meta in chapters) {
      if (meta.chapterIndex < currentChapterIndex) {
        before += _chapterWeight(meta.wordCount);
      }
    }
    final hereWeight = _chapterWeight(currentChapter.chapter.wordCount);
    final localFrac = currentChapterTotalPages <= 1
        ? (currentChapterIndex == totalCh - 1 ? 1.0 : 0.0)
        : (currentChapterPageNumber - 1) / (currentChapterTotalPages - 1);
    return ((before + hereWeight * localFrac) / totalWeight).clamp(0.0, 1.0);
  }

  /// Resolves normalized `[0.0, 1.0]` book slider ratio to chapter + fraction.
  ({int chapterIndex, double chapterFraction}) resolveBookRatio(double ratio) {
    final chapters = manifest.chapters;
    if (chapters.isEmpty) return (chapterIndex: 0, chapterFraction: 0.0);
    final clamped = ratio.clamp(0.0, 1.0);
    if (clamped <= 0.0) return (chapterIndex: 0, chapterFraction: 0.0);
    if (clamped >= 1.0) {
      return (chapterIndex: chapters.length - 1, chapterFraction: 1.0);
    }
    final targetWeight = clamped * _totalScrubWeight;
    var acc = 0.0;
    for (var i = 0; i < chapters.length; i++) {
      final w = _chapterWeight(chapters[i].wordCount).toDouble();
      if (targetWeight <= acc + w || i == chapters.length - 1) {
        return (
          chapterIndex: i,
          chapterFraction: ((targetWeight - acc) / w).clamp(0.0, 1.0),
        );
      }
      acc += w;
    }
    return (chapterIndex: chapters.length - 1, chapterFraction: 1.0);
  }

  double get bookProgressRatio {
    final totalWords = manifest.totalWords;
    if (totalWords <= 0) return 0.0;
    var wordsBefore = 0;
    for (final meta in manifest.chapters) {
      if (meta.chapterIndex < currentChapterIndex) {
        wordsBefore += meta.wordCount;
      }
    }
    final chFraction =
        currentChapterPageNumber / math.max(1, currentChapterTotalPages);
    final wordsHere = currentChapter.chapter.wordCount * chFraction;
    return ((wordsBefore + wordsHere) / totalWords).clamp(0.0, 1.0);
  }

  ReaderState copyWith({
    BookManifest? manifest,
    int? currentChapterIndex,
    ChapterWindowEntry? prevChapter,
    bool clearPrev = false,
    ChapterWindowEntry? currentChapter,
    ChapterWindowEntry? nextChapter,
    bool clearNext = false,
    List<VirtualPageRef>? virtualPages,
    int? currentVirtualIndex,
    ReadingAnchor? currentAnchor,
    TypographySettings? committedTypography,
    ScrubState? scrub,
    Size? viewportSize,
    EdgeInsets? contentInsets,
  }) => ReaderState(
      manifest: manifest ?? this.manifest,
      bookDir: bookDir,
      currentChapterIndex: currentChapterIndex ?? this.currentChapterIndex,
      prevChapter: clearPrev ? null : (prevChapter ?? this.prevChapter),
      currentChapter: currentChapter ?? this.currentChapter,
      nextChapter: clearNext ? null : (nextChapter ?? this.nextChapter),
      virtualPages: virtualPages ?? this.virtualPages,
      currentVirtualIndex: currentVirtualIndex ?? this.currentVirtualIndex,
      currentAnchor: currentAnchor ?? this.currentAnchor,
      committedTypography: committedTypography ?? this.committedTypography,
      scrub: scrub ?? this.scrub,
      viewportSize: viewportSize ?? this.viewportSize,
      contentInsets: contentInsets ?? this.contentInsets,
    );
}

Future<BookManifest> _decodeManifestFast(String rawJson) =>
    rawJson.length < 32768
        ? Future<BookManifest>.value(BookManifest.fromJsonString(rawJson))
        : Isolate.run(() => BookManifest.fromJsonString(rawJson));

Future<ChapterDoc> _decodeChapterFast(String rawJson) =>
    rawJson.length < 32768
        ? Future<ChapterDoc>.value(ChapterDoc.fromJsonString(rawJson))
        : Isolate.run(() => ChapterDoc.fromJsonString(rawJson));

final readerControllerProvider = AutoDisposeAsyncNotifierProviderFamily<
    ReaderController, ReaderState, ReaderOpenArgs>(
  ReaderController.new,
);

class ReaderController
    extends AutoDisposeFamilyAsyncNotifier<ReaderState, ReaderOpenArgs> {
  final TextPainterPool painterPool = TextPainterPool(maxPages: 20);
  Timer? _saveDebounceTimer;
  Timer? _prewarmTimer;
  int _generation = 0;

  @override
  Future<ReaderState> build(ReaderOpenArgs arg) async {
    ref.onDispose(() {
      _generation++;
      _saveDebounceTimer?.cancel();
      _prewarmTimer?.cancel();
      painterPool.clear();
    });

    final docsDir = await getApplicationDocumentsDirectory();
    final booksRootDir = p.join(docsDir.path, 'books');
    final bookDir = p.join(booksRootDir, arg.bookId);
    final manifestFile = File(p.join(bookDir, 'manifest.json'));
    String manifestJson;
    try {
      manifestJson = await manifestFile.readAsString();
    } on FileSystemException {
      await rust_engine.ensureBookBundleReady(
        bookId: arg.bookId,
        booksRootDir: booksRootDir,
      );
      try {
        manifestJson = await manifestFile.readAsString();
      } on FileSystemException {
        throw StateError(
          'This book\'s local PDF files are missing from app storage. '
          'Remove it from your library and re-import the PDF.',
        );
      }
    }
    final manifest = await _decodeManifestFast(manifestJson);

    ReadingAnchor startAnchor = arg.initialAnchor ??
        const ReadingAnchor(chapterIndex: 0, blockId: 0);
    if (arg.initialAnchor == null) {
      final stored = await rust_lib.getReadingAnchor(bookId: arg.bookId);
      if (stored != null) {
        startAnchor = ReadingAnchor(
          chapterIndex: stored.chapterIndex,
          blockId: stored.blockId,
          utf16Offset: stored.utf16Offset,
        );
      }
    }

    final maxChapter = math.max(0, manifest.chapters.length - 1);
    final targetChapter = startAnchor.chapterIndex.clamp(0, maxChapter);
    if (targetChapter != startAnchor.chapterIndex) {
      startAnchor = ReadingAnchor(
        chapterIndex: targetChapter,
        blockId: 0,
      );
    }

    final typography = ref.read(typographyProvider);
    final viewportSize = arg.initialViewportSize;
    final contentInsets = arg.initialContentInsets;
    final currentEntry = await _loadAndPaginateChapter(
      bookId: arg.bookId,
      bookDir: bookDir,
      manifest: manifest,
      chapterIndex: targetChapter,
      typography: typography,
      viewportSize: viewportSize,
      contentInsets: contentInsets,
      generation: _generation,
    );

    final initialPageIdx = findPageForAnchor(currentEntry.pages, startAnchor);
    final virtualPages = _flattenWindow(null, currentEntry, null);
    if (initialPageIdx < virtualPages.length) {
      _warmWindowAround(virtualPages, initialPageIdx);
    }

    _schedulePrewarmAdjacent(targetChapter);

    return ReaderState(
      manifest: manifest,
      bookDir: bookDir,
      currentChapterIndex: targetChapter,
      prevChapter: null,
      currentChapter: currentEntry,
      nextChapter: null,
      virtualPages: virtualPages,
      currentVirtualIndex: initialPageIdx,
      currentAnchor: startAnchor,
      committedTypography: typography,
      viewportSize: viewportSize,
      contentInsets: contentInsets,
    );
  }

  /// Handles `PageView.onPageChanged` settlement, debouncing position saves by
  /// 400ms and rebasing the 3-chapter rolling window on chapter cross-overs.
  /// Returns a rebased virtual page index if the window shifted `prevChapter`.
  Future<int?> onVirtualPageSettled(int virtualIndex) async {
    final current = state.valueOrNull;
    if (current == null ||
        virtualIndex < 0 ||
        virtualIndex >= current.virtualPages.length) {
      return null;
    }

    final refPage = current.virtualPages[virtualIndex];
    final slice = refPage.slice;
    _warmWindowAround(current.virtualPages, virtualIndex);

    final newAnchor = slice.firstAnchor;
    final settledChapter = slice.chapterIndex;

    if (settledChapter == current.currentChapterIndex) {
      final updated = current.copyWith(
        currentVirtualIndex: virtualIndex,
        currentAnchor: newAnchor,
      );
      state = AsyncData(updated);
      _scheduleSaveReadingPosition(updated);
      return null;
    }

    // Crossed a chapter boundary: rebase the 3-chapter window around settledChapter.
    final movingForward = settledChapter > current.currentChapterIndex;
    ChapterWindowEntry? nextPrev;
    late final ChapterWindowEntry newCurrent;
    ChapterWindowEntry? nextNext;

    if (movingForward &&
        current.nextChapter != null &&
        current.nextChapter!.chapter.chapterIndex == settledChapter) {
      nextPrev = current.currentChapter;
      newCurrent = current.nextChapter!;
      nextNext = null;
    } else if (!movingForward &&
        current.prevChapter != null &&
        current.prevChapter!.chapter.chapterIndex == settledChapter) {
      nextPrev = null;
      newCurrent = current.prevChapter!;
      nextNext = current.currentChapter;
    } else {
      newCurrent = await _loadAndPaginateChapter(
        bookId: current.manifest.bookId,
        bookDir: current.bookDir,
        manifest: current.manifest,
        chapterIndex: settledChapter,
        typography: current.committedTypography,
        viewportSize: current.viewportSize,
        contentInsets: current.contentInsets,
        generation: _generation,
      );
    }

    final rebasedPages = _flattenWindow(nextPrev, newCurrent, nextNext);
    final localPage = slice.pageIndex
        .clamp(0, math.max(0, newCurrent.pages.length - 1))
        .toInt();
    final rebasedVirtualIdx = (nextPrev?.pages.length ?? 0) + localPage;

    final updated = current.copyWith(
      currentChapterIndex: settledChapter,
      prevChapter: nextPrev,
      clearPrev: nextPrev == null,
      currentChapter: newCurrent,
      nextChapter: nextNext,
      clearNext: nextNext == null,
      virtualPages: rebasedPages,
      currentVirtualIndex: rebasedVirtualIdx,
      currentAnchor: newAnchor,
    );
    state = AsyncData(updated);
    _scheduleSaveReadingPosition(updated);
    _schedulePrewarmAdjacent(settledChapter);

    return rebasedVirtualIdx != virtualIndex ? rebasedVirtualIdx : null;
  }

  /// Jumps directly to an immutable [ReadingAnchor] (from TOC or FTS search),
  /// returning the resolved virtual page index for the attached `PageController`.
  Future<int> jumpToAnchor(ReadingAnchor target) async {
    final current = state.valueOrNull;
    if (current == null) return 0;

    final maxChapter = math.max(0, current.manifest.chapters.length - 1);
    final chapterIdx = target.chapterIndex.clamp(0, maxChapter);

    if (chapterIdx == current.currentChapterIndex) {
      final localIdx = findPageForAnchor(current.currentChapter.pages, target);
      final virtualIdx = (current.prevChapter?.pages.length ?? 0) + localIdx;
      final updated = current.copyWith(
        currentVirtualIndex: virtualIdx,
        currentAnchor: target,
      );
      state = AsyncData(updated);
      _scheduleSaveReadingPosition(updated);
      return virtualIdx;
    }

    final gen = ++_generation;
    _prewarmTimer?.cancel();

    final entry = await _loadAndPaginateChapter(
      bookId: current.manifest.bookId,
      bookDir: current.bookDir,
      manifest: current.manifest,
      chapterIndex: chapterIdx,
      typography: current.committedTypography,
      viewportSize: current.viewportSize,
      contentInsets: current.contentInsets,
      generation: gen,
    );
    if (gen != _generation) return current.currentVirtualIndex;

    final localIdx = findPageForAnchor(entry.pages, target);
    final virtualPages = _flattenWindow(null, entry, null);
    final updated = current.copyWith(
      currentChapterIndex: chapterIdx,
      clearPrev: true,
      currentChapter: entry,
      clearNext: true,
      virtualPages: virtualPages,
      currentVirtualIndex: localIdx,
      currentAnchor: target,
    );
    state = AsyncData(updated);
    _scheduleSaveReadingPosition(updated);
    _schedulePrewarmAdjacent(chapterIdx);
    return localIdx;
  }

  /// Jumps across the entire book for normalized slider ratio `[0.0, 1.0]`,
  /// landing on page 1 at `0.0` and the final page of the last chapter at `1.0`.
  Future<int> jumpToBookRatio(double ratio) async {
    final current = state.valueOrNull;
    if (current == null || current.manifest.chapters.isEmpty) return 0;

    final clamped = ratio.clamp(0.0, 1.0);
    final resolved = current.resolveBookRatio(clamped);
    final maxCh = current.manifest.chapters.length - 1;
    final targetCh = resolved.chapterIndex.clamp(0, maxCh);

    final sameChapter = targetCh == current.currentChapterIndex;
    late final ChapterWindowEntry entry;
    if (sameChapter) {
      entry = current.currentChapter;
    } else {
      final gen = ++_generation;
      _prewarmTimer?.cancel();
      entry = await _loadAndPaginateChapter(
        bookId: current.manifest.bookId,
        bookDir: current.bookDir,
        manifest: current.manifest,
        chapterIndex: targetCh,
        typography: current.committedTypography,
        viewportSize: current.viewportSize,
        contentInsets: current.contentInsets,
        generation: gen,
      );
      if (gen != _generation) return current.currentVirtualIndex;
    }

    final pageCount = math.max(1, entry.pages.length);
    final localIdx = clamped <= 0.0
        ? 0
        : clamped >= 1.0
            ? pageCount - 1
            : (resolved.chapterFraction * (pageCount - 1))
                .round()
                .clamp(0, pageCount - 1);
    final anchor = entry.pages[localIdx].firstAnchor;

    if (sameChapter) {
      final virtualIdx = (current.prevChapter?.pages.length ?? 0) + localIdx;
      final updated = current.copyWith(
        currentVirtualIndex: virtualIdx,
        currentAnchor: anchor,
      );
      state = AsyncData(updated);
      _scheduleSaveReadingPosition(updated);
      return virtualIdx;
    }

    final virtualPages = _flattenWindow(null, entry, null);
    final updated = current.copyWith(
      currentChapterIndex: targetCh,
      clearPrev: true,
      currentChapter: entry,
      clearNext: true,
      virtualPages: virtualPages,
      currentVirtualIndex: localIdx,
      currentAnchor: anchor,
    );
    state = AsyncData(updated);
    _scheduleSaveReadingPosition(updated);
    _schedulePrewarmAdjacent(targetCh);
    return localIdx;
  }

  void beginTypographyScrub() {
    final current = state.valueOrNull;
    if (current == null || current.scrub is ActiveScrub) return;
    state = AsyncData(
      current.copyWith(
        scrub: ActiveScrub(
          preview: current.committedTypography,
          lockedAnchor: current.currentAnchor,
        ),
      ),
    );
  }

  void updateLiveTypographyPreview(TypographySettings next) {
    final current = state.valueOrNull;
    if (current == null) return;

    ref.read(typographyProvider.notifier).update(next);
    if (!current.committedTypography.requiresRepagination(next)) {
      state = AsyncData(current.copyWith(committedTypography: next));
      return;
    }

    final anchor = current.lockedPreviewAnchor ?? current.currentAnchor;
    state = AsyncData(
      current.copyWith(
        scrub: ActiveScrub(preview: next, lockedAnchor: anchor),
      ),
    );
  }

  Future<int?> commitTypography(TypographySettings next) async {
    ref.read(typographyProvider.notifier).update(next);
    final current = state.valueOrNull;
    if (current == null) return null;

    final anchor = current.lockedPreviewAnchor ?? current.currentAnchor;
    if (!current.committedTypography.requiresRepagination(next)) {
      ChapterWindowEntry reRegister(ChapterWindowEntry entry) {
        painterPool.evictChapter(entry.chapter.chapterIndex);
        painterPool.registerChapter(
          entry.chapter,
          next,
          current.viewportSize.width,
          textDirection: current.manifest.resolveIsRtl(next.directionMode)
              ? TextDirection.rtl
              : TextDirection.ltr,
        );
        final refreshedHighlights = _expandHighlights(
          entry.chapter,
          entry.rawAnnotations,
          next.palette.isDark,
        );
        return entry.copyWith(highlights: refreshedHighlights);
      }

      final nextCurrent = reRegister(current.currentChapter);
      final nextPrev =
          current.prevChapter != null ? reRegister(current.prevChapter!) : null;
      final nextNext =
          current.nextChapter != null ? reRegister(current.nextChapter!) : null;
      final nextPages = _flattenWindow(nextPrev, nextCurrent, nextNext);
      final clampedIdx = nextPages.isEmpty
          ? 0
          : current.currentVirtualIndex.clamp(0, nextPages.length - 1);
      if (nextPages.isNotEmpty) {
        painterPool.warmPage(nextPages[clampedIdx].slice);
      }
      state = AsyncData(
        current.copyWith(
          prevChapter: nextPrev,
          clearPrev: nextPrev == null,
          currentChapter: nextCurrent,
          nextChapter: nextNext,
          clearNext: nextNext == null,
          virtualPages: nextPages,
          currentVirtualIndex: clampedIdx,
          committedTypography: next,
          scrub: const IdleScrub(),
        ),
      );
      return null;
    }

    return _repaginateSingleWindow(
      current: current,
      anchor: anchor,
      typography: next,
    );
  }

  Future<int?> updateViewportSize(Size size, [EdgeInsets? insets]) async {
    final current = state.valueOrNull;
    if (current == null || size.width <= 0 || size.height <= 0) return null;
    final nextInsets = insets ?? current.contentInsets;
    final sizeSame = (current.viewportSize.width - size.width).abs() < 1.0 &&
        (current.viewportSize.height - size.height).abs() < 1.0;
    final insetsSame =
        (current.contentInsets.top - nextInsets.top).abs() < 1.0 &&
            (current.contentInsets.bottom - nextInsets.bottom).abs() < 1.0;
    if (sizeSame && insetsSame) return null;

    return _repaginateSingleWindow(
      current: current,
      anchor: current.currentAnchor,
      typography: current.committedTypography,
      viewportSize: size,
      contentInsets: nextInsets,
    );
  }

  Future<int?> _repaginateSingleWindow({
    required ReaderState current,
    required ReadingAnchor anchor,
    required TypographySettings typography,
    Size? viewportSize,
    EdgeInsets? contentInsets,
  }) async {
    final gen = ++_generation;
    _prewarmTimer?.cancel();
    painterPool.clear();

    final resolvedViewport = viewportSize ?? current.viewportSize;
    final resolvedInsets = contentInsets ?? current.contentInsets;
    final repaginated = await _paginateChapter(
      chapter: current.currentChapter.chapter,
      rawAnnotations: current.currentChapter.rawAnnotations,
      highlights: current.currentChapter.highlights,
      typography: typography,
      viewportSize: resolvedViewport,
      contentInsets: resolvedInsets,
      textDirection: current.manifest.resolveIsRtl(typography.directionMode)
          ? TextDirection.rtl
          : TextDirection.ltr,
      generation: gen,
    );
    if (gen != _generation) return null;

    final targetIdx = findPageForAnchor(repaginated.pages, anchor);
    final flattened = _flattenWindow(null, repaginated, null);
    if (targetIdx < flattened.length) {
      _warmWindowAround(flattened, targetIdx);
    }

    state = AsyncData(
      current.copyWith(
        clearPrev: true,
        currentChapter: repaginated,
        clearNext: true,
        virtualPages: flattened,
        currentVirtualIndex: targetIdx,
        currentAnchor: anchor,
        committedTypography: typography,
        scrub: const IdleScrub(),
        viewportSize: resolvedViewport,
        contentInsets: resolvedInsets,
      ),
    );
    _schedulePrewarmAdjacent(current.currentChapterIndex);
    return targetIdx;
  }

  Future<int> reloadAfterReflow() async {
    final current = state.valueOrNull;
    if (current == null) return 0;

    final gen = ++_generation;
    _prewarmTimer?.cancel();
    painterPool.clear();

    final manifestJson =
        await File(p.join(current.bookDir, 'manifest.json')).readAsString();
    final freshManifest = await _decodeManifestFast(manifestJson);

    var remappedAnchor = current.currentAnchor;
    try {
      final stored =
          await rust_lib.getReadingAnchor(bookId: freshManifest.bookId);
      if (stored != null) {
        remappedAnchor = ReadingAnchor(
          chapterIndex: stored.chapterIndex,
          blockId: stored.blockId,
          utf16Offset: stored.utf16Offset,
        );
      }
    } on Exception catch (_) {}

    final maxChapter = math.max(0, freshManifest.chapters.length - 1);
    final targetChapter = remappedAnchor.chapterIndex.clamp(0, maxChapter);
    if (targetChapter != remappedAnchor.chapterIndex) {
      remappedAnchor = ReadingAnchor(
        chapterIndex: targetChapter,
        blockId: 0,
      );
    }

    final entry = await _loadAndPaginateChapter(
      bookId: freshManifest.bookId,
      bookDir: current.bookDir,
      manifest: freshManifest,
      chapterIndex: targetChapter,
      typography: current.committedTypography,
      viewportSize: current.viewportSize,
      contentInsets: current.contentInsets,
      generation: gen,
    );
    if (gen != _generation) return current.currentVirtualIndex;

    final targetIdx = findPageForAnchor(entry.pages, remappedAnchor);
    final virtualPages = _flattenWindow(null, entry, null);
    if (targetIdx < virtualPages.length) {
      painterPool.warmPage(virtualPages[targetIdx].slice);
    }

    state = AsyncData(
      current.copyWith(
        manifest: freshManifest,
        currentChapterIndex: targetChapter,
        clearPrev: true,
        currentChapter: entry,
        clearNext: true,
        virtualPages: virtualPages,
        currentVirtualIndex: targetIdx,
        currentAnchor: remappedAnchor,
      ),
    );
    _schedulePrewarmAdjacent(targetChapter);
    return targetIdx;
  }

  Future<void> reloadCurrentChapterHighlights() async {
    final current = state.valueOrNull;
    if (current == null) return;
    final raw = await _loadRawAnnotations(
      current.manifest.bookId,
      current.currentChapterIndex,
    );
    _applyCurrentAnnotations(current, raw);
  }

  ChapterWindowEntry? _windowEntryForChapter(ReaderState s, int chapterIndex) {
    if (s.currentChapter.chapter.chapterIndex == chapterIndex) {
      return s.currentChapter;
    }
    if (s.prevChapter?.chapter.chapterIndex == chapterIndex) {
      return s.prevChapter;
    }
    if (s.nextChapter?.chapter.chapterIndex == chapterIndex) {
      return s.nextChapter;
    }
    return null;
  }

  Future<void> saveHighlightAnnotation({
    required ActiveTextSelection selection,
    required HighlightColorToken color,
    String? noteMarkdown,
    int? chapterIndexOverride,
  }) async {
    final current = state.valueOrNull;
    if (current == null) return;
    final targetChapter = chapterIndexOverride ?? current.currentChapterIndex;
    final entry = _windowEntryForChapter(current, targetChapter) ??
        current.currentChapter;
    final norm = selection.normalized;
    final payload = SelectionResolver.extractPayload(
      selection: norm,
      chapter: entry.chapter,
    );
    if (payload.quotedText.isEmpty) return;

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    final annotationId = norm.existingAnnotationId ??
        'hl_${targetChapter}_${norm.start.blockId}_${norm.start.utf16Offset}_$nowMs';

    final newStored = StoredHighlight(
      annotationId: annotationId,
      bookId: current.manifest.bookId,
      kind: AnnotationKind.highlight,
      chapterIndex: targetChapter,
      startBlockId: norm.start.blockId,
      startUtf16: norm.start.utf16Offset,
      endBlockId: norm.end.blockId,
      endUtf16: norm.end.utf16Offset,
      quotedText: payload.quotedText,
      noteMarkdown: noteMarkdown,
      colorToken: color.token,
      sourceAnchorsJson: payload.sourceAnchorsJson,
      createdAtMs: PlatformInt64Util.from(nowMs),
      updatedAtHlc: '',
    );

    _applyChapterAnnotations(current, targetChapter, [
      for (final existing in entry.rawAnnotations)
        if (existing.annotationId != annotationId) existing,
      newStored,
    ]);

    try {
      await rust_lib.upsertAnnotation(
        input: UpsertAnnotationInput(
          annotationId: annotationId,
          bookId: current.manifest.bookId,
          kind: AnnotationKind.highlight,
          chapterIndex: targetChapter,
          startBlockId: norm.start.blockId,
          startUtf16: norm.start.utf16Offset,
          endBlockId: norm.end.blockId,
          endUtf16: norm.end.utf16Offset,
          quotedText: payload.quotedText,
          noteMarkdown: noteMarkdown,
          colorToken: color.token,
          sourceAnchorsJson: payload.sourceAnchorsJson,
          createdAtMs: PlatformInt64Util.from(nowMs),
        ),
      );
    } on Exception catch (_) {}
  }

  Future<void> deleteHighlightAnnotation(
    String annotationId, {
    int? chapterIndexOverride,
  }) async {
    final current = state.valueOrNull;
    if (current == null) return;
    final targetChapter = chapterIndexOverride ?? current.currentChapterIndex;
    final entry = _windowEntryForChapter(current, targetChapter) ??
        current.currentChapter;
    _applyChapterAnnotations(
      current,
      targetChapter,
      entry.rawAnnotations
          .where((h) => h.annotationId != annotationId)
          .toList(growable: false),
    );
    try {
      await rust_lib.deleteAnnotationTombstone(annotationId: annotationId);
    } on Exception catch (_) {}
  }

  void _applyCurrentAnnotations(
    ReaderState current,
    List<StoredHighlight> updatedRaw,
  ) =>
      _applyChapterAnnotations(current, current.currentChapterIndex, updatedRaw);

  void _applyChapterAnnotations(
    ReaderState current,
    int chapterIndex,
    List<StoredHighlight> updatedRaw,
  ) {
    final isDark = current.committedTypography.palette.isDark;
    ChapterWindowEntry? prev = current.prevChapter;
    ChapterWindowEntry cur = current.currentChapter;
    ChapterWindowEntry? next = current.nextChapter;

    if (cur.chapter.chapterIndex == chapterIndex) {
      cur = cur.copyWith(
        rawAnnotations: updatedRaw,
        highlights: _expandHighlights(cur.chapter, updatedRaw, isDark),
      );
    } else if (prev != null && prev.chapter.chapterIndex == chapterIndex) {
      prev = prev.copyWith(
        rawAnnotations: updatedRaw,
        highlights: _expandHighlights(prev.chapter, updatedRaw, isDark),
      );
    } else if (next != null && next.chapter.chapterIndex == chapterIndex) {
      next = next.copyWith(
        rawAnnotations: updatedRaw,
        highlights: _expandHighlights(next.chapter, updatedRaw, isDark),
      );
    }

    state = AsyncData(
      current.copyWith(
        prevChapter: prev,
        currentChapter: cur,
        nextChapter: next,
        virtualPages: _flattenWindow(prev, cur, next),
      ),
    );
  }

  void _schedulePrewarmAdjacent(int anchorChapter) {
    _prewarmTimer?.cancel();
    _prewarmTimer = Timer(const Duration(milliseconds: 350), () {
      unawaited(_prewarmAdjacent(anchorChapter, _generation));
    });
  }

  Future<void> _prewarmAdjacent(int anchorChapter, int gen) async {
    final current = state.valueOrNull;
    if (current == null ||
        gen != _generation ||
        current.currentChapterIndex != anchorChapter) {
      return;
    }

    final totalChapters = current.manifest.chapters.length;
    var updated = current;

    if (anchorChapter - 1 >= 0 && updated.prevChapter == null) {
      final prevEntry = await _loadAndPaginateChapter(
        bookId: updated.manifest.bookId,
        bookDir: updated.bookDir,
        manifest: updated.manifest,
        chapterIndex: anchorChapter - 1,
        typography: updated.committedTypography,
        viewportSize: updated.viewportSize,
        contentInsets: updated.contentInsets,
        generation: gen,
      );
      if (gen != _generation) return;
      final latest = state.valueOrNull;
      if (latest == null || latest.currentChapterIndex != anchorChapter) return;
      final delta = prevEntry.pages.length;
      updated = latest.copyWith(
        prevChapter: prevEntry,
        virtualPages: _flattenWindow(
          prevEntry,
          latest.currentChapter,
          latest.nextChapter,
        ),
        currentVirtualIndex: latest.currentVirtualIndex + delta,
      );
      state = AsyncData(updated);
    }

    if (anchorChapter + 1 < totalChapters && updated.nextChapter == null) {
      final nextEntry = await _loadAndPaginateChapter(
        bookId: updated.manifest.bookId,
        bookDir: updated.bookDir,
        manifest: updated.manifest,
        chapterIndex: anchorChapter + 1,
        typography: updated.committedTypography,
        viewportSize: updated.viewportSize,
        contentInsets: updated.contentInsets,
        generation: gen,
      );
      if (gen != _generation) return;
      final latest = state.valueOrNull;
      if (latest == null || latest.currentChapterIndex != anchorChapter) return;
      updated = latest.copyWith(
        nextChapter: nextEntry,
        virtualPages: _flattenWindow(
          latest.prevChapter,
          latest.currentChapter,
          nextEntry,
        ),
      );
      state = AsyncData(updated);
    }
  }

  void _scheduleSaveReadingPosition(ReaderState snapshot) {
    _saveDebounceTimer?.cancel();
    _saveDebounceTimer = Timer(const Duration(milliseconds: 400), () async {
      try {
        await rust_lib.saveReadingPosition(
          bookId: snapshot.manifest.bookId,
          chapterIndex: snapshot.currentAnchor.chapterIndex,
          blockId: snapshot.currentAnchor.blockId,
          utf16Offset: snapshot.currentAnchor.utf16Offset,
          progressRatio: snapshot.bookProgressRatio,
        );
      } on Exception {
        // Non-fatal in disconnected tests.
      }
    });
  }

  Future<ChapterWindowEntry> _loadAndPaginateChapter({
    required String bookId,
    required String bookDir,
    required BookManifest manifest,
    required int chapterIndex,
    required TypographySettings typography,
    required Size viewportSize,
    EdgeInsets contentInsets = const EdgeInsets.fromLTRB(0, 64, 0, 88),
    required int generation,
  }) async {
    final rawJson = await rust_lib.readChapterJson(
      bookDir: bookDir,
      chapterIndex: chapterIndex,
    );
    final chapter = await _decodeChapterFast(rawJson);
    final raw = await _loadRawAnnotations(bookId, chapterIndex);
    final highlights = _expandHighlights(
      chapter,
      raw,
      typography.palette.isDark,
    );

    return _paginateChapter(
      chapter: chapter,
      rawAnnotations: raw,
      highlights: highlights,
      typography: typography,
      viewportSize: viewportSize,
      contentInsets: contentInsets,
      textDirection: manifest.resolveIsRtl(typography.directionMode)
          ? TextDirection.rtl
          : TextDirection.ltr,
      generation: generation,
    );
  }

  Future<ChapterWindowEntry> _paginateChapter({
    required ChapterDoc chapter,
    required List<StoredHighlight> rawAnnotations,
    required List<HighlightRange> highlights,
    required TypographySettings typography,
    required Size viewportSize,
    EdgeInsets contentInsets = const EdgeInsets.fromLTRB(0, 64, 0, 88),
    TextDirection textDirection = TextDirection.ltr,
    required int generation,
  }) async {
    final paginator = ChapterPaginator(
      settings: typography,
      viewportWidth: viewportSize.width,
      viewportHeight: viewportSize.height,
      topPadding: contentInsets.top,
      bottomPadding: contentInsets.bottom,
      painterPool: painterPool,
      textDirection: textDirection,
    );
    var latestPages = const <PageSlice>[];
    await for (final batch in paginator.paginateIncremental(chapter)) {
      if (generation != _generation) break;
      latestPages = batch;
    }

    return ChapterWindowEntry(
      chapter: chapter,
      pages: latestPages,
      rawAnnotations: rawAnnotations,
      highlights: highlights,
      isComplete: true,
    );
  }

  Future<List<StoredHighlight>> _loadRawAnnotations(
    String bookId,
    int chapterIndex,
  ) async {
    try {
      return await rust_lib.listChapterAnnotations(
        bookId: bookId,
        chapterIndex: chapterIndex,
      );
    } on Exception {
      return const [];
    }
  }

  List<HighlightRange> _expandHighlights(
    ChapterDoc chapter,
    List<StoredHighlight> rawRows,
    bool isDark,
  ) {
    final ranges = <HighlightRange>[];
    for (final h in rawRows) {
      final color =
          HighlightColorToken.fromToken(h.colorToken).swatch(isDark: isDark);
      for (final b in chapter.blocks) {
        if (b.id < h.startBlockId || b.id > h.endBlockId) continue;
        final textLen = switch (b) {
          HeadingBlock() ||
          ParagraphBlock() ||
          BlockquoteBlock() ||
          CodeBlock() =>
            b.textLength,
          _ => 0,
        };
        if (textLen == 0) continue;
        final s = (b.id == h.startBlockId ? h.startUtf16 : 0).clamp(0, textLen);
        final e = (b.id == h.endBlockId ? h.endUtf16 : textLen).clamp(s, textLen);
        if (e > s) {
          ranges.add(
            HighlightRange(
              annotationId: h.annotationId,
              blockId: b.id,
              startUtf16: s,
              endUtf16: e,
              color: color,
            ),
          );
        }
      }
    }
    return ranges;
  }

  /// Eagerly warms laid-out [TextPainter]s for `[centerIndex - 1 .. centerIndex + 1]`
  /// so the first frame of a swipe, curl, or scroll never pays synchronous text layout cost.
  void _warmWindowAround(List<VirtualPageRef> pages, int centerIndex) {
    if (pages.isEmpty) return;
    final start = (centerIndex - 1).clamp(0, pages.length - 1);
    final end = (centerIndex + 1).clamp(0, pages.length - 1);
    for (var i = start; i <= end; i++) {
      final slice = pages[i].slice;
      painterPool.warmPage(slice);
      for (final el in slice.elements) {
        if (el is TextBlockSlice) {
          painterPool.acquire(slice.chapterIndex, el.blockId);
        }
      }
    }
  }

  static List<VirtualPageRef> _flattenWindow(
    ChapterWindowEntry? prev,
    ChapterWindowEntry current,
    ChapterWindowEntry? next,
  ) => <VirtualPageRef>[
      if (prev != null)
        for (final s in prev.pages) VirtualPageRef(entry: prev, slice: s),
      for (final s in current.pages) VirtualPageRef(entry: current, slice: s),
      if (next != null)
        for (final s in next.pages) VirtualPageRef(entry: next, slice: s),
    ];
}
