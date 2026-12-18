import 'dart:async';
import 'package:flutter/material.dart';
import 'package:kadambari/src/core/responsive/responsive_layout.dart';
import 'package:kadambari/src/core/theme/reader_theme.dart';
import 'package:kadambari/src/features/reader/pagination/models.dart';
import 'package:kadambari/src/rust/api/library.dart' as rust_lib;
import 'package:kadambari/src/rust/storage/db.dart';

typedef FtsSearchFn = Future<List<FtsSearchHit>> Function({
  String? bookId,
  required String rawQuery,
  required int limit,
});

Future<void> showGlobalSearchSheet({
  required BuildContext context,
  String? bookIdFilter,
  String? bookTitle,
  required KadambariThemePalette palette,
  required void Function(String bookId, ReadingAnchor anchor) onSelectHit,
  FtsSearchFn? searchOverride,
}) => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    constraints: KadambariResponsive.sheetConstraints(),
    backgroundColor: palette.hudSurface,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
    ),
    builder: (ctx) => GlobalSearchSheet(
      bookIdFilter: bookIdFilter,
      bookTitle: bookTitle,
      palette: palette,
      onSelectHit: (bookId, anchor) {
        Navigator.of(ctx).pop();
        onSelectHit(bookId, anchor);
      },
      searchOverride: searchOverride,
    ),
  );

class GlobalSearchSheet extends StatefulWidget {

  const GlobalSearchSheet({
    super.key,
    this.bookIdFilter,
    this.bookTitle,
    required this.palette,
    required this.onSelectHit,
    this.searchOverride,
  });
  final String? bookIdFilter;
  final String? bookTitle;
  final KadambariThemePalette palette;
  final void Function(String bookId, ReadingAnchor anchor) onSelectHit;
  final FtsSearchFn? searchOverride;

  @override
  State<GlobalSearchSheet> createState() => _GlobalSearchSheetState();
}

class _GlobalSearchSheetState extends State<GlobalSearchSheet> {
  final TextEditingController _queryController = TextEditingController();
  Timer? _debounceTimer;
  List<FtsSearchHit> _results = const [];
  bool _loading = false;
  int _searchGen = 0;

  @override
  void dispose() {
    _debounceTimer?.cancel();
    _queryController.dispose();
    super.dispose();
  }

  void _onQueryChanged(String raw) {
    _debounceTimer?.cancel();
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      setState(() {
        _results = const [];
        _loading = false;
      });
      return;
    }

    setState(() => _loading = true);
    _debounceTimer = Timer(const Duration(milliseconds: 80), () {
      unawaited(_executeSearch(trimmed));
    });
  }

  Future<void> _executeSearch(String query) async {
    final gen = ++_searchGen;
    final fn = widget.searchOverride ?? rust_lib.searchLibraryFts;
    try {
      final hits = await fn(
        bookId: widget.bookIdFilter,
        rawQuery: query,
        limit: 40,
      );
      if (!mounted || gen != _searchGen) return;
      setState(() {
        _results = hits;
        _loading = false;
      });
    } on Exception {
      if (!mounted || gen != _searchGen) return;
      setState(() {
        _results = const [];
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    final maxHeight = MediaQuery.sizeOf(context).height * 0.82;
    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;

    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: Padding(
          padding: EdgeInsets.only(bottom: bottomInset),
          child: Column(
            children: [
            const SizedBox(height: 10),
            Container(
              width: 38,
              height: 4,
              decoration: BoxDecoration(
                color: palette.mutedForeground.withValues(alpha: 0.35),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
              child: TextField(
                key: const ValueKey('global_search_input'),
                controller: _queryController,
                autofocus: true,
                style: TextStyle(color: palette.foreground, fontSize: 15),
                decoration: InputDecoration(
                  hintText: widget.bookTitle != null
                      ? 'Search in "${widget.bookTitle}"…'
                      : 'Search across your entire library…',
                  hintStyle: TextStyle(color: palette.mutedForeground),
                  prefixIcon: Icon(
                    Icons.search_rounded,
                    color: palette.accent,
                  ),
                  suffixIcon: _queryController.text.isNotEmpty
                      ? IconButton(
                          icon: Icon(
                            Icons.clear_rounded,
                            color: palette.mutedForeground,
                          ),
                          onPressed: () {
                            _queryController.clear();
                            _onQueryChanged('');
                          },
                        )
                      : null,
                  filled: true,
                  fillColor: palette.background.withValues(alpha: 0.7),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide.none,
                  ),
                ),
                onChanged: _onQueryChanged,
              ),
            ),
            if (_loading)
              LinearProgressIndicator(
                minHeight: 2,
                color: palette.accent,
                backgroundColor: Colors.transparent,
              ),
            Expanded(
              child: _results.isEmpty
                  ? Center(
                      child: _queryController.text.trim().isEmpty
                        ? Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 24),
                            child: Text(
                              'Type keywords or quoted phrases to search offline FTS5.',
                              style: TextStyle(
                                color: palette.mutedForeground,
                                fontSize: 13.5,
                              ),
                            ),
                          )
                        : Text(
                            _loading ? 'Searching…' : 'No matches found.',
                            style: TextStyle(
                              color: palette.mutedForeground,
                              fontSize: 13.5,
                            ),
                          ),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                      itemCount: _results.length,
                      separatorBuilder: (_, __) => Divider(
                        height: 1,
                        color: palette.mutedForeground.withValues(alpha: 0.16),
                      ),
                      itemBuilder: (context, idx) {
                        final hit = _results[idx];
                        return ListTile(
                          contentPadding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 6,
                          ),
                          title: Text(
                            'Chapter ${hit.chapterIndex + 1} · Paragraph ${hit.blockId}',
                            style: TextStyle(
                              color: palette.accent,
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              fontFeatures: KadambariResponsive.tabularFigures,
                            ),
                          ),
                          subtitle: Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: RichText(
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              text: buildHighlightedSnippetSpan(
                                hit.snippet,
                                palette,
                              ),
                            ),
                          ),
                          onTap: () => widget.onSelectHit(
                            hit.bookId,
                            ReadingAnchor(
                              chapterIndex: hit.chapterIndex,
                              blockId: hit.blockId,
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
        ),
      ),
    );
  }
}

/// Parses Rust FTS5 `\x01...\x02` highlight sentinel spans into accented [TextSpan] runs.
TextSpan buildHighlightedSnippetSpan(
  String snippet,
  KadambariThemePalette palette,
) {
  final baseStyle = TextStyle(
    color: palette.foreground,
    fontSize: 13.5,
    height: 1.4,
  );
  final highlightStyle = baseStyle.copyWith(
    color: palette.accent,
    backgroundColor: palette.accent.withValues(alpha: 0.16),
    fontWeight: FontWeight.w700,
  );

  final children = <TextSpan>[];
  var cursor = 0;
  while (cursor < snippet.length) {
    final startSentinel = snippet.indexOf('\x01', cursor);
    if (startSentinel < 0) {
      children.add(TextSpan(text: snippet.substring(cursor)));
      break;
    }
    if (startSentinel > cursor) {
      children.add(TextSpan(text: snippet.substring(cursor, startSentinel)));
    }
    final endSentinel = snippet.indexOf('\x02', startSentinel + 1);
    if (endSentinel < 0) {
      children.add(TextSpan(text: snippet.substring(startSentinel + 1)));
      break;
    }
    final highlighted = snippet.substring(startSentinel + 1, endSentinel);
    if (highlighted.isNotEmpty) {
      children.add(TextSpan(text: highlighted, style: highlightStyle));
    }
    cursor = endSentinel + 1;
  }

  return TextSpan(style: baseStyle, children: children);
}
