import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:kadambari/src/core/responsive/responsive_layout.dart';
import 'package:kadambari/src/core/theme/reader_theme.dart';
import 'package:kadambari/src/features/reader/pagination/models.dart';
import 'package:kadambari/src/features/reader/selection/selection_resolver.dart';
import 'package:kadambari/src/features/reader/selection/selection_toolbar.dart';
import 'package:kadambari/src/rust/storage/catalog.dart';
import 'package:path/path.dart' as p;

/// In-app notebook organized into per-book folders and a dedicated notes screen per book.
class HighlightsLibraryView extends StatefulWidget {
  const HighlightsLibraryView({
    super.key,
    required this.annotations,
    required this.books,
    required this.palette,
    required this.onOpenAnnotation,
    required this.onUpdateAnnotation,
    required this.onDeleteAnnotation,
    this.booksRootDir,
    this.selectedBookId,
    this.onSelectedBookChanged,
  });

  final List<LibraryAnnotationItem> annotations;
  final List<BookCatalogItem> books;
  final String? booksRootDir;
  final String? selectedBookId;
  final ValueChanged<String?>? onSelectedBookChanged;
  final KadambariThemePalette palette;
  final void Function(String bookId, ReadingAnchor anchor) onOpenAnnotation;
  final Future<void> Function({
    required LibraryAnnotationItem item,
    required String colorToken,
    String? noteMarkdown,
  }) onUpdateAnnotation;
  final Future<void> Function(String annotationId) onDeleteAnnotation;

  @override
  State<HighlightsLibraryView> createState() => _HighlightsLibraryViewState();
}

class _HighlightsLibraryViewState extends State<HighlightsLibraryView> {
  final TextEditingController _searchController = TextEditingController();
  String _query = '';
  bool _notesOnly = false;
  HighlightColorToken? _selectedColor;
  String? _internalSelectedBookId;

  String? get _activeBookId => widget.onSelectedBookChanged != null
      ? widget.selectedBookId
      : _internalSelectedBookId;

  void _setActiveBook(String? bookId) {
    if (_query.isNotEmpty) {
      _searchController.clear();
      _query = '';
    }
    if (widget.onSelectedBookChanged != null) {
      widget.onSelectedBookChanged!(bookId);
    } else {
      setState(() => _internalSelectedBookId = bookId);
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  bool _matchesNoteFilters(LibraryAnnotationItem item, String q) {
    if (_notesOnly && (item.noteMarkdown?.trim().isEmpty ?? true)) {
      return false;
    }
    if (_selectedColor != null &&
        HighlightColorToken.fromToken(item.colorToken) != _selectedColor) {
      return false;
    }
    if (q.isEmpty) return true;
    return item.quotedText.toLowerCase().contains(q) ||
        (item.noteMarkdown?.toLowerCase().contains(q) ?? false) ||
        item.bookTitle.toLowerCase().contains(q) ||
        (item.bookAuthor?.toLowerCase().contains(q) ?? false);
  }

  List<_BookNotesFolder> _buildFolders() {
    final q = _query.trim().toLowerCase();
    final byBook = <String, List<LibraryAnnotationItem>>{};
    for (final item in widget.annotations) {
      byBook.putIfAbsent(item.bookId, () => []).add(item);
    }
    final catalogById = {for (final b in widget.books) b.bookId: b};

    final folders = <_BookNotesFolder>[];
    for (final entry in byBook.entries) {
      final book = catalogById[entry.key];
      final sample = entry.value.first;
      final title = book?.title ?? sample.bookTitle;
      final author = book?.author ?? sample.bookAuthor;
      final matching = entry.value
          .where((item) => _matchesNoteFilters(item, ''))
          .toList(growable: false);
      if (matching.isEmpty) continue;
      if (q.isNotEmpty) {
        final bookMatches = title.toLowerCase().contains(q) ||
            (author?.toLowerCase().contains(q) ?? false);
        if (!bookMatches && !matching.any((i) => _matchesNoteFilters(i, q))) {
          continue;
        }
      }
      matching.sort(
        (a, b) => b.createdAtMs.toInt().compareTo(a.createdAtMs.toInt()),
      );
      folders.add(
        _BookNotesFolder(
          bookId: entry.key,
          title: title,
          author: author,
          coverRelPath: book?.coverRelPath,
          latestItem: matching.first,
        ),
      );
    }
    folders.sort(
      (a, b) => b.latestItem.createdAtMs
          .toInt()
          .compareTo(a.latestItem.createdAtMs.toInt()),
    );
    return folders;
  }

  String _resolveBookTitle(String bookId) {
    for (final b in widget.books) {
      if (b.bookId == bookId) return b.title;
    }
    for (final a in widget.annotations) {
      if (a.bookId == bookId) return a.bookTitle;
    }
    return 'Book Notes';
  }

  Future<void> _editAnnotation(LibraryAnnotationItem item) async {
    final res = await showHighlightNoteSheet(
      context: context,
      palette: widget.palette,
      quotedText: item.quotedText,
      initialColor: HighlightColorToken.fromToken(item.colorToken),
      initialNoteMarkdown: item.noteMarkdown,
    );
    if (res == null) return;
    await widget.onUpdateAnnotation(
      item: item,
      colorToken: res.color.token,
      noteMarkdown: res.noteMarkdown,
    );
  }

  Future<void> _confirmDelete(LibraryAnnotationItem item) async {
    final palette = widget.palette;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: palette.hudSurface,
        title: Text(
          'Delete Highlight?',
          style: TextStyle(color: palette.foreground),
        ),
        content: KadambariScrollableDialogContent(
          child: Text(
            'Remove this highlight and any attached note from "${item.bookTitle}"?',
            style: TextStyle(color: palette.mutedForeground),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Colors.redAccent.shade200,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed ?? false) {
      await widget.onDeleteAnnotation(item.annotationId);
    }
  }

  Widget _buildFilterChip({
    required Key chipKey,
    required KadambariThemePalette palette,
    required bool selected,
    required Color accentColor,
    required Widget avatar,
    required String label,
    required Color labelColor,
    required ValueChanged<bool> onSelected,
  }) =>
      Padding(
        padding: const EdgeInsets.only(right: 8),
        child: FilterChip(
          key: chipKey,
          showCheckmark: false,
          selectedColor: accentColor.withValues(alpha: 0.17),
          side: BorderSide(
            color: selected
                ? accentColor
                : palette.mutedForeground.withValues(alpha: 0.25),
          ),
          avatar: avatar,
          label: Text(
            label,
            style: TextStyle(
              color: labelColor,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            ),
          ),
          selected: selected,
          onSelected: onSelected,
        ),
      );

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    final activeBookId = _activeBookId;
    final border = OutlineInputBorder(
      borderRadius: BorderRadius.circular(14),
      borderSide: BorderSide(
        color: palette.mutedForeground.withValues(alpha: 0.18),
      ),
    );

    return PopScope(
      canPop: activeBookId == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && activeBookId != null) _setActiveBook(null);
      },
      child: CustomScrollView(
        slivers: [
          SliverAppBar(
            pinned: true,
            backgroundColor: palette.background,
            foregroundColor: palette.foreground,
            leading: activeBookId != null
                ? IconButton(
                    key: const ValueKey('notes_folder_back'),
                    icon: const Icon(Icons.arrow_back_rounded),
                    tooltip: 'All Book Folders',
                    onPressed: () => _setActiveBook(null),
                  )
                : null,
            title: Text(
              activeBookId == null
                  ? 'Notes & Highlights'
                  : _resolveBookTitle(activeBookId),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontWeight: FontWeight.w800,
                letterSpacing: -0.4,
                color: palette.foreground,
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: KadambariConstrainedBody(
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  KadambariResponsive.horizontalPaddingOf(context),
                  4,
                  KadambariResponsive.horizontalPaddingOf(context),
                  8,
                ),
                child: TextField(
                  key: const ValueKey('notes_search_input'),
                  controller: _searchController,
                  style: TextStyle(color: palette.foreground, fontSize: 14),
                  decoration: InputDecoration(
                    prefixIcon: Icon(
                      Icons.search_rounded,
                      color: palette.accent,
                      size: 20,
                    ),
                    suffixIcon: _query.isNotEmpty
                        ? IconButton(
                            icon: const Icon(Icons.close_rounded, size: 18),
                            onPressed: () {
                              _searchController.clear();
                              setState(() => _query = '');
                            },
                          )
                        : null,
                    hintText: activeBookId == null
                        ? 'Search book folders or notes…'
                        : 'Search highlights or notes in this book…',
                    hintStyle: TextStyle(
                      color: palette.mutedForeground,
                      fontSize: 13.5,
                    ),
                    filled: true,
                    fillColor: palette.hudSurface,
                    contentPadding: const EdgeInsets.symmetric(vertical: 10),
                    border: border,
                    enabledBorder: border,
                  ),
                  onChanged: (v) => setState(() => _query = v),
                ),
              ),
            ),
          ),
          SliverToBoxAdapter(
            child: KadambariConstrainedBody(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: EdgeInsets.symmetric(
                  horizontal: KadambariResponsive.horizontalPaddingOf(context),
                  vertical: 4,
                ),
                child: Row(
                  children: [
                    _buildFilterChip(
                      chipKey: const ValueKey('notes_filter_with_notes'),
                      palette: palette,
                      selected: _notesOnly,
                      accentColor: palette.accent,
                      avatar: Icon(
                        Icons.sticky_note_2_outlined,
                        size: 16,
                        color: _notesOnly
                            ? palette.accent
                            : palette.mutedForeground,
                      ),
                      label: 'With Notes',
                      labelColor:
                          _notesOnly ? palette.accent : palette.foreground,
                      onSelected: (v) => setState(() => _notesOnly = v),
                    ),
                    for (final token in HighlightColorToken.values)
                      _buildFilterChip(
                        chipKey: ValueKey('notes_color_${token.token}'),
                        palette: palette,
                        selected: _selectedColor == token,
                        accentColor: token.swatch(isDark: palette.isDark),
                        avatar: Container(
                          width: 12,
                          height: 12,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: token.swatch(isDark: palette.isDark),
                          ),
                        ),
                        label: token.label,
                        labelColor: palette.foreground,
                        onSelected: (selected) => setState(
                          () => _selectedColor = selected ? token : null,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          if (activeBookId == null)
            _buildFoldersSliver(context, palette)
          else
            _buildBookNotesSliver(context, palette, activeBookId),
        ],
      ),
    );
  }

  Widget _buildFoldersSliver(BuildContext context, KadambariThemePalette palette) {
    final folders = _buildFolders();
    if (folders.isEmpty) {
      return _NotesEmptySliver(
        icon: Icons.folder_outlined,
        title: widget.annotations.isEmpty
            ? 'No note folders yet'
            : 'No matching book folders',
        subtitle: widget.annotations.isEmpty
            ? 'Long-press any passage while reading to create a highlight or note. Each book gets its own folder here.'
            : 'Try clearing your search or filter chips.',
        palette: palette,
      );
    }
    final hPad = KadambariResponsive.horizontalPaddingOf(context);
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(hPad, 12, hPad, 96),
      sliver: SliverList.separated(
        itemCount: folders.length,
        separatorBuilder: (_, __) => const SizedBox(height: 12),
        itemBuilder: (_, index) => KadambariConstrainedBody(
          child: _BookNotesFolderCard(
            folder: folders[index],
            booksRootDir: widget.booksRootDir,
            palette: palette,
            onTap: () => _setActiveBook(folders[index].bookId),
          ),
        ),
      ),
    );
  }

  Widget _buildBookNotesSliver(
    BuildContext context,
    KadambariThemePalette palette,
    String bookId,
  ) {
    final q = _query.trim().toLowerCase();
    final items = widget.annotations
        .where((item) => item.bookId == bookId && _matchesNoteFilters(item, q))
        .toList(growable: false);
    if (items.isEmpty) {
      final hasAny = widget.annotations.any((a) => a.bookId == bookId);
      return _NotesEmptySliver(
        icon: Icons.bookmarks_outlined,
        title: hasAny
            ? 'No matching highlights'
            : 'No notes in "${_resolveBookTitle(bookId)}" yet',
        subtitle: hasAny
            ? 'Try clearing your search or filter chips.'
            : 'Long-press any passage while reading this book to highlight text or write a note.',
        palette: palette,
      );
    }
    final hPad = KadambariResponsive.horizontalPaddingOf(context);
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(hPad, 8, hPad, 96),
      sliver: SliverList.separated(
        itemCount: items.length,
        separatorBuilder: (_, __) => const SizedBox(height: 12),
        itemBuilder: (_, index) {
          final item = items[index];
          return KadambariConstrainedBody(
            child: _AnnotationCard(
              item: item,
              palette: palette,
              onTap: () => widget.onOpenAnnotation(
                item.bookId,
                ReadingAnchor(
                  chapterIndex: item.chapterIndex,
                  blockId: item.startBlockId,
                  utf16Offset: item.startUtf16,
                ),
              ),
              onEdit: () => unawaited(_editAnnotation(item)),
              onDelete: () => unawaited(_confirmDelete(item)),
            ),
          );
        },
      ),
    );
  }
}

class _NotesCardSurface extends StatelessWidget {
  const _NotesCardSurface({
    this.cardKey,
    required this.palette,
    required this.onTap,
    required this.child,
  });

  final Key? cardKey;
  final KadambariThemePalette palette;
  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) => Material(
        key: cardKey,
        color: palette.hudSurface,
        borderRadius: BorderRadius.circular(16),
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onTap,
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: palette.mutedForeground.withValues(alpha: 0.16),
              ),
            ),
            child: child,
          ),
        ),
      );
}

class _BookNotesFolder {
  const _BookNotesFolder({
    required this.bookId,
    required this.title,
    required this.latestItem,
    this.author,
    this.coverRelPath,
  });

  final String bookId;
  final String title;
  final String? author;
  final String? coverRelPath;
  final LibraryAnnotationItem latestItem;
}

class _BookNotesFolderCard extends StatelessWidget {
  const _BookNotesFolderCard({
    required this.folder,
    required this.booksRootDir,
    required this.palette,
    required this.onTap,
  });

  final _BookNotesFolder folder;
  final String? booksRootDir;
  final KadambariThemePalette palette;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final coverFile = (booksRootDir != null && folder.coverRelPath != null)
        ? File(p.join(booksRootDir!, folder.bookId, folder.coverRelPath!))
        : null;
    final preview = (folder.latestItem.noteMarkdown?.trim().isNotEmpty ?? false)
        ? folder.latestItem.noteMarkdown!.trim()
        : folder.latestItem.quotedText.trim();
    final fallback = Container(
      color: palette.accent.withValues(alpha: 0.14),
      child: Icon(Icons.folder_rounded, color: palette.accent, size: 26),
    );

    return _NotesCardSurface(
      cardKey: ValueKey('notes_folder_${folder.bookId}'),
      palette: palette,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            SizedBox(
              width: 48,
              height: 64,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: coverFile != null
                        ? Image(
                            image: ResizeImage(
                              FileImage(coverFile),
                              width: 144,
                            ),
                            fit: BoxFit.cover,
                            errorBuilder: (_, __, ___) => fallback,
                          )
                        : fallback,
                  ),
                  if (coverFile != null)
                    Positioned(
                      right: 2,
                      bottom: 2,
                      child: Container(
                        padding: const EdgeInsets.all(3),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.65),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Icon(
                          Icons.folder_rounded,
                          size: 11,
                          color: palette.accent,
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    folder.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: palette.foreground,
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  if (folder.author != null && folder.author!.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      folder.author!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: palette.mutedForeground,
                        fontSize: 12,
                      ),
                    ),
                  ],
                  const SizedBox(height: 5),
                  Text(
                    preview,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: palette.mutedForeground,
                      fontSize: 12.5,
                      fontStyle: FontStyle.italic,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            Icon(Icons.chevron_right_rounded, color: palette.mutedForeground),
          ],
        ),
      ),
    );
  }
}

class _NotesEmptySliver extends StatelessWidget {
  const _NotesEmptySliver({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.palette,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final KadambariThemePalette palette;

  @override
  Widget build(BuildContext context) => SliverFillRemaining(
        hasScrollBody: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(icon, size: 48, color: palette.mutedForeground),
                  const SizedBox(height: 12),
                  Text(
                    title,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: palette.foreground,
                      fontSize: 16.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    subtitle,
                    textAlign: TextAlign.start,
                    style: TextStyle(
                      color: palette.mutedForeground,
                      fontSize: 13.5,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
}

class _AnnotationCard extends StatelessWidget {
  const _AnnotationCard({
    required this.item,
    required this.palette,
    required this.onTap,
    required this.onEdit,
    required this.onDelete,
  });

  final LibraryAnnotationItem item;
  final KadambariThemePalette palette;
  final VoidCallback onTap;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final colorToken = HighlightColorToken.fromToken(item.colorToken);
    final swatch = colorToken.swatch(isDark: palette.isDark);
    final wash = colorToken.wash(isDark: palette.isDark);
    final hasNote =
        item.noteMarkdown != null && item.noteMarkdown!.trim().isNotEmpty;

    return _NotesCardSurface(
      palette: palette,
      onTap: onTap,
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              width: 5,
              decoration: BoxDecoration(
                color: swatch,
                borderRadius: const BorderRadius.horizontal(
                  left: Radius.circular(16),
                ),
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 8, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: palette.background,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            'Chapter ${item.chapterIndex + 1}',
                            style: TextStyle(
                              color: palette.accent,
                              fontSize: 11.5,
                              fontWeight: FontWeight.w700,
                              fontFeatures: KadambariResponsive.tabularFigures,
                            ),
                          ),
                        ),
                        const Spacer(),
                        IconButton(
                          key: ValueKey('edit_note_${item.annotationId}'),
                          icon: Icon(
                            Icons.edit_outlined,
                            size: 18,
                            color: palette.mutedForeground,
                          ),
                          tooltip: 'Edit Note & Color',
                          constraints: const BoxConstraints(
                            minWidth: kMinInteractiveDimension,
                            minHeight: kMinInteractiveDimension,
                          ),
                          onPressed: onEdit,
                        ),
                        IconButton(
                          key: ValueKey('delete_note_${item.annotationId}'),
                          icon: Icon(
                            Icons.delete_outline_rounded,
                            size: 18,
                            color: palette.mutedForeground,
                          ),
                          tooltip: 'Delete Highlight',
                          constraints: const BoxConstraints(
                            minWidth: kMinInteractiveDimension,
                            minHeight: kMinInteractiveDimension,
                          ),
                          onPressed: onDelete,
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: wash.withValues(alpha: 0.22),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        item.quotedText,
                        style: TextStyle(
                          color: palette.foreground,
                          fontSize: 13.5,
                          height: 1.45,
                        ),
                      ),
                    ),
                    if (hasNote) ...[
                      const SizedBox(height: 8),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Icon(
                              Icons.notes_rounded,
                              size: 15,
                              color: palette.accent,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              item.noteMarkdown!.trim(),
                              style: TextStyle(
                                color: palette.foreground,
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                                height: 1.4,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
