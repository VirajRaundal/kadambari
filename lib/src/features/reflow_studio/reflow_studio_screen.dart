import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:kadambari/src/core/responsive/responsive_layout.dart';
import 'package:kadambari/src/core/theme/reader_theme.dart';
import 'package:kadambari/src/features/reflow_studio/models/reflow_config_dto.dart';
import 'package:kadambari/src/features/reflow_studio/widgets/pdf_margin_crop_canvas.dart';
import 'package:kadambari/src/rust/api/engine.dart' as rust_engine;

@immutable
class ReflowStudioResult {

  const ReflowStudioResult({
    required this.newRevision,
    required this.elapsedMs,
  });
  final int newRevision;
  final int elapsedMs;
}

class ReflowStudioScreen extends StatefulWidget {

  const ReflowStudioScreen({
    super.key,
    required this.bookId,
    required this.booksRootDir,
    required this.pdfPath,
    required this.totalSourcePages,
    required this.initialConfig,
    required this.palette,
  });
  final String bookId;
  final String booksRootDir;
  final String pdfPath;
  final int totalSourcePages;
  final ReflowConfigDto initialConfig;
  final KadambariThemePalette palette;

  @override
  State<ReflowStudioScreen> createState() => _ReflowStudioScreenState();
}

class _ReflowStudioScreenState extends State<ReflowStudioScreen> {
  late ReflowConfigDto _draft;
  int _previewPageIndex = 0;
  late bool _nightInvert;
  bool _recompiling = false;

  @override
  void initState() {
    super.initState();
    _draft = widget.initialConfig;
    _nightInvert = widget.palette.isDark;
  }

  void _stepPage(int delta) {
    final maxPage = math.max(0, widget.totalSourcePages - 1);
    setState(() {
      _previewPageIndex = (_previewPageIndex + delta).clamp(0, maxPage);
    });
  }

  Future<void> _applyAndRecompile() async {
    if (_recompiling) return;
    setState(() => _recompiling = true);
    final sw = Stopwatch()..start();
    try {
      final newRev = await rust_engine.recompileBookReflow(
        bookId: widget.bookId,
        booksRootDir: widget.booksRootDir,
        reflowConfigJson: _draft.toRustJsonString(),
      );
      sw.stop();
      if (!mounted) return;
      Navigator.of(context).pop(
        ReflowStudioResult(
          newRevision: newRev,
          elapsedMs: sw.elapsedMilliseconds,
        ),
      );
    } on Exception catch (e) {
      if (!mounted) return;
      setState(() => _recompiling = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Reflow failed: $e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    final parityLabel = _previewPageIndex % 2 == 0 ? 'Even' : 'Odd';
    final screenSize = MediaQuery.sizeOf(context);
    final isWide = screenSize.width >= KadambariResponsive.expandedMinWidth;
    final hPad = KadambariResponsive.horizontalPaddingForWidth(screenSize.width);
    final maxCanvasHeight = isWide
        ? math.max(240.0, screenSize.height * 0.62)
        : math.min(280.0, math.max(150.0, screenSize.height * 0.34));

    final previewSection = Column(
      mainAxisSize: isWide ? MainAxisSize.max : MainAxisSize.min,
      children: [
        if (isWide)
          Expanded(
            child: Container(
              width: double.infinity,
              color: Colors.black.withValues(alpha: 0.14),
              padding: EdgeInsets.fromLTRB(hPad, 16, hPad, 10),
              child: PdfMarginCropCanvas(
                pdfPath: widget.pdfPath,
                pageIndex: _previewPageIndex,
                cropRect: _draft.cropRect,
                nightInvert: _nightInvert,
                palette: palette,
                onCropChanged: (rect) =>
                    setState(() => _draft = _draft.copyWith(cropRect: rect)),
              ),
            ),
          )
        else
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: maxCanvasHeight),
            child: Container(
              width: double.infinity,
              color: Colors.black.withValues(alpha: 0.14),
              padding: EdgeInsets.fromLTRB(hPad, 12, hPad, 6),
              child: PdfMarginCropCanvas(
                pdfPath: widget.pdfPath,
                pageIndex: _previewPageIndex,
                cropRect: _draft.cropRect,
                nightInvert: _nightInvert,
                palette: palette,
                onCropChanged: (rect) =>
                    setState(() => _draft = _draft.copyWith(cropRect: rect)),
              ),
            ),
          ),
        Padding(
          padding: EdgeInsets.symmetric(
            horizontal: math.max(8.0, hPad - 6),
            vertical: 2,
          ),
          child: LayoutBuilder(
            builder: (context, constraints) => FittedBox(
              fit: BoxFit.scaleDown,
              child: ConstrainedBox(
                constraints: BoxConstraints(minWidth: constraints.maxWidth),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          constraints: const BoxConstraints(
                            minWidth: 36,
                            minHeight: 44,
                          ),
                          padding: EdgeInsets.zero,
                          visualDensity: VisualDensity.compact,
                          onPressed: _previewPageIndex > 0
                              ? () => _stepPage(-1)
                              : null,
                          icon: const Icon(Icons.chevron_left_rounded),
                        ),
                        Text(
                          'Page ${_previewPageIndex + 1} ($parityLabel)',
                          maxLines: 1,
                          style: TextStyle(
                            color: palette.foreground,
                            fontWeight: FontWeight.w600,
                            fontSize: 12.5,
                            fontFeatures: KadambariResponsive.tabularFigures,
                          ),
                        ),
                        IconButton(
                          constraints: const BoxConstraints(
                            minWidth: 36,
                            minHeight: 44,
                          ),
                          padding: EdgeInsets.zero,
                          visualDensity: VisualDensity.compact,
                          onPressed:
                              _previewPageIndex + 1 < widget.totalSourcePages
                                  ? () => _stepPage(1)
                                  : null,
                          icon: const Icon(Icons.chevron_right_rounded),
                        ),
                      ],
                    ),
                    const SizedBox(width: 8),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        OutlinedButton(
                          key: const ValueKey('reflow_trim_8_chip'),
                          style: OutlinedButton.styleFrom(
                            foregroundColor: palette.foreground,
                            side: BorderSide(
                              color:
                                  palette.mutedForeground.withValues(alpha: 0.28),
                            ),
                            backgroundColor: palette.hudSurface,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 6,
                            ),
                            minimumSize: const Size(0, 36),
                            tapTargetSize: MaterialTapTargetSize.padded,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10),
                            ),
                          ),
                          onPressed: () => setState(
                            () => _draft = _draft.copyWith(
                              cropRect: ReflowCropRect.trim8Percent,
                            ),
                          ),
                          child: const Text(
                            'Trim 8% Edges',
                            maxLines: 1,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        const SizedBox(width: 2),
                        TextButton(
                          style: TextButton.styleFrom(
                            foregroundColor: palette.accent,
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            minimumSize: const Size(44, 44),
                          ),
                          onPressed: () => setState(
                            () => _draft = _draft.copyWith(
                              cropRect: ReflowCropRect.fullPage,
                            ),
                          ),
                          child: const Text(
                            'Reset',
                            maxLines: 1,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (!isWide)
          Divider(
            height: 1,
            thickness: 0.5,
            color: palette.mutedForeground.withValues(alpha: 0.16),
          ),
      ],
    );

    Widget buildProfileCard(ReflowLayoutProfile prof) {
      final selected = _draft.profile == prof;
      return InkWell(
        key: ValueKey('profile_${prof.name}'),
        borderRadius: BorderRadius.circular(12),
        onTap: () => setState(
          () => _draft = _draft.applyProfilePreset(prof),
        ),
        child: Container(
          constraints: const BoxConstraints(minHeight: 74),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: selected
                ? palette.accent.withValues(alpha: 0.15)
                : palette.hudSurface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected
                  ? palette.accent
                  : palette.mutedForeground.withValues(alpha: 0.22),
              width: selected ? 1.8 : 1.0,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                prof.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: palette.foreground,
                  fontWeight: FontWeight.w700,
                  fontSize: 13.5,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                prof.subtitle,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: palette.mutedForeground,
                  fontSize: 11.5,
                  height: 1.3,
                ),
              ),
            ],
          ),
        ),
      );
    }

    Widget buildHeuristicSwitch({
      required String label,
      required bool value,
      required ValueChanged<bool> onChanged,
    }) =>
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          visualDensity: const VisualDensity(vertical: -1),
          title: Text(
            label,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: palette.foreground,
              fontSize: 13.5,
              fontWeight: FontWeight.w500,
            ),
          ),
          value: value,
          activeThumbColor: palette.accent,
          onChanged: onChanged,
        );

    final controlsColumn = Column(
      children: [
        Expanded(
          child: ListView(
            padding: EdgeInsets.fromLTRB(hPad, 12, hPad, 20),
            children: [
              Text(
                'LAYOUT PROFILE',
                style: TextStyle(
                  color: palette.mutedForeground,
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0.8,
                ),
              ),
              const SizedBox(height: 8),
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: buildProfileCard(ReflowLayoutProfile.auto)),
                    const SizedBox(width: 8),
                    Expanded(child: buildProfileCard(ReflowLayoutProfile.novel)),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: buildProfileCard(ReflowLayoutProfile.academic),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: buildProfileCard(ReflowLayoutProfile.technical),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              buildHeuristicSwitch(
                label: 'Strip Running Headers & Footers',
                value: _draft.stripHeadersFooters,
                onChanged: (v) => setState(
                  () => _draft = _draft.copyWith(stripHeadersFooters: v),
                ),
              ),
              buildHeuristicSwitch(
                label: 'Offline FST Dehyphenation',
                value: _draft.dehyphenate,
                onChanged: (v) =>
                    setState(() => _draft = _draft.copyWith(dehyphenate: v)),
              ),
              buildHeuristicSwitch(
                label: 'Extract Tables, Figures & Equations',
                value: _draft.extractHybridFigures,
                onChanged: (v) => setState(
                  () => _draft = _draft.copyWith(extractHybridFigures: v),
                ),
              ),
              buildHeuristicSwitch(
                label: 'Detect Academic Footnotes',
                value: _draft.detectFootnotes,
                onChanged: (v) => setState(
                  () => _draft = _draft.copyWith(detectFootnotes: v),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Paragraph Split Sensitivity',
                      style: TextStyle(
                        color: palette.foreground,
                        fontWeight: FontWeight.w600,
                        fontSize: 13.5,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '${_draft.paragraphGapMultiplier.toStringAsFixed(2)}x',
                    style: TextStyle(
                      color: palette.mutedForeground,
                      fontWeight: FontWeight.w600,
                      fontFeatures: KadambariResponsive.tabularFigures,
                    ),
                  ),
                ],
              ),
              Slider(
                key: const ValueKey('reflow_gap_slider'),
                value: _draft.paragraphGapMultiplier.clamp(1.10, 1.80),
                min: 1.10,
                max: 1.80,
                divisions: 14,
                activeColor: palette.accent,
                onChanged: (v) => setState(
                  () => _draft = _draft.copyWith(paragraphGapMultiplier: v),
                ),
              ),
            ],
          ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: EdgeInsets.fromLTRB(hPad, 8, hPad, 16),
            child: SizedBox(
              width: double.infinity,
              child: ConstrainedBox(
                constraints: const BoxConstraints(
                  minHeight: kMinInteractiveDimension,
                ),
                child: FilledButton(
                  key: const ValueKey('apply_reflow_btn'),
                  style: FilledButton.styleFrom(
                    backgroundColor: palette.accent,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: _recompiling ? null : _applyAndRecompile,
                  child: _recompiling
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                            strokeWidth: 2.2,
                            color: Colors.white,
                          ),
                        )
                      : const Text(
                          'Apply & Re-Reflow Book',
                          style: TextStyle(fontWeight: FontWeight.w700),
                        ),
                ),
              ),
            ),
          ),
        ),
      ],
    );

    return Scaffold(
      backgroundColor: palette.background,
      appBar: AppBar(
        backgroundColor: palette.hudSurface,
        foregroundColor: palette.foreground,
        title: const Text('Reflow Studio'),
        actions: [
          IconButton(
            tooltip: 'Night Invert',
            icon: Icon(
              _nightInvert ? Icons.light_mode_rounded : Icons.dark_mode_rounded,
              color: palette.accent,
            ),
            onPressed: () => setState(() => _nightInvert = !_nightInvert),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        bottom: false,
        child: isWide
            ? Row(
                children: [
                  Expanded(flex: 5, child: previewSection),
                  VerticalDivider(
                    width: 1,
                    thickness: 0.5,
                    color: palette.mutedForeground.withValues(alpha: 0.18),
                  ),
                  Expanded(
                    flex: 6,
                    child: KadambariConstrainedBody(child: controlsColumn),
                  ),
                ],
              )
            : KadambariConstrainedBody(
                child: Column(
                  children: [
                    previewSection,
                    Expanded(child: controlsColumn),
                  ],
                ),
              ),
      ),
    );
  }
}
