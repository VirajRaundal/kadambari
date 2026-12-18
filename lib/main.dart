import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kadambari/src/core/storage/asset_unpacker.dart';
import 'package:kadambari/src/core/theme/reader_theme.dart';
import 'package:kadambari/src/features/library/library_screen.dart';
import 'package:kadambari/src/features/library/ocr_coordinator.dart';
import 'package:kadambari/src/features/library/share_intent_wrapper.dart';
import 'package:kadambari/src/features/library/state/library_controller.dart';
import 'package:kadambari/src/rust/api/dictionary.dart' as rust_dict;
import 'package:kadambari/src/rust/api/engine.dart' as rust_engine;
import 'package:kadambari/src/rust/api/library.dart' as rust_lib;
import 'package:kadambari/src/rust/frb_generated.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await RustLib.init();

    final docsDir = await getApplicationDocumentsDirectory();
    final unpackedFuture = OfflineAssetUnpacker.ensureUnpacked();
    final savedAppearance = await TypographyNotifier.loadPersistedSettings();
    final unpacked = await unpackedFuture;

    await Future.wait([
      rust_lib.initLibraryDb(dbPath: p.join(docsDir.path, 'kadambari_library.db')),
      if (unpacked.dictDbPath != null)
        rust_dict.initOfflineDictionary(dictDbPath: unpacked.dictDbPath!),
      if (unpacked.dehyphenFstPath != null)
        rust_engine.initDehyphenDictionary(
          fstZstPath: unpacked.dehyphenFstPath!,
        ),
    ]);

    runApp(
      ProviderScope(
        overrides: [
          typographyProvider.overrideWith(() => TypographyNotifier(savedAppearance)),
          pendingOcrHookProvider.overrideWith((ref) {
            final coordinator = ref.read(ocrCoordinatorProvider);
            return (bookId, booksRootDir, pages) {
              unawaited(
                coordinator.runProgressiveOcr(
                  bookId: bookId,
                  booksRootDir: booksRootDir,
                  pendingOcrPages: pages,
                  onBatchCommitted: () => unawaited(
                    ref.read(libraryControllerProvider.notifier).refreshBooks(),
                  ),
                ),
              );
            };
          }),
        ],
        child: const KadambariApp(),
      ),
    );
  } on Exception catch (err, st) {
    debugPrint('Kadambari startup failed: $err\n$st');
    runApp(_StartupErrorApp(error: err));
  }
}

class KadambariApp extends ConsumerWidget {
  const KadambariApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final palette = ref.watch(typographyProvider).palette;
    return MaterialApp(
      title: 'Kadambari',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: palette.brightness,
        scaffoldBackgroundColor: palette.background,
        colorScheme: ColorScheme.fromSeed(
          seedColor: palette.accent,
          brightness: palette.brightness,
        ),
        useMaterial3: true,
      ),
      home: const ShareIntentWrapper(child: BookshelfLibraryScreen()),
      onUnknownRoute: (_) => MaterialPageRoute<void>(
        builder: (_) => const ShareIntentWrapper(child: BookshelfLibraryScreen()),
      ),
    );
  }
}

class _StartupErrorApp extends StatelessWidget {
  const _StartupErrorApp({required this.error});
  final Object error;

  @override
  Widget build(BuildContext context) => MaterialApp(
      debugShowCheckedModeBanner: false,
      home: Scaffold(
        backgroundColor: const Color(0xFFF6F1E7),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(18),
                      child: Image.asset(
                        'assets/logo/kadambari_logo.png',
                        width: 84,
                        height: 84,
                        fit: BoxFit.cover,
                      ),
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      'Kadambari failed to initialize',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF2B2118),
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      '$error',
                      style: const TextStyle(
                        fontSize: 13,
                        color: Color(0xFF5C4D3C),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
}
