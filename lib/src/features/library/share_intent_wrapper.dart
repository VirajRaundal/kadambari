import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kadambari/src/features/library/state/library_controller.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';

class ShareIntentWrapper extends ConsumerStatefulWidget {

  const ShareIntentWrapper({super.key, required this.child});
  final Widget child;

  @override
  ConsumerState<ShareIntentWrapper> createState() => _ShareIntentWrapperState();
}

class _ShareIntentWrapperState extends ConsumerState<ShareIntentWrapper> {
  StreamSubscription<List<SharedMediaFile>>? _mediaSub;

  @override
  void initState() {
    super.initState();
    unawaited(_initShareListeners());
  }

  Future<void> _initShareListeners() async {
    try {
      _mediaSub = ReceiveSharingIntent.instance.getMediaStream().listen(
        _handleSharedFiles,
        onError: (_) {},
      );

      final initialMedia =
          await ReceiveSharingIntent.instance.getInitialMedia();
      if (!mounted) return;
      if (initialMedia.isNotEmpty) {
        await _handleSharedFiles(initialMedia);
        await ReceiveSharingIntent.instance.reset();
      }
    } on Exception {
      // Ignore on unsupported desktop/widget-test platforms.
    }
  }

  Future<void> _handleSharedFiles(List<SharedMediaFile> files) async {
    final docPaths = files
        .map((f) => f.path)
        .where((path) {
          if (path.isEmpty) return false;
          final lower = path.toLowerCase();
          return lower.endsWith('.pdf') ||
              lower.endsWith('.epub') ||
              lower.endsWith('.docx') ||
              lower.endsWith('.doc') ||
              lower.endsWith('.rtf') ||
              lower.endsWith('.txt') ||
              lower.endsWith('.mobi') ||
              lower.endsWith('.prc') ||
              lower.endsWith('.azw');
        })
        .toList();
    if (docPaths.isEmpty || !mounted) return;
    await ref.read(libraryControllerProvider.notifier).importBookPaths(docPaths);
  }

  @override
  void dispose() {
    unawaited(_mediaSub?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
