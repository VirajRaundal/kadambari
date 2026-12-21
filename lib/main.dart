import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kadambari/src/core/theme/reader_theme.dart';
import 'package:kadambari/src/features/library/library_screen.dart';
import 'package:kadambari/src/features/library/share_intent_wrapper.dart';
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
    final savedAppearanceFuture = TypographyNotifier.loadPersistedSettings();
    final kdictFuture = rootBundle.load('assets/dictionaries/kadambari_en.kdict');
    final fstFuture = rootBundle.load('assets/dictionaries/en_dehyphen.fst.zst');
    final savedAppearance = await savedAppearanceFuture;
    final kdictData = await kdictFuture;
    final fstData = await fstFuture;

    // Reclaim stale unpacked SQLite dictionary / FST copy left by older builds.
    final supportDir = await getApplicationSupportDirectory();
    final legacyDictDir = Directory(p.join(supportDir.path, 'dictionaries'));
    if (legacyDictDir.existsSync()) {
      await legacyDictDir.delete(recursive: true);
    }

    await Future.wait([
      rust_lib.initLibraryDb(dbPath: p.join(docsDir.path, 'kadambari_library.db')),
      rust_dict.initOfflineDictionaryBytes(
        kdictBytes: kdictData.buffer.asUint8List(
          kdictData.offsetInBytes,
          kdictData.lengthInBytes,
        ),
      ),
      rust_engine.initDehyphenDictionaryBytes(
        compressedBytes: fstData.buffer.asUint8List(
          fstData.offsetInBytes,
          fstData.lengthInBytes,
        ),
      ),
    ]);

    runApp(
      ProviderScope(
        overrides: [
          typographyProvider.overrideWith(() => TypographyNotifier(savedAppearance)),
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
