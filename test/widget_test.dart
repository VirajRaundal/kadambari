import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kadambari/main.dart';
import 'package:kadambari/src/core/theme/reader_theme.dart';
import 'package:kadambari/src/features/library/state/library_controller.dart';

class _EmptyTestLibraryController extends LibraryController {
  @override
  Future<LibraryState> build() async => const LibraryState(
        books: [],
        activeImports: [],
        sortMode: LibrarySortMode.recent,
        booksRootDir: '/tmp/kadambari_test_books',
      );
}

void main() {
  testWidgets('KadambariApp renders BookshelfLibraryScreen with default sepia theme', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          libraryControllerProvider
              .overrideWith(_EmptyTestLibraryController.new),
        ],
        child: const KadambariApp(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Kadambari'), findsOneWidget);
    expect(find.text('Your offline shelf is empty'), findsOneWidget);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(KadambariApp)),
    );
    expect(container.read(typographyProvider).themeId, KadambariThemeId.sepia);
    container.read(typographyProvider.notifier).setTheme(KadambariThemeId.oled);
    await tester.pump();
    expect(container.read(typographyProvider).palette.isDark, isTrue);
  });
}
