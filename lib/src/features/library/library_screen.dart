import 'dart:io';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:vellum/src/core/theme/dark_theme_customizer.dart';
import 'package:vellum/src/core/theme/reader_theme.dart';
import 'package:vellum/src/features/library/state/library_controller.dart';
import 'package:vellum/src/features/library/widgets/global_search_sheet.dart';
import 'package:vellum/src/features/library/widgets/highlights_library_view.dart';
import 'package:vellum/src/features/library/widgets/library_dialogs.dart';
import 'package:vellum/src/features/reader/pagination/models.dart';
import 'package:vellum/src/features/reader/reader_screen.dart';
import 'package:vellum/src/rust/storage/catalog.dart';

class BookshelfLibraryScreen extends ConsumerStatefulWidget {
  const BookshelfLibraryScreen({super.key});

  @override
  ConsumerState<BookshelfLibraryScreen> createState() =>
      _BookshelfLibraryScreenState();
}

class _BookshelfLibraryScreenState
    extends ConsumerState<BookshelfLibraryScreen> {
  int _selectedTabIndex = 0;
  String? _selectedNotesBookId;

  void _openBookNotesFolder(String bookId) {
    setState(() {
      _selectedTabIndex = 1;
      _selectedNotesBookId = bookId;
    });
  }

  Future<void> _pickAndImportBooks() async {
    final result = await FilePicker.platform.pickFiles(
      dialogTitle: 'Import Books (PDF, EPUB, DOCX)',
      type: FileType.custom,
      allowedExtensions: const ['pdf', 'epub', 'docx', 'doc'],
      allowMultiple: true,
    );
    if (result == null) return;
    final paths = result.paths.whereType<String>().toList();
    if (paths.isNotEmpty) {
      await ref.read(libraryControllerProvider.notifier).importBookPaths(paths);
    }
  }

  Future<void> _openBook(
    BuildContext context,
    String bookId, {
    ReadingAnchor? anchor,
  }) async {
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => VellumReaderScreen(
          bookId: bookId,
          initialAnchor: anchor,
        ),
      ),
    );
    if (mounted) {
      await ref.read(libraryControllerProvider.notifier).refreshBooks();
    }
  }

  @override
  Widget build(BuildContext context) {
    final asyncState = ref.watch(libraryControllerProvider);
    final palette = ref.watch(typographyProvider).palette;

    return Scaffold(
      backgroundColor: palette.background,
      floatingActionButton: _selectedTabIndex == 0
          ? FloatingActionButton.extended(
              key: const ValueKey('import_pdf_fab'),
              backgroundColor: palette.accent,
              foregroundColor: Colors.white,
              onPressed: _pickAndImportBooks,
              icon: const Icon(Icons.add_rounded),
              label: const Text('Import Book'),
            )
          : null,
      bottomNavigationBar: NavigationBar(
        key: const ValueKey('vellum_bottom_nav'),
        selectedIndex: _selectedTabIndex,
        backgroundColor: palette.hudSurface,
        indicatorColor: palette.accent.withValues(alpha: 0.16),
        onDestinationSelected: (idx) => setState(() {
          _selectedTabIndex = idx;
          if (idx == 1) {
            _selectedNotesBookId = null;
          }
        }),
        destinations: [
          NavigationDestination(
            icon: Icon(
              Icons.collections_bookmark_outlined,
              color: palette.mutedForeground,
            ),
            selectedIcon: Icon(
              Icons.collections_bookmark,
              color: palette.accent,
            ),
            label: 'Library',
          ),
          NavigationDestination(
            icon: Icon(
              Icons.bookmarks_outlined,
              color: palette.mutedForeground,
            ),
            selectedIcon: Icon(Icons.bookmarks, color: palette.accent),
            label: 'Notes',
          ),
        ],
      ),
      body: asyncState.when(
        loading: () => Center(
          child: CircularProgressIndicator(color: palette.accent),
        ),
        error: (err, _) => Center(
          child: Text(
            'Unable to load library: $err',
            style: TextStyle(color: palette.foreground),
          ),
        ),
        data: (state) {
          if (_selectedTabIndex == 1) {
            final controller = ref.read(libraryControllerProvider.notifier);
            return HighlightsLibraryView(
              annotations: state.annotations,
              books: state.books,
              booksRootDir: state.booksRootDir,
              selectedBookId: _selectedNotesBookId,
              onSelectedBookChanged: (bookId) =>
                  setState(() => _selectedNotesBookId = bookId),
              palette: palette,
              onOpenAnnotation: (bookId, anchor) =>
                  _openBook(context, bookId, anchor: anchor),
              onUpdateAnnotation: controller.updateAnnotationNoteAndColor,
              onDeleteAnnotation: controller.deleteAnnotation,
            );
          }
          return _buildLibraryScroll(context, state, palette);
        },
      ),
    );
  }

  Widget _buildLibraryScroll(
    BuildContext context,
    LibraryState state,
    VellumThemePalette palette,
  ) {
    final width = MediaQuery.sizeOf(context).width;
    final crossAxisCount = width >= 960
        ? 4
        : width >= 640
            ? 3
            : 2;
    final readingNow = state.readingNowBooks;
    final otherBooks = state.bookshelfOtherBooks;
    final annotatedBookIds = {
      for (final a in state.annotations) a.bookId,
    };
    final shelves = state.effectiveShelves;
    final activeShelf = switch (state.shelfFilter) {
      AllBooksFilter() => null,
      NamedShelfFilter(:final name) => name,
    };
    final totalOtherGridCount =
        (activeShelf != null ? 0 : state.activeImports.length) +
            otherBooks.length;

    return CustomScrollView(
      slivers: [
        SliverAppBar(
          pinned: true,
          backgroundColor: palette.background,
          foregroundColor: palette.foreground,
          title: Text(
            'Vellum',
            style: TextStyle(
              fontWeight: FontWeight.w800,
              letterSpacing: -0.4,
              color: palette.foreground,
            ),
          ),
          actions: [
            IconButton(
              key: const ValueKey('library_theme_btn'),
              icon: const Icon(Icons.palette_outlined),
              tooltip: 'Appearance & Dark Theme',
              onPressed: () => showAppearanceThemeSheet(context, ref),
            ),
            IconButton(
              key: const ValueKey('library_search_btn'),
              icon: const Icon(Icons.search_rounded),
              tooltip: 'Search Library',
              onPressed: () => showGlobalSearchSheet(
                context: context,
                palette: palette,
                onSelectHit: (bookId, anchor) =>
                    _openBook(context, bookId, anchor: anchor),
              ),
            ),
            PopupMenuButton<LibrarySortMode>(
              key: const ValueKey('library_sort_btn'),
              icon: const Icon(Icons.sort_rounded),
              tooltip: 'Sort Library',
              initialValue: state.sortMode,
              onSelected:
                  ref.read(libraryControllerProvider.notifier).setSortMode,
              itemBuilder: (_) => [
                for (final entry in const [
                  (LibrarySortMode.recent, 'Recent'),
                  (LibrarySortMode.title, 'Title'),
                  (LibrarySortMode.progress, 'Progress'),
                ])
                  PopupMenuItem(
                    value: entry.$1,
                    child: Row(
                      children: [
                        SizedBox(
                          width: 22,
                          child: state.sortMode == entry.$1
                              ? Icon(
                                  Icons.check_rounded,
                                  size: 18,
                                  color: palette.accent,
                                )
                              : null,
                        ),
                        Text(entry.$2),
                      ],
                    ),
                  ),
              ],
            ),
          ],
        ),
        if (state.books.isNotEmpty || shelves.isNotEmpty)
          SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 12, 6),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'Shelves',
                        style: TextStyle(
                          color: palette.foreground,
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                          letterSpacing: -0.2,
                        ),
                      ),
                      TextButton.icon(
                        key: const ValueKey('create_shelf_btn'),
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          foregroundColor: palette.accent,
                        ),
                        onPressed: () =>
                            showCreateShelfDialog(context, ref, palette),
                        icon: const Icon(
                          Icons.create_new_folder_outlined,
                          size: 17,
                        ),
                        label: const Text(
                          'New Shelf',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                SizedBox(
                  height: 44,
                  child: CustomScrollView(
                    key: const ValueKey('shelves_scroll_view'),
                    scrollDirection: Axis.horizontal,
                    slivers: [
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: const EdgeInsets.only(left: 16, right: 8),
                          child: _ShelfFolderChip(
                            key: const ValueKey('shelf_chip_all'),
                            label: 'All Books',
                            count: state.books.length,
                            selected: activeShelf == null,
                            palette: palette,
                            isAllBooks: true,
                            onTap: () => ref
                                .read(libraryControllerProvider.notifier)
                                .setSelectedTag(null),
                          ),
                        ),
                      ),
                      SliverReorderableList(
                        key: const ValueKey('shelves_reorder_list'),
                        itemCount: shelves.length,
                        onReorderStart: (_) => HapticFeedback.mediumImpact(),
                        onReorderItem: (oldIndex, newIndex) => ref
                            .read(libraryControllerProvider.notifier)
                            .reorderShelves(oldIndex, newIndex),
                        proxyDecorator: (child, index, animation) =>
                            AnimatedBuilder(
                          animation: animation,
                          builder: (_, c) => Transform.scale(
                            scale: 1.04,
                            child: Material(
                              color: Colors.transparent,
                              elevation: 6,
                              borderRadius: BorderRadius.circular(14),
                              child: c,
                            ),
                          ),
                          child: child,
                        ),
                        itemBuilder: (context, index) {
                          final shelf = shelves[index];
                          return ReorderableDelayedDragStartListener(
                            key: ValueKey('shelf_item_${shelf.name}'),
                            index: index,
                            child: Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: _ShelfFolderChip(
                                key: ValueKey('shelf_chip_${shelf.name}'),
                                label: shelf.name,
                                count: shelf.bookCount,
                                selected: activeShelf?.toLowerCase() ==
                                    shelf.name.toLowerCase(),
                                palette: palette,
                                onTap: () => ref
                                    .read(libraryControllerProvider.notifier)
                                    .setSelectedTag(shelf.name),
                              ),
                            ),
                          );
                        },
                      ),
                      const SliverToBoxAdapter(child: SizedBox(width: 8)),
                    ],
                  ),
                ),
                if (activeShelf != null)
                  _ActiveShelfBanner(
                    shelfName: activeShelf,
                    palette: palette,
                    onAddBooks: () => showAddBooksToShelfDialog(
                      context,
                      ref,
                      activeShelf,
                      palette,
                    ),
                    onRename: () => showRenameShelfDialog(
                      context,
                      ref,
                      activeShelf,
                      palette,
                    ),
                    onDelete: () => confirmDeleteShelfDialog(
                      context,
                      ref,
                      activeShelf,
                      palette,
                    ),
                  ),
              ],
            ),
          ),
        if (readingNow.isNotEmpty) ...[
          SliverToBoxAdapter(
            child: _SectionHeader(
              title: 'Currently Reading',
              titleKey: const ValueKey('section_currently_reading'),
              count: readingNow.length,
              accentHighlight: true,
              palette: palette,
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 2),
            ),
          ),
          _buildBookCoverGridSliver(
            context: context,
            palette: palette,
            booksRootDir: state.booksRootDir,
            crossAxisCount: crossAxisCount,
            books: readingNow,
            activeImports: const [],
            annotatedBookIds: annotatedBookIds,
            bottomPadding: totalOtherGridCount > 0 ? 8 : 96,
          ),
        ],
        if (totalOtherGridCount > 0)
          SliverToBoxAdapter(
            child: _SectionHeader(
              title: activeShelf != null
                  ? 'Books in "$activeShelf"'
                  : (readingNow.isNotEmpty ? 'Other PDFs' : 'Bookshelf'),
              titleKey: const ValueKey('section_other_pdfs'),
              count: totalOtherGridCount,
              accentHighlight: false,
              palette: palette,
              padding: const EdgeInsets.fromLTRB(16, 16, 16, 2),
            ),
          ),
        if (state.books.isEmpty && state.activeImports.isEmpty)
          _EmptyPlaceholderSliver(
            icon: Icons.menu_book_outlined,
            title: 'Your offline shelf is empty',
            subtitle:
                'Tap Import Book or share any PDF, EPUB, or Word file into Vellum.',
            palette: palette,
          )
        else if (totalOtherGridCount == 0 && activeShelf != null)
          _EmptyPlaceholderSliver(
            icon: Icons.folder_open_outlined,
            title: 'No books in "$activeShelf" yet',
            palette: palette,
            action: FilledButton.tonalIcon(
              onPressed: () =>
                  showAddBooksToShelfDialog(context, ref, activeShelf, palette),
              icon: const Icon(Icons.library_add_outlined),
              label: const Text('Add Books to Shelf'),
            ),
          )
        else if (totalOtherGridCount > 0)
          _buildBookCoverGridSliver(
            context: context,
            palette: palette,
            booksRootDir: state.booksRootDir,
            crossAxisCount: crossAxisCount,
            books: otherBooks,
            activeImports:
                activeShelf != null ? const [] : state.activeImports,
            annotatedBookIds: annotatedBookIds,
            bottomPadding: 96,
          )
        else
          const SliverPadding(padding: EdgeInsets.only(bottom: 96)),
      ],
    );
  }

  Widget _buildBookCoverGridSliver({
    required BuildContext context,
    required VellumThemePalette palette,
    required String booksRootDir,
    required int crossAxisCount,
    required List<BookCatalogItem> books,
    required List<ActiveImportJob> activeImports,
    required Set<String> annotatedBookIds,
    required double bottomPadding,
  }) {
    final totalCount = activeImports.length + books.length;
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(16, 12, 16, bottomPadding),
      sliver: SliverGrid(
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: crossAxisCount,
          mainAxisSpacing: 16,
          crossAxisSpacing: 14,
          childAspectRatio: 0.60,
        ),
        delegate: SliverChildBuilderDelegate(
          (context, index) {
            if (index < activeImports.length) {
              return _ImportingBookCard(
                job: activeImports[index],
                palette: palette,
              );
            }
            final book = books[index - activeImports.length];
            return _BookGridCard(
              book: book,
              booksRootDir: booksRootDir,
              palette: palette,
              hasNotes: annotatedBookIds.contains(book.bookId),
              onOpenNotes: () => _openBookNotesFolder(book.bookId),
              onTap: () => _openBook(context, book.bookId),
              onLongPress: () => showBookActionsSheet(
                context,
                ref,
                book,
                palette,
                onOpenNotesFolder: () => _openBookNotesFolder(book.bookId),
              ),
            );
          },
          childCount: totalCount,
        ),
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  final String title;
  final Key titleKey;
  final int count;
  final bool accentHighlight;
  final VellumThemePalette palette;
  final EdgeInsets padding;

  const _SectionHeader({
    required this.title,
    required this.titleKey,
    required this.count,
    required this.accentHighlight,
    required this.palette,
    required this.padding,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: padding,
      child: Row(
        children: [
          Text(
            title,
            key: titleKey,
            style: TextStyle(
              color: palette.foreground,
              fontSize: 16,
              fontWeight: FontWeight.w800,
              letterSpacing: -0.2,
            ),
          ),
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: BoxDecoration(
              color: accentHighlight
                  ? palette.accent.withValues(alpha: 0.14)
                  : palette.hudSurface,
              borderRadius: BorderRadius.circular(10),
              border: accentHighlight
                  ? null
                  : Border.all(
                      color: palette.mutedForeground.withValues(alpha: 0.2),
                    ),
            ),
            child: Text(
              '$count',
              style: TextStyle(
                color:
                    accentHighlight ? palette.accent : palette.mutedForeground,
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ActiveShelfBanner extends StatelessWidget {
  final String shelfName;
  final VellumThemePalette palette;
  final VoidCallback onAddBooks;
  final VoidCallback onRename;
  final VoidCallback onDelete;

  const _ActiveShelfBanner({
    required this.shelfName,
    required this.palette,
    required this.onAddBooks,
    required this.onRename,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: palette.hudSurface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: palette.mutedForeground.withValues(alpha: 0.16),
          ),
        ),
        child: Row(
          children: [
            Icon(Icons.folder_open_rounded, size: 18, color: palette.accent),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                shelfName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: palette.foreground,
                  fontWeight: FontWeight.w700,
                  fontSize: 13.5,
                ),
              ),
            ),
            TextButton(
              onPressed: onAddBooks,
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                foregroundColor: palette.accent,
              ),
              child: const Text('Add Books'),
            ),
            IconButton(
              tooltip: 'Rename Shelf',
              visualDensity: VisualDensity.compact,
              icon: Icon(
                Icons.edit_outlined,
                size: 18,
                color: palette.mutedForeground,
              ),
              onPressed: onRename,
            ),
            IconButton(
              tooltip: 'Delete Shelf',
              visualDensity: VisualDensity.compact,
              icon: Icon(
                Icons.delete_outline_rounded,
                size: 18,
                color: Colors.redAccent.shade200,
              ),
              onPressed: onDelete,
            ),
          ],
        ),
      ),
    );
  }
}

class _EmptyPlaceholderSliver extends StatelessWidget {
  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? action;
  final VellumThemePalette palette;

  const _EmptyPlaceholderSliver({
    required this.icon,
    required this.title,
    this.subtitle,
    this.action,
    required this.palette,
  });

  @override
  Widget build(BuildContext context) {
    return SliverFillRemaining(
      hasScrollBody: false,
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 50, color: palette.mutedForeground),
              const SizedBox(height: 12),
              Text(
                title,
                style: TextStyle(
                  color: palette.foreground,
                  fontSize: 16.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (subtitle != null) ...[
                const SizedBox(height: 6),
                Text(
                  subtitle!,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: palette.mutedForeground,
                    fontSize: 13.5,
                  ),
                ),
              ],
              if (action != null) ...[const SizedBox(height: 12), action!],
            ],
          ),
        ),
      ),
    );
  }
}

class _ShelfFolderChip extends StatelessWidget {
  final String label;
  final int count;
  final bool selected;
  final bool isAllBooks;
  final VellumThemePalette palette;
  final VoidCallback onTap;

  const _ShelfFolderChip({
    super.key,
    required this.label,
    required this.count,
    required this.selected,
    required this.palette,
    required this.onTap,
    this.isAllBooks = false,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected
          ? palette.accent.withValues(alpha: 0.16)
          : palette.hudSurface,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: selected
                  ? palette.accent
                  : palette.mutedForeground.withValues(alpha: 0.2),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                isAllBooks
                    ? Icons.auto_stories_outlined
                    : (selected ? Icons.folder_rounded : Icons.folder_outlined),
                size: 16,
                color: selected ? palette.accent : palette.mutedForeground,
              ),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  color: selected ? palette.accent : palette.foreground,
                  fontSize: 13,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                ),
              ),
              const SizedBox(width: 6),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  color: selected
                      ? palette.accent.withValues(alpha: 0.18)
                      : palette.background,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  '$count',
                  style: TextStyle(
                    color:
                        selected ? palette.accent : palette.mutedForeground,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _BookCoverImage extends StatelessWidget {
  final BookCatalogItem book;
  final String booksRootDir;
  final VellumThemePalette palette;

  const _BookCoverImage({
    required this.book,
    required this.booksRootDir,
    required this.palette,
  });

  @override
  Widget build(BuildContext context) {
    final fallback = Container(
      padding: const EdgeInsets.all(10),
      color: palette.footnotePill,
      alignment: Alignment.center,
      child: Text(
        book.title,
        maxLines: 4,
        overflow: TextOverflow.ellipsis,
        textAlign: TextAlign.center,
        style: TextStyle(
          color: palette.foreground,
          fontSize: 12.5,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
    if (book.coverRelPath == null) return fallback;
    final coverFile = File(p.join(booksRootDir, book.bookId, book.coverRelPath!));
    return Image(
      image: ResizeImage(FileImage(coverFile), width: 360),
      fit: BoxFit.cover,
      errorBuilder: (ctx, err, stack) => fallback,
    );
  }
}

class _ImportingBookCard extends StatelessWidget {
  final ActiveImportJob job;
  final VellumThemePalette palette;

  const _ImportingBookCard({required this.job, required this.palette});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: palette.hudSurface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: palette.accent.withValues(alpha: 0.45)),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          SizedBox(
            width: 44,
            height: 44,
            child: CircularProgressIndicator(
              value: job.progressFraction > 0 ? job.progressFraction : null,
              strokeWidth: 3.5,
              color: palette.accent,
              backgroundColor: palette.mutedForeground.withValues(alpha: 0.2),
            ),
          ),
          const SizedBox(height: 12),
          Text(
            job.fileName,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: palette.foreground,
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            job.error != null
                ? 'Import failed'
                : job.totalPages > 0
                    ? '${job.stage} (${job.currentPage}/${job.totalPages})'
                    : job.stage,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color:
                  job.error != null ? Colors.redAccent : palette.mutedForeground,
              fontSize: 11,
            ),
          ),
        ],
      ),
    );
  }
}

class _BookGridCard extends StatelessWidget {
  final BookCatalogItem book;
  final String booksRootDir;
  final VellumThemePalette palette;
  final bool hasNotes;
  final VoidCallback onOpenNotes;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  const _BookGridCard({
    required this.book,
    required this.booksRootDir,
    required this.palette,
    required this.hasNotes,
    required this.onOpenNotes,
    required this.onTap,
    required this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      onLongPress: onLongPress,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Container(
              width: double.infinity,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.14),
                    blurRadius: 10,
                    offset: const Offset(0, 4),
                  ),
                ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _BookCoverImage(
                      book: book,
                      booksRootDir: booksRootDir,
                      palette: palette,
                    ),
                    if (book.tags.isNotEmpty)
                      Positioned(
                        left: 6,
                        top: 6,
                        child: _GridBadge(
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.folder_rounded,
                                size: 10,
                                color: Colors.white,
                              ),
                              const SizedBox(width: 3),
                              Flexible(
                                child: Text(
                                  book.tags.length > 1
                                      ? '${book.tags.first} +${book.tags.length - 1}'
                                      : book.tags.first,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 9.5,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    if (book.progressRatio > 0.0)
                      Positioned(
                        right: 6,
                        bottom: 6,
                        child: _GridBadge(
                          child: Text(
                            '${(book.progressRatio * 100).round()}%',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(height: 7),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      book.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: palette.foreground,
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        height: 1.2,
                      ),
                    ),
                    if (book.author != null && book.author!.isNotEmpty)
                      Text(
                        book.author!,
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
                key: ValueKey('book_notes_btn_${book.bookId}'),
                onPressed: onOpenNotes,
                tooltip: 'Book Notes Folder',
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.only(left: 4, top: 2),
                constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
                icon: Icon(
                  hasNotes
                      ? Icons.bookmarks_rounded
                      : Icons.bookmarks_outlined,
                  size: 18,
                  color: hasNotes
                      ? palette.accent
                      : palette.mutedForeground.withValues(alpha: 0.78),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _GridBadge extends StatelessWidget {
  final Widget child;
  const _GridBadge({required this.child});

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(maxWidth: 120),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.70),
        borderRadius: BorderRadius.circular(8),
      ),
      child: child,
    );
  }
}
