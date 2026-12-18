import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kadambari/src/features/reader/services/pdf_render_service.dart';
import 'package:kadambari/src/rust/api/engine.dart' as rust_engine;
import 'package:kadambari/src/rust/pipeline/ocr_ingest.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

typedef OcrChannelInvoker = Future<Map<dynamic, dynamic>?> Function(
  String imagePath,
);

final ocrCoordinatorProvider = Provider<OcrCoordinator>((ref) => OcrCoordinator());

class OcrCoordinator {

  OcrCoordinator({this.channelOverride});
  static const MethodChannel _channel = MethodChannel('com.kadambari.reader/ocr');
  final Set<String> _activeBooks = <String>{};
  final OcrChannelInvoker? channelOverride;

  /// Executes progressive two-speed on-device OCR for scanned/corrupted pages:
  /// 1) Immediate priority pass on pages in `0..14` with incremental recompile.
  /// 2) Thermal-paced background batches of 6 pages with 30ms pauses.
  Future<void> runProgressiveOcr({
    required String bookId,
    required String booksRootDir,
    required List<int> pendingOcrPages,
    VoidCallback? onBatchCommitted,
  }) async {
    if (pendingOcrPages.isEmpty || _activeBooks.contains(bookId)) return;
    _activeBooks.add(bookId);

    try {
      final sortedPages = List<int>.from(pendingOcrPages)..sort();
      final priorityPages = sortedPages.where((pg) => pg <= 14).toList();
      final deferredPages = sortedPages.where((pg) => pg > 14).toList();

      final pdfPath = p.join(booksRootDir, bookId, 'source.pdf');
      final tmpDir = await getTemporaryDirectory();

      String scriptHint = 'auto';
      if (priorityPages.isNotEmpty) {
        final batch = await _recognizePages(
          bookId: bookId,
          pdfPath: pdfPath,
          tmpDirPath: tmpDir.path,
          pages: priorityPages,
          thermalPause: false,
          scriptHint: scriptHint,
          onDetectedScript: (s) => scriptHint = s,
        );
        if (batch.isNotEmpty) {
          await rust_engine.commitOcrBatchAndRecompile(
            bookId: bookId,
            booksRootDir: booksRootDir,
            batch: batch,
            triggerIncrementalCompile: true,
          );
          onBatchCommitted?.call();
        }
      }

      const batchSize = 6;
      for (var i = 0; i < deferredPages.length; i += batchSize) {
        final end = (i + batchSize) > deferredPages.length
            ? deferredPages.length
            : (i + batchSize);
        final chunk = deferredPages.sublist(i, end);
        final batch = await _recognizePages(
          bookId: bookId,
          pdfPath: pdfPath,
          tmpDirPath: tmpDir.path,
          pages: chunk,
          thermalPause: true,
          scriptHint: scriptHint,
          onDetectedScript: (s) => scriptHint = s,
        );
        if (batch.isNotEmpty) {
          await rust_engine.commitOcrBatchAndRecompile(
            bookId: bookId,
            booksRootDir: booksRootDir,
            batch: batch,
            triggerIncrementalCompile: true,
          );
          onBatchCommitted?.call();
        }
      }
    } finally {
      _activeBooks.remove(bookId);
    }
  }

  Future<List<OcrPageInput>> _recognizePages({
    required String bookId,
    required String pdfPath,
    required String tmpDirPath,
    required List<int> pages,
    required bool thermalPause,
    String scriptHint = 'auto',
    ValueChanged<String>? onDetectedScript,
  }) async {
    final results = <OcrPageInput>[];
    var activeScript = scriptHint;

    final scratchDir = Directory(p.join(tmpDirPath, 'ocr_scratch'));
    if (!scratchDir.existsSync()) {
      await scratchDir.create(recursive: true);
    }

    for (final pageIndex in pages) {
      final scratchPath = p.join(
        scratchDir.path,
        'p_$pageIndex.jpg',
      );
      try {
        final rendered = await PdfRenderService.renderPageToFile(
          pdfPath: pdfPath,
          pageIndex: pageIndex,
          targetWidth: 1600,
          outPath: scratchPath,
          jpegQuality: 90,
        );

        final response = channelOverride != null
            ? await channelOverride!(scratchPath)
            : await _channel.invokeMapMethod<dynamic, dynamic>(
                'recognizePage',
                <String, dynamic>{
                  'imagePath': scratchPath,
                  'script': activeScript,
                  'languages': const [
                    'en-US',
                    'hi-IN',
                    'mr-IN',
                    'sa-IN',
                    'ur-PK',
                    'ar-SA',
                  ],
                  'accurate': true,
                },
              );

        final detected = response?['detectedScript'] as String?;
        if (detected != null && detected.isNotEmpty) {
          activeScript = detected;
          onDetectedScript?.call(detected);
        }

        final rawSpans = response?['spans'] as List<dynamic>? ?? const [];
        final words = <OcrWordBox>[];
        for (final entry in rawSpans) {
          if (entry is! Map) continue;
          final text = (entry['text'] as String? ?? '').trim();
          if (text.isEmpty) continue;
          words.add(
            OcrWordBox(
              text: text,
              x0: (entry['x0'] as num? ?? 0.0).toDouble(),
              y0: (entry['y0'] as num? ?? 0.0).toDouble(),
              x1: (entry['x1'] as num? ?? 0.0).toDouble(),
              y1: (entry['y1'] as num? ?? 0.0).toDouble(),
              confidence: (entry['confidence'] as num? ?? 0.85).toDouble(),
            ),
          );
        }

        results.add(
          OcrPageInput(
            pageIndex: pageIndex,
            pageWidthPt: rendered.pageWidthPt,
            pageHeightPt: rendered.pageHeightPt,
            words: words,
          ),
        );
      } on Exception {
        // Skip unreadable page without aborting remaining pages.
      } finally {
        final scratchFile = File(scratchPath);
        if (scratchFile.existsSync()) {
          await scratchFile.delete();
        }
      }

      if (thermalPause) {
        await Future<void>.delayed(const Duration(milliseconds: 30));
      }
    }

    return results;
  }
}
