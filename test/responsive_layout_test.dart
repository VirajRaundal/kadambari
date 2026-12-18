import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kadambari/src/core/responsive/responsive_layout.dart';
import 'package:kadambari/src/core/theme/dark_theme_customizer.dart';
import 'package:kadambari/src/core/theme/reader_theme.dart';
import 'package:kadambari/src/features/library/library_screen.dart';
import 'package:kadambari/src/features/library/state/library_controller.dart';
import 'package:kadambari/src/features/reader/selection/selection_resolver.dart';
import 'package:kadambari/src/features/reader/selection/selection_toolbar.dart';
import 'package:kadambari/src/features/reader/services/pdf_render_service.dart';
import 'package:kadambari/src/features/reader/widgets/offline_dictionary_sheet.dart';
import 'package:kadambari/src/features/reader/widgets/typography_sheet.dart';
import 'package:kadambari/src/features/reader/widgets/xray_source_peek_overlay.dart';
import 'package:kadambari/src/features/reflow_studio/models/reflow_config_dto.dart';
import 'package:kadambari/src/features/reflow_studio/reflow_studio_screen.dart';
import 'package:kadambari/src/rust/api/dictionary.dart' as rust_dict;
import 'package:kadambari/src/rust/storage/catalog.dart';
import 'package:kadambari/src/rust/storage/db.dart';

class _TestLibraryController extends LibraryController {
  @override
  Future<LibraryState> build() async => LibraryState(
        books: [
          BookCatalogItem(
            bookId: 'b1',
            contentSha256: 'sha1',
            title: 'Meditations on First Philosophy & Epistemology',
            author: 'René Descartes',
            language: 'en',
            sourceFormat: 'pdf',
            totalSourcePages: 240,
            totalChapters: 12,
            totalWords: 64000,
            sourcePdfArchived: false,
            reflowRevision: 1,
            importedAtMs: PlatformInt64Util.from(1000),
            lastOpenedAtMs: PlatformInt64Util.from(2000),
            currentChapterIndex: 2,
            currentBlockId: 8,
            progressRatio: 0.48,
            furthestRatio: 0.48,
            tags: const ['Philosophy', 'Classics'],
          ),
          BookCatalogItem(
            bookId: 'b2',
            contentSha256: 'sha2',
            title: 'Designing Data-Intensive Offline Systems',
            author: 'M. Kleppmann',
            language: 'en',
            sourceFormat: 'epub',
            totalSourcePages: 410,
            totalChapters: 16,
            totalWords: 110000,
            sourcePdfArchived: false,
            reflowRevision: 1,
            importedAtMs: PlatformInt64Util.from(900),
            progressRatio: 0.0,
            furthestRatio: 0.0,
            tags: const ['Engineering'],
          ),
          BookCatalogItem(
            bookId: 'b3',
            contentSha256: 'sha3',
            title: 'Elements of Typographic Style',
            author: 'Robert Bringhurst',
            language: 'en',
            sourceFormat: 'pdf',
            totalSourcePages: 320,
            totalChapters: 10,
            totalWords: 78000,
            sourcePdfArchived: false,
            reflowRevision: 1,
            importedAtMs: PlatformInt64Util.from(800),
            progressRatio: 0.0,
            furthestRatio: 0.0,
            tags: const ['Design'],
          ),
        ],
        shelves: const [
          ShelfSummary(tagId: 's1', name: 'Philosophy', bookCount: 1),
          ShelfSummary(tagId: 's2', name: 'Engineering', bookCount: 1),
          ShelfSummary(tagId: 's3', name: 'Design', bookCount: 1),
        ],
        annotations: [
          LibraryAnnotationItem(
            annotationId: 'a1',
            bookId: 'b1',
            bookTitle: 'Meditations on First Philosophy & Epistemology',
            bookAuthor: 'René Descartes',
            kind: AnnotationKind.highlight,
            chapterIndex: 0,
            startBlockId: 1,
            startUtf16: 0,
            endBlockId: 1,
            endUtf16: 22,
            quotedText: 'Cogito, ergo sum — I think, therefore I am.',
            noteMarkdown: 'Foundational first principle.',
            colorToken: 'amber',
            sourceAnchorsJson: '[]',
            createdAtMs: PlatformInt64Util.from(1700000000000),
            updatedAtHlc: '001',
          ),
        ],
        activeImports: const [],
        sortMode: LibrarySortMode.recent,
        booksRootDir: '/tmp/kadambari_responsive_test_books',
      );
}

Future<void> _pumpWithViewport(
  WidgetTester tester, {
  required Size size,
  required Widget child,
  double textScale = 1.0,
  bool settle = true,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });

  await tester.pumpWidget(
    MediaQuery(
      data: MediaQueryData(
        size: size,
        textScaler: TextScaler.linear(textScale),
        padding: const EdgeInsets.only(top: 24, bottom: 16),
      ),
      child: ProviderScope(
        overrides: [
          libraryControllerProvider.overrideWith(_TestLibraryController.new),
          typographyProvider.overrideWith(TypographyNotifier.new),
        ],
        child: MaterialApp(home: child),
      ),
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 60)));
    await tester.pump();
  }
  expect(tester.takeException(), isNull);
}

void main() {
  test('KadambariResponsive maps Material 3 breakpoints and paddings cleanly', () {
    expect(KadambariResponsive.windowClassForWidth(320), KadambariWindowClass.compact);
    expect(
      KadambariResponsive.windowClassForWidth(390),
      KadambariWindowClass.standard,
    );
    expect(KadambariResponsive.windowClassForWidth(768), KadambariWindowClass.medium);
    expect(
      KadambariResponsive.windowClassForWidth(1024),
      KadambariWindowClass.expanded,
    );

    expect(KadambariResponsive.horizontalPaddingForWidth(320), 16.0);
    expect(KadambariResponsive.horizontalPaddingForWidth(390), 20.0);
    expect(KadambariResponsive.horizontalPaddingForWidth(768), 24.0);
    expect(KadambariResponsive.horizontalPaddingForWidth(1024), 32.0);
  });

  for (final profile in const [
    (label: 'Compact Phone 360x640', size: Size(360, 640), scale: 1.0, rail: false),
    (label: 'iPhone SE 375x667', size: Size(375, 667), scale: 1.0, rail: false),
    (label: 'Standard Phone 390x844', size: Size(390, 844), scale: 1.0, rail: false),
    (label: 'Large Phone 430x932', size: Size(430, 932), scale: 1.0, rail: false),
    (label: 'Tablet Portrait 768x1024', size: Size(768, 1024), scale: 1.0, rail: true),
    (label: 'Tablet Landscape 1024x768', size: Size(1024, 768), scale: 1.0, rail: true),
    (label: 'Compact 360x640 @ 1.3x Font', size: Size(360, 640), scale: 1.3, rail: false),
  ]) {
    testWidgets(
      'BookshelfLibraryScreen & Notes render without overflow on ${profile.label}',
      (WidgetTester tester) async {
        await _pumpWithViewport(
          tester,
          size: profile.size,
          textScale: profile.scale,
          child: const BookshelfLibraryScreen(),
        );

        expect(
          find.byKey(const ValueKey('kadambari_nav_rail')),
          profile.rail ? findsOneWidget : findsNothing,
        );
        expect(
          find.byKey(const ValueKey('kadambari_bottom_nav')),
          profile.rail ? findsNothing : findsOneWidget,
        );

        // Open Appearance sheet and verify modal width constraint on tablets.
        await tester.tap(find.byKey(const ValueKey('library_theme_btn')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final sheetBox = tester.getSize(
          find.byType(CustomThemeCustomizerCard),
        );
        expect(sheetBox.width, lessThanOrEqualTo(KadambariResponsive.modalMaxWidth));
        Navigator.of(tester.element(find.byType(CustomThemeCustomizerCard))).pop();
        await tester.pumpAndSettle();

        // Switch to Notes tab and verify max-width containment on tablets.
        await tester.tap(find.text('Notes'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final folderBox = tester.getSize(
          find.byKey(const ValueKey('notes_folder_b1')),
        );
        expect(folderBox.width, lessThanOrEqualTo(KadambariResponsive.contentMaxWidth));

        // Drill into book notes folder cleanly.
        await tester.tap(find.byKey(const ValueKey('notes_folder_b1')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'Reader overlays and ReflowStudioScreen fit cleanly at 360x640 @ 1.3x and 1024x768',
    (WidgetTester tester) async {
      // Compact 360x640 with 1.3x font scaling: TypographySheet + SelectionFloatingToolbar.
      await _pumpWithViewport(
        tester,
        size: const Size(360, 640),
        textScale: 1.3,
        child: Scaffold(
          body: SingleChildScrollView(
            child: Column(
              children: [
                KadambariTypographySheet(
                  initialSettings: const TypographySettings(),
                  onLiveChanged: (_) {},
                  onCommitted: (_) {},
                ),
                SelectionFloatingToolbar(
                  palette: KadambariThemePalette.sepia,
                  activeColor: HighlightColorToken.amber,
                  isExistingHighlight: true,
                  singleWord: 'epistemology',
                  onSelectColor: (_) {},
                  onDeleteHighlight: () {},
                  onNote: () {},
                  onDefineWord: (_) {},
                  onCopy: () {},
                  onSourcePeek: () {},
                ),
              ],
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const ValueKey('reader_customize_theme_btn')));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      // Dictionary & XRay peek on 360x640 @ 1.3x.
      await _pumpWithViewport(
        tester,
        size: const Size(360, 640),
        textScale: 1.3,
        child: Scaffold(
          body: OfflineDictionarySheet(
            initialWord: 'epistemology',
            palette: KadambariThemePalette.paper,
            lookupOverride: (word) async => rust_dict.DictionaryEntry(
              headword: word,
              queriedWord: word,
              ipa: '/ɪˌpɪstɪˈmɒlədʒi/',
              senses: const [
                rust_dict.DictSense(
                  partOfSpeech: 'noun',
                  definition: 'The philosophical study of knowledge and justified belief.',
                  example: 'Epistemology asks what separates justified belief from opinion.',
                  synonyms: ['gnoseology', 'theory of knowledge'],
                ),
              ],
              etymology: 'Greek episteme (knowledge) + -logy.',
            ),
          ),
        ),
      );

      await _pumpWithViewport(
        tester,
        size: const Size(360, 640),
        textScale: 1.3,
        settle: false,
        child: XRaySourcePeekOverlay(
          pdfPath: '/tmp/sample.pdf',
          initialPageIndex: 0,
          totalPages: 10,
          highlightAnchors: const [],
          initialDarkInvert: false,
          palette: KadambariThemePalette.sepia,
          onClose: () {},
          frameLoaderOverride: (_, __) async => PdfRawFrame(
            width: 4,
            height: 4,
            rgbaBytes: Uint8List.fromList(List<int>.filled(4 * 4 * 4, 220)),
          ),
        ),
      );

      // ReflowStudioScreen on 360x640 @ 1.3x and Tablet Landscape 1024x768.
      await _pumpWithViewport(
        tester,
        size: const Size(360, 640),
        textScale: 1.3,
        settle: false,
        child: const ReflowStudioScreen(
          bookId: 'b1',
          booksRootDir: '/tmp',
          pdfPath: '/tmp/sample.pdf',
          totalSourcePages: 20,
          initialConfig: ReflowConfigDto(),
          palette: KadambariThemePalette.paper,
        ),
      );

      await _pumpWithViewport(
        tester,
        size: const Size(1024, 768),
        settle: false,
        child: const ReflowStudioScreen(
          bookId: 'b1',
          booksRootDir: '/tmp',
          pdfPath: '/tmp/sample.pdf',
          totalSourcePages: 20,
          initialConfig: ReflowConfigDto(),
          palette: KadambariThemePalette.dark,
        ),
      );
    },
  );
}
