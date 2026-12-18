import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kadambari/src/core/responsive/responsive_layout.dart';
import 'package:kadambari/src/core/theme/dark_theme_customizer.dart';
import 'package:kadambari/src/core/theme/reader_theme.dart';
import 'package:kadambari/src/features/library/state/library_controller.dart';
import 'package:kadambari/src/features/library/widgets/global_search_sheet.dart';
import 'package:kadambari/src/features/library/widgets/highlights_library_view.dart';
import 'package:kadambari/src/features/library/widgets/library_dialogs.dart';
import 'package:kadambari/src/features/reader/pagination/models.dart';
import 'package:kadambari/src/features/reader/reader_screen.dart';
import 'package:kadambari/src/rust/storage/catalog.dart';
import 'package:path/path.dart' as p;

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
      dialogTitle: 'Import Books (PDF, EPUB, Word, TXT, MOBI)',
      type: Platform.isAndroid ? FileType.any : FileType.custom,
      allowedExtensions: Platform.isAndroid
          ? null
          : const ['pdf', 'epub', 'docx', 'doc', 'txt', 'mobi'],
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
        builder: (_) => KadambariReaderScreen(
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
    final useRail = KadambariResponsive.useNavigationRail(context);

    final mainBody = asyncState.when(
      loading: () => Center(
        child: CircularProgressIndicator(color: palette.accent),
      ),
      error: (err, _) => Center(
        child: KadambariConstrainedBody(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text(
              'Unable to load library: $err',
              style: TextStyle(color: palette.foreground),
            ),
          ),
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
    );

    void onSelectTab(int idx) => setState(() {
          _selectedTabIndex = idx;
          if (idx == 1) _selectedNotesBookId = null;
        });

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
      bottomNavigationBar: useRail
          ? null
          : NavigationBar(
              key: const ValueKey('kadambari_bottom_nav'),
              selectedIndex: _selectedTabIndex,
              backgroundColor: palette.hudSurface,
              indicatorColor: palette.accent.withValues(alpha: 0.16),
              onDestinationSelected: onSelectTab,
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
      body: useRail
          ? Row(
              children: [
                SafeArea(
                  right: false,
                  child: NavigationRail(
                    key: const ValueKey('kadambari_nav_rail'),
                    selectedIndex: _selectedTabIndex,
                    backgroundColor: palette.hudSurface,
                    indicatorColor: palette.accent.withValues(alpha: 0.16),
                    labelType: NavigationRailLabelType.all,
                    onDestinationSelected: onSelectTab,
                    destinations: [
                      NavigationRailDestination(
                        icon: Icon(
                          Icons.collections_bookmark_outlined,
                          color: palette.mutedForeground,
                        ),
                        selectedIcon: Icon(
                          Icons.collections_bookmark,
                          color: palette.accent,
                        ),
                        label: const Text('Library'),
                      ),
                      NavigationRailDestination(
                        icon: Icon(
                          Icons.bookmarks_outlined,
                          color: palette.mutedForeground,
                        ),
                        selectedIcon: Icon(
                          Icons.bookmarks,
                          color: palette.accent,
                        ),
                        label: const Text('Notes'),
                      ),
                    ],
                  ),
                ),
                VerticalDivider(
                  width: 1,
                  thickness: 0.5,
                  color: palette.mutedForeground.withValues(alpha: 0.18),
                ),
                Expanded(child: mainBody),
              ],
            )
          : mainBody,
    );
  }

  Widget _buildLibraryScroll(
    BuildContext context,
    LibraryState state,
    KadambariThemePalette palette,
  ) {
    final hPad = KadambariResponsive.horizontalPaddingOf(context);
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
    final totalOtherGridCount = (activeShelf != null ||
                state.filterMode != LibraryFilterMode.all
            ? 0
            : state.activeImports.length) +
        otherBooks.length;

    return CustomScrollView(
      slivers: [
        SliverAppBar(
          pinned: true,
          backgroundColor: palette.background,
          foregroundColor: palette.foreground,
          title: Row(
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Image.asset(
                  'assets/logo/kadambari_mark.png',
                  width: 28,
                  height: 28,
                  fit: BoxFit.cover,
                ),
              ),
              const SizedBox(width: 10),
              Flexible(
                child: Text(
                  'Kadambari',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    letterSpacing: -0.4,
                    color: palette.foreground,
                  ),
                ),
              ),
            ],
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
            PopupMenuButton<_ViewSortMenuAction>(
              key: const ValueKey('library_view_sort_btn'),
              icon: Icon(
                Icons.tune_rounded,
                color: state.filterMode != LibraryFilterMode.all
                    ? palette.accent
                    : null,
              ),
              tooltip: 'View & Sort',
              onSelected: (action) {
                final notifier = ref.read(libraryControllerProvider.notifier);
                switch (action) {
                  case _SelectFilterAction(:final mode):
                    notifier.setFilterMode(mode);
                  case _SelectSortAction(:final mode):
                    notifier.setSortMode(mode);
                }
              },
              itemBuilder: (_) => [
                _buildMenuHeader('VIEW', palette),
                for (final mode in LibraryFilterMode.values)
                  _buildCheckMenuItem(
                    value: _SelectFilterAction(mode),
                    label: mode.label,
                    selected: state.filterMode == mode,
                    palette: palette,
                  ),
                const PopupMenuDivider(height: 12),
                _buildMenuHeader('SORT BY', palette),
                for (final entry in const [
                  (LibrarySortMode.recent, 'Recent'),
                  (LibrarySortMode.title, 'Title'),
                  (LibrarySortMode.progress, 'Progress'),
                ])
                  _buildCheckMenuItem(
                    value: _SelectSortAction(entry.$1),
                    label: entry.$2,
                    selected: state.sortMode == entry.$1,
                    palette: palette,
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
                  padding: EdgeInsets.fromLTRB(hPad, 4, hPad - 4, 8),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Flexible(
                        child: Text(
                          'Shelves',
                          style: TextStyle(
                            color: palette.foreground,
                            fontSize: 15,
                            fontWeight: FontWeight.w800,
                            letterSpacing: -0.2,
                          ),
                        ),
                      ),
                      TextButton.icon(
                        key: const ValueKey('create_shelf_btn'),
                        style: TextButton.styleFrom(
                          minimumSize: const Size(
                            kMinInteractiveDimension,
                            kMinInteractiveDimension,
                          ),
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
                  height: math.max(
                    48.0,
                    MediaQuery.textScalerOf(context).scale(46.0),
                  ),
                  child: CustomScrollView(
                    key: const ValueKey('shelves_scroll_view'),
                    scrollDirection: Axis.horizontal,
                    slivers: [
                      SliverToBoxAdapter(
                        child: Padding(
                          padding: EdgeInsets.only(left: hPad, right: 8),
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
                          final isSelected = activeShelf?.toLowerCase() ==
                              shelf.name.toLowerCase();
                          return ReorderableDelayedDragStartListener(
                            key: ValueKey('shelf_item_${shelf.name}'),
                            index: index,
                            child: Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: _ShelfFolderChip(
                                key: ValueKey('shelf_chip_${shelf.name}'),
                                label: shelf.name,
                                count: shelf.bookCount,
                                selected: isSelected,
                                palette: palette,
                                onTap: () {
                                  if (isSelected) {
                                    unawaited(
                                      _showShelfActionsSheet(
                                        context,
                                        shelf,
                                        palette,
                                      ),
                                    );
                                  } else {
                                    ref
                                        .read(libraryControllerProvider.notifier)
                                        .setSelectedTag(shelf.name);
                                  }
                                },
                              ),
                            ),
                          );
                        },
                      ),
                      const SliverToBoxAdapter(child: SizedBox(width: 8)),
                    ],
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
              padding: EdgeInsets.fromLTRB(hPad, 16, hPad, 4),
            ),
          ),
          _buildBookCoverGridSliver(
            context: context,
            palette: palette,
            booksRootDir: state.booksRootDir,
            horizontalPadding: hPad,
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
                  ? (state.filterMode == LibraryFilterMode.all
                      ? 'Books in "$activeShelf"'
                      : '${state.filterMode.label} in "$activeShelf"')
                  : (state.filterMode != LibraryFilterMode.all
                      ? state.filterMode.sectionTitle
                      : (readingNow.isNotEmpty ? 'Other PDFs' : 'Bookshelf')),
              titleKey: const ValueKey('section_other_pdfs'),
              count: totalOtherGridCount,
              accentHighlight: state.filterMode == LibraryFilterMode.reading,
              palette: palette,
              padding: EdgeInsets.fromLTRB(hPad, 16, hPad, 4),
            ),
          ),
        if (state.books.isEmpty && state.activeImports.isEmpty)
          _EmptyPlaceholderSliver(
            icon: Icons.menu_book_outlined,
            useBrandLogo: true,
            title: 'Your offline shelf is empty',
            subtitle:
                'Tap Import Book or share PDF, Word, EPUB, TXT, or MOBI files.',
            palette: palette,
          )
        else if (totalOtherGridCount == 0 &&
            state.filterMode != LibraryFilterMode.all)
          _EmptyPlaceholderSliver(
            icon: Icons.filter_list_off_rounded,
            title: 'No ${state.filterMode.label.toLowerCase()} books',
            subtitle: activeShelf != null
                ? 'No matches in "$activeShelf" for this filter.'
                : null,
            palette: palette,
            action: FilledButton.tonal(
              onPressed: () => ref
                  .read(libraryControllerProvider.notifier)
                  .setFilterMode(LibraryFilterMode.all),
              child: const Text('Show All Books'),
            ),
          )
        else if (totalOtherGridCount == 0 && activeShelf != null)
          _EmptyPlaceholderSliver(
            icon: Icons.folder_open_outlined,
            title: 'No books in "$activeShelf" yet',
            subtitle: 'Tap the "$activeShelf" pill anytime to rename or delete.',
            palette: palette,
            action: FilledButton.tonalIcon(
              key: const ValueKey('empty_shelf_add_books_btn'),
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
            horizontalPadding: hPad,
            books: otherBooks,
            activeImports: (activeShelf != null ||
                    state.filterMode != LibraryFilterMode.all)
                ? const []
                : state.activeImports,
            annotatedBookIds: annotatedBookIds,
            bottomPadding: 96,
          )
        else
          const SliverPadding(padding: EdgeInsets.only(bottom: 96)),
      ],
    );
  }

  Future<void> _showShelfActionsSheet(
    BuildContext context,
    ShelfSummary shelf,
    KadambariThemePalette palette,
  ) =>
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        constraints: KadambariResponsive.sheetConstraints(),
        backgroundColor: palette.hudSurface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetCtx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(Icons.folder_rounded, color: palette.accent, size: 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      shelf.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: palette.foreground,
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  Text(
                    '${shelf.bookCount} books',
                    style: TextStyle(
                      color: palette.mutedForeground,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              ListTile(
                key: const ValueKey('shelf_action_add_books'),
                leading: Icon(Icons.library_add_outlined, color: palette.accent),
                title: Text(
                  'Add / Remove Books',
                  style: TextStyle(
                    color: palette.foreground,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                onTap: () {
                  Navigator.pop(sheetCtx);
                  unawaited(
                    showAddBooksToShelfDialog(context, ref, shelf.name, palette),
                  );
                },
              ),
              ListTile(
                key: const ValueKey('shelf_action_rename'),
                leading: Icon(Icons.edit_outlined, color: palette.foreground),
                title: Text(
                  'Rename Shelf',
                  style: TextStyle(
                    color: palette.foreground,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                onTap: () {
                  Navigator.pop(sheetCtx);
                  unawaited(
                    showRenameShelfDialog(context, ref, shelf.name, palette),
                  );
                },
              ),
              ListTile(
                key: const ValueKey('shelf_action_delete'),
                leading: Icon(
                  Icons.delete_outline_rounded,
                  color: Colors.redAccent.shade200,
                ),
                title: Text(
                  'Delete Shelf',
                  style: TextStyle(
                    color: Colors.redAccent.shade200,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                onTap: () {
                  Navigator.pop(sheetCtx);
                  unawaited(
                    confirmDeleteShelfDialog(context, ref, shelf.name, palette),
                  );
                },
              ),
            ],
          ),
        ),
      ),
    );

  Widget _buildBookCoverGridSliver({
    required BuildContext context,
    required KadambariThemePalette palette,
    required String booksRootDir,
    required double horizontalPadding,
    required List<BookCatalogItem> books,
    required List<ActiveImportJob> activeImports,
    required Set<String> annotatedBookIds,
    required double bottomPadding,
  }) {
    final totalCount = activeImports.length + books.length;
    return SliverPadding(
      padding: EdgeInsets.fromLTRB(
        horizontalPadding,
        12,
        horizontalPadding,
        bottomPadding,
      ),
      sliver: SliverGrid(
        gridDelegate: KadambariResponsive.bookGridDelegate(),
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

  const _SectionHeader({
    required this.title,
    required this.titleKey,
    required this.count,
    required this.accentHighlight,
    required this.palette,
    required this.padding,
  });
  final String title;
  final Key titleKey;
  final int count;
  final bool accentHighlight;
  final KadambariThemePalette palette;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) => Padding(
      padding: padding,
      child: Row(
        children: [
          Flexible(
            child: Text(
              title,
              key: titleKey,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: palette.foreground,
                fontSize: 16,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.2,
              ),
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
                fontFeatures: KadambariResponsive.tabularFigures,
              ),
            ),
          ),
        ],
      ),
    );
}

class _EmptyPlaceholderSliver extends StatelessWidget {

  const _EmptyPlaceholderSliver({
    required this.icon,
    this.useBrandLogo = false,
    required this.title,
    this.subtitle,
    this.action,
    required this.palette,
  });
  final IconData icon;
  final bool useBrandLogo;
  final String title;
  final String? subtitle;
  final Widget? action;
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
                  if (useBrandLogo)
                    ClipRRect(
                      borderRadius: BorderRadius.circular(20),
                      child: Image.asset(
                        'assets/logo/kadambari_logo.png',
                        width: 92,
                        height: 92,
                        fit: BoxFit.cover,
                      ),
                    )
                  else
                    Icon(icon, size: 48, color: palette.mutedForeground),
                  const SizedBox(height: 14),
                  Text(
                    title,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: palette.foreground,
                      fontSize: 16.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  if (subtitle != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      subtitle!,
                      textAlign: TextAlign.start,
                      style: TextStyle(
                        color: palette.mutedForeground,
                        fontSize: 13.5,
                      ),
                    ),
                  ],
                  if (action != null) ...[const SizedBox(height: 16), action!],
                ],
              ),
            ),
          ),
        ),
      );
}

class _ShelfFolderChip extends StatelessWidget {

  const _ShelfFolderChip({
    super.key,
    required this.label,
    required this.count,
    required this.selected,
    required this.palette,
    required this.onTap,
    this.isAllBooks = false,
  });
  final String label;
  final int count;
  final bool selected;
  final bool isAllBooks;
  final KadambariThemePalette palette;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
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
                    fontFeatures: KadambariResponsive.tabularFigures,
                  ),
                ),
              ),
              if (selected && !isAllBooks) ...[
                const SizedBox(width: 2),
                Icon(
                  Icons.more_vert_rounded,
                  key: ValueKey('shelf_more_$label'),
                  size: 15,
                  color: palette.accent,
                ),
              ],
            ],
          ),
        ),
      ),
    );
}

class _BookCoverImage extends StatelessWidget {

  const _BookCoverImage({
    required this.book,
    required this.booksRootDir,
    required this.palette,
  });
  final BookCatalogItem book;
  final String booksRootDir;
  final KadambariThemePalette palette;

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

  const _ImportingBookCard({required this.job, required this.palette});
  final ActiveImportJob job;
  final KadambariThemePalette palette;

  @override
  Widget build(BuildContext context) => Container(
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

class _BookGridCard extends StatelessWidget {

  const _BookGridCard({
    required this.book,
    required this.booksRootDir,
    required this.palette,
    required this.hasNotes,
    required this.onOpenNotes,
    required this.onTap,
    required this.onLongPress,
  });
  final BookCatalogItem book;
  final String booksRootDir;
  final KadambariThemePalette palette;
  final bool hasNotes;
  final VoidCallback onOpenNotes;
  final VoidCallback onTap;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) => GestureDetector(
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
                              fontFeatures: KadambariResponsive.tabularFigures,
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
                padding: const EdgeInsets.only(left: 4, top: 2),
                constraints: const BoxConstraints(
                  minWidth: kMinInteractiveDimension,
                  minHeight: kMinInteractiveDimension,
                ),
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

class _GridBadge extends StatelessWidget {
  const _GridBadge({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
      constraints: const BoxConstraints(maxWidth: 120),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.70),
        borderRadius: BorderRadius.circular(8),
      ),
      child: child,
    );
}

sealed class _ViewSortMenuAction {
  const _ViewSortMenuAction();
}

final class _SelectFilterAction extends _ViewSortMenuAction {
  const _SelectFilterAction(this.mode);
  final LibraryFilterMode mode;
}

final class _SelectSortAction extends _ViewSortMenuAction {
  const _SelectSortAction(this.mode);
  final LibrarySortMode mode;
}

PopupMenuEntry<_ViewSortMenuAction> _buildMenuHeader(
  String title,
  KadambariThemePalette palette,
) =>
    PopupMenuItem<_ViewSortMenuAction>(
      enabled: false,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: Text(
        title,
        style: TextStyle(
          color: palette.mutedForeground,
          fontSize: 11,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.8,
        ),
      ),
    );

PopupMenuItem<_ViewSortMenuAction> _buildCheckMenuItem({
  required _ViewSortMenuAction value,
  required String label,
  required bool selected,
  required KadambariThemePalette palette,
}) =>
    PopupMenuItem<_ViewSortMenuAction>(
      value: value,
    child: Row(
      children: [
        SizedBox(
          width: 24,
          child: selected
              ? Icon(Icons.check_rounded, size: 18, color: palette.accent)
              : null,
        ),
        Expanded(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            ),
          ),
        ),
      ],
    ),
  );
