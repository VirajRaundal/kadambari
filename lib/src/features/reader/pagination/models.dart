import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:kadambari/src/core/theme/reader_theme.dart';
import 'package:kadambari/src/features/reader/pagination/hyphenator.dart';
import 'package:kadambari/src/features/reflow_studio/models/reflow_config_dto.dart';

@immutable
class NormRectDto {

  const NormRectDto({
    required this.x0,
    required this.y0,
    required this.x1,
    required this.y1,
  });

  factory NormRectDto.fromJson(Map<String, dynamic> json) => NormRectDto(
        x0: (json['x0'] as num? ?? 0.0).toDouble().clamp(0.0, 1.0),
        y0: (json['y0'] as num? ?? 0.0).toDouble().clamp(0.0, 1.0),
        x1: (json['x1'] as num? ?? 1.0).toDouble().clamp(0.0, 1.0),
        y1: (json['y1'] as num? ?? 1.0).toDouble().clamp(0.0, 1.0),
      );
  final double x0;
  final double y0;
  final double x1;
  final double y1;

  static const NormRectDto fullPage =
      NormRectDto(x0: 0.0, y0: 0.0, x1: 1.0, y1: 1.0);
  static const NormRectDto trim8Percent =
      NormRectDto(x0: 0.08, y0: 0.08, x1: 0.92, y1: 0.92);

  Map<String, dynamic> toJson() => {'x0': x0, 'y0': y0, 'x1': x1, 'y1': y1};

  NormRectDto copyWith({
    double? x0,
    double? y0,
    double? x1,
    double? y1,
  }) =>
      NormRectDto(
        x0: x0 ?? this.x0,
        y0: y0 ?? this.y0,
        x1: x1 ?? this.x1,
        y1: y1 ?? this.y1,
      );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is NormRectDto &&
          x0 == other.x0 &&
          y0 == other.y0 &&
          x1 == other.x1 &&
          y1 == other.y1;

  @override
  int get hashCode => Object.hash(x0, y0, x1, y1);
}

@immutable
class SourceAnchorDto {

  const SourceAnchorDto({required this.page, required this.rect});

  factory SourceAnchorDto.fromJson(Map<String, dynamic> json) =>
      SourceAnchorDto(
        page: (json['page'] as num).toInt(),
        rect: NormRectDto.fromJson(json['rect'] as Map<String, dynamic>),
      );
  final int page;
  final NormRectDto rect;

  Map<String, dynamic> toJson() => {'page': page, 'rect': rect.toJson()};

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is SourceAnchorDto && page == other.page && rect == other.rect;

  @override
  int get hashCode => Object.hash(page, rect);
}

/// Strictly typed discriminated union matching Rust `model::SpanStyle`.
@immutable
sealed class InlineSpanStyle {
  const InlineSpanStyle();

  factory InlineSpanStyle.fromJson(Map<String, dynamic> json) => switch (json['kind'] as String? ?? 'normal') {
      'italic' => const ItalicSpanStyle(),
      'bold' => const BoldSpanStyle(),
      'bold_italic' => const BoldItalicSpanStyle(),
      'monospace' => const MonospaceSpanStyle(),
      'superscript' => const SuperscriptSpanStyle(),
      'footnote_ref' =>
        FootnoteRefSpanStyle(json['footnote_id'] as String? ?? ''),
      _ => const NormalSpanStyle(),
    };
}

final class NormalSpanStyle extends InlineSpanStyle {
  const NormalSpanStyle();
}

final class ItalicSpanStyle extends InlineSpanStyle {
  const ItalicSpanStyle();
}

final class BoldSpanStyle extends InlineSpanStyle {
  const BoldSpanStyle();
}

final class BoldItalicSpanStyle extends InlineSpanStyle {
  const BoldItalicSpanStyle();
}

final class MonospaceSpanStyle extends InlineSpanStyle {
  const MonospaceSpanStyle();
}

final class SuperscriptSpanStyle extends InlineSpanStyle {
  const SuperscriptSpanStyle();
}

final class FootnoteRefSpanStyle extends InlineSpanStyle {
  const FootnoteRefSpanStyle(this.footnoteId);
  final String footnoteId;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FootnoteRefSpanStyle && footnoteId == other.footnoteId;

  @override
  int get hashCode => footnoteId.hashCode;
}

@immutable
class InlineSpanDto {

  const InlineSpanDto({
    required this.start,
    required this.end,
    this.style = const NormalSpanStyle(),
  });

  factory InlineSpanDto.fromJson(Map<String, dynamic> json) {
    final styleJson = json['style'] as Map<String, dynamic>? ?? const {};
    return InlineSpanDto(
      start: (json['start'] as num).toInt(),
      end: (json['end'] as num).toInt(),
      style: InlineSpanStyle.fromJson(styleJson),
    );
  }
  final int start;
  final int end;
  final InlineSpanStyle style;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is InlineSpanDto &&
          start == other.start &&
          end == other.end &&
          style == other.style;

  @override
  int get hashCode => Object.hash(start, end, style);
}

@immutable
class FootnotePayloadDto {

  const FootnotePayloadDto({
    required this.marker,
    required this.text,
    required this.sourcePage,
  });

  factory FootnotePayloadDto.fromJson(Map<String, dynamic> json) =>
      FootnotePayloadDto(
        marker: json['marker'] as String,
        text: json['text'] as String,
        sourcePage: (json['source_page'] as num).toInt(),
      );
  final String marker;
  final String text;
  final int sourcePage;
}

enum HybridKindDto {
  figure,
  table,
  equation;

  static HybridKindDto fromWire(String wire) => switch (wire) {
        'table' => HybridKindDto.table,
        'equation' => HybridKindDto.equation,
        _ => HybridKindDto.figure,
      };
}

enum BlockAlign {
  start,
  center,
  end,
  justify;

  static BlockAlign? fromWire(Object? wire) => switch (wire) {
        'start' => BlockAlign.start,
        'center' => BlockAlign.center,
        'end' => BlockAlign.end,
        'justify' => BlockAlign.justify,
        _ => null,
      };
}

/// Optional CSS/HTML styling metadata parsed from EPUB/MOBI books.
@immutable
class BlockStyleDto {
  const BlockStyleDto({
    this.align,
    this.fontScale,
    this.bold,
    this.italic,
    this.colorArgb,
    this.spaceBeforeEm,
    this.spaceAfterEm,
  });

  static BlockStyleDto? fromJson(Object? raw) {
    if (raw is! Map<String, dynamic>) return null;
    final align = BlockAlign.fromWire(raw['align']);
    final fontScale = (raw['font_scale'] as num?)?.toDouble();
    final bold = raw['bold'] as bool?;
    final italic = raw['italic'] as bool?;
    final colorArgb = (raw['color'] as num?)?.toInt();
    final spaceBeforeEm = (raw['space_before_em'] as num?)?.toDouble();
    final spaceAfterEm = (raw['space_after_em'] as num?)?.toDouble();
    if (align == null &&
        fontScale == null &&
        bold == null &&
        italic == null &&
        colorArgb == null &&
        spaceBeforeEm == null &&
        spaceAfterEm == null) {
      return null;
    }
    return BlockStyleDto(
      align: align,
      fontScale: fontScale,
      bold: bold,
      italic: italic,
      colorArgb: colorArgb,
      spaceBeforeEm: spaceBeforeEm,
      spaceAfterEm: spaceAfterEm,
    );
  }

  final BlockAlign? align;
  final double? fontScale;
  final bool? bold;
  final bool? italic;
  final int? colorArgb;
  final double? spaceBeforeEm;
  final double? spaceAfterEm;
}

@immutable
sealed class SemanticBlock {

  factory SemanticBlock.fromJson(Map<String, dynamic> json) {
    final type = json['type'] as String;
    final id = (json['id'] as num).toInt();
    final sourceMap = _parseJsonList(json['source_map'], SourceAnchorDto.fromJson);
    final style = BlockStyleDto.fromJson(json['style']);

    return switch (type) {
      'heading' => HeadingBlock(
          id: id,
          level: (json['level'] as num).toInt(),
          text: json['text'] as String,
          style: style,
          sourceMap: sourceMap,
        ),
      'paragraph' => ParagraphBlock(
          id: id,
          text: json['text'] as String,
          spans: _parseJsonList(json['spans'], InlineSpanDto.fromJson),
          indent: json['indent'] as bool? ?? false,
          style: style,
          sourceMap: sourceMap,
        ),
      'blockquote' => BlockquoteBlock(
          id: id,
          text: json['text'] as String,
          spans: _parseJsonList(json['spans'], InlineSpanDto.fromJson),
          style: style,
          sourceMap: sourceMap,
        ),
      'code_block' => CodeBlock(
          id: id,
          text: json['text'] as String,
          preserveNewlines: json['preserve_newlines'] as bool? ?? true,
          sourceMap: sourceMap,
        ),
      'hybrid_figure' => HybridFigureBlock(
          id: id,
          kind: HybridKindDto.fromWire(json['kind'] as String? ?? 'figure'),
          sourcePage: (json['source_page'] as num?)?.toInt() ??
              (sourceMap.isNotEmpty ? sourceMap.first.page : 0),
          cropRect: json['crop_rect'] != null
              ? NormRectDto.fromJson(
                  json['crop_rect'] as Map<String, dynamic>,
                )
              : (sourceMap.isNotEmpty
                  ? sourceMap.first.rect
                  : const NormRectDto(x0: 0, y0: 0, x1: 1, y1: 1)),
          aspectRatio: (json['aspect_ratio'] as num).toDouble(),
          invertInDarkMode: json['invert_in_dark_mode'] as bool? ?? false,
          caption: json['caption'] as String?,
          assetRelPath: json['asset_rel_path'] as String?,
          sourceMap: sourceMap,
        ),
      'scene_break' => SceneBreakBlock(
          id: id,
          glyph: json['glyph'] as String?,
        ),
      _ => throw FormatException('Unknown SemanticBlock type: $type'),
    };
  }
  const SemanticBlock();

  int get id;
  List<SourceAnchorDto> get sourceMap;

  String get plainText => switch (this) {
        HeadingBlock(:final text) => text,
        ParagraphBlock(:final text) => text,
        BlockquoteBlock(:final text) => text,
        CodeBlock(:final text) => text,
        HybridFigureBlock(:final caption) => caption ?? '',
        SceneBreakBlock(:final glyph) => glyph ?? '',
      };

  int get textLength => plainText.length;

  static List<T> _parseJsonList<T>(
    Object? raw,
    T Function(Map<String, dynamic>) decode,
  ) {
    if (raw is! List) return const [];
    return [for (final e in raw) decode(e as Map<String, dynamic>)];
  }
}

final class HeadingBlock extends SemanticBlock {

  const HeadingBlock({
    required this.id,
    required this.level,
    required this.text,
    this.style,
    this.sourceMap = const [],
  });
  @override
  final int id;
  final int level;
  final String text;
  final BlockStyleDto? style;
  @override
  final List<SourceAnchorDto> sourceMap;
}

final class ParagraphBlock extends SemanticBlock {

  const ParagraphBlock({
    required this.id,
    required this.text,
    this.spans = const [],
    this.indent = false,
    this.style,
    this.sourceMap = const [],
  });
  @override
  final int id;
  final String text;
  final List<InlineSpanDto> spans;
  final bool indent;
  final BlockStyleDto? style;
  @override
  final List<SourceAnchorDto> sourceMap;
}

final class BlockquoteBlock extends SemanticBlock {

  const BlockquoteBlock({
    required this.id,
    required this.text,
    this.spans = const [],
    this.style,
    this.sourceMap = const [],
  });
  @override
  final int id;
  final String text;
  final List<InlineSpanDto> spans;
  final BlockStyleDto? style;
  @override
  final List<SourceAnchorDto> sourceMap;
}

final class CodeBlock extends SemanticBlock {

  const CodeBlock({
    required this.id,
    required this.text,
    this.preserveNewlines = true,
    this.sourceMap = const [],
  });
  @override
  final int id;
  final String text;
  final bool preserveNewlines;
  @override
  final List<SourceAnchorDto> sourceMap;
}

final class HybridFigureBlock extends SemanticBlock {

  const HybridFigureBlock({
    required this.id,
    required this.kind,
    required this.sourcePage,
    required this.cropRect,
    required this.aspectRatio,
    this.invertInDarkMode = false,
    this.caption,
    this.assetRelPath,
    this.sourceMap = const [],
  });
  @override
  final int id;
  final HybridKindDto kind;
  final int sourcePage;
  final NormRectDto cropRect;
  final double aspectRatio;
  final bool invertInDarkMode;
  final String? caption;
  final String? assetRelPath;
  @override
  final List<SourceAnchorDto> sourceMap;
}

final class SceneBreakBlock extends SemanticBlock {

  const SceneBreakBlock({required this.id, this.glyph});
  @override
  final int id;
  final String? glyph;

  @override
  List<SourceAnchorDto> get sourceMap => const [];
}

@immutable
class TocNode {

  const TocNode({
    required this.title,
    required this.level,
    required this.chapterIndex,
    required this.targetBlockId,
    this.children = const [],
  });

  factory TocNode.fromJson(Map<String, dynamic> json) => TocNode(
        title: json['title'] as String,
        level: (json['level'] as num).toInt(),
        chapterIndex: (json['chapter_index'] as num).toInt(),
        targetBlockId: (json['target_block_id'] as num).toInt(),
        children: (json['children'] as List<dynamic>? ?? const [])
            .map((e) => TocNode.fromJson(e as Map<String, dynamic>))
            .toList(growable: false),
      );
  final String title;
  final int level;
  final int chapterIndex;
  final int targetBlockId;
  final List<TocNode> children;
}

@immutable
class ChapterMeta {

  const ChapterMeta({
    required this.chapterIndex,
    required this.title,
    required this.wordCount,
    required this.startSourcePage,
    required this.fileName,
  });

  factory ChapterMeta.fromJson(Map<String, dynamic> json) => ChapterMeta(
        chapterIndex: (json['chapter_index'] as num).toInt(),
        title: json['title'] as String,
        wordCount: (json['word_count'] as num).toInt(),
        startSourcePage: (json['start_source_page'] as num).toInt(),
        fileName: json['file_name'] as String,
      );
  final int chapterIndex;
  final String title;
  final int wordCount;
  final int startSourcePage;
  final String fileName;
}

enum SplitStrategyUsed {
  tier1PdfOutline,
  tier2TypographicHeadings,
  tier3MonolithicChunks;

  static SplitStrategyUsed fromWire(String wire) => switch (wire) {
        'tier1_pdf_outline' => SplitStrategyUsed.tier1PdfOutline,
        'tier2_typographic_headings' =>
          SplitStrategyUsed.tier2TypographicHeadings,
        _ => SplitStrategyUsed.tier3MonolithicChunks,
      };
}

bool isRtlLanguageCode(String language) {
  final primary = language.trim().toLowerCase().split(RegExp('[-_]')).first;
  return switch (primary) {
    'ar' ||
    'fa' ||
    'ur' ||
    'he' ||
    'iw' ||
    'ps' ||
    'sd' ||
    'ug' ||
    'yi' ||
    'ks' ||
    'dv' ||
    'syr' ||
    'ckb' =>
      true,
    _ => false,
  };
}

enum BookSourceFormat {
  pdf,
  epub,
  docx,
  doc,
  txt,
  mobi;

  static BookSourceFormat fromWire(String wire) =>
      switch (wire.trim().toLowerCase()) {
        'epub' => BookSourceFormat.epub,
        'docx' => BookSourceFormat.docx,
        'doc' => BookSourceFormat.doc,
        'txt' || 'text' => BookSourceFormat.txt,
        'mobi' || 'prc' || 'azw' => BookSourceFormat.mobi,
        _ => BookSourceFormat.pdf,
      };
}

@immutable
class BookManifest {

  const BookManifest({
    required this.schemaVersion,
    required this.bookId,
    required this.title,
    this.author,
    required this.language,
    this.isRtl = false,
    this.sourceFormat = BookSourceFormat.pdf,
    required this.totalSourcePages,
    required this.totalWords,
    required this.strategyUsed,
    required this.reflowConfig,
    required this.toc,
    required this.chapters,
  });

  factory BookManifest.fromJsonString(String rawJson) =>
      BookManifest.fromJson(jsonDecode(rawJson) as Map<String, dynamic>);

  factory BookManifest.fromJson(Map<String, dynamic> json) {
    final lang = json['language'] as String? ?? 'en';
    return BookManifest(
      schemaVersion: (json['schema_version'] as num).toInt(),
      bookId: json['book_id'] as String,
      title: json['title'] as String,
      author: json['author'] as String?,
      language: lang,
      isRtl: json['is_rtl'] as bool? ?? isRtlLanguageCode(lang),
      sourceFormat:
          BookSourceFormat.fromWire(json['source_format'] as String? ?? 'pdf'),
      totalSourcePages: (json['total_source_pages'] as num).toInt(),
      totalWords: (json['total_words'] as num).toInt(),
      strategyUsed:
          SplitStrategyUsed.fromWire(json['strategy_used'] as String? ?? ''),
      reflowConfig: ReflowConfigDto.fromJson(
        json['reflow_config'] as Map<String, dynamic>? ?? const {},
      ),
      toc: (json['toc'] as List<dynamic>? ?? const [])
          .map((e) => TocNode.fromJson(e as Map<String, dynamic>))
          .toList(growable: false),
      chapters: (json['chapters'] as List<dynamic>? ?? const [])
          .map((e) => ChapterMeta.fromJson(e as Map<String, dynamic>))
          .toList(growable: false),
    );
  }
  final int schemaVersion;
  final String bookId;
  final String title;
  final String? author;
  final String language;
  final bool isRtl;
  final BookSourceFormat sourceFormat;
  final int totalSourcePages;
  final int totalWords;
  final SplitStrategyUsed strategyUsed;
  final ReflowConfigDto reflowConfig;
  final List<TocNode> toc;
  final List<ChapterMeta> chapters;

  bool resolveIsRtl(ReadingDirectionMode mode) => switch (mode) {
        ReadingDirectionMode.auto => isRtl,
        ReadingDirectionMode.ltr => false,
        ReadingDirectionMode.rtl => true,
      };
}

@immutable
class ChapterDoc {

  const ChapterDoc({
    required this.chapterIndex,
    required this.title,
    required this.wordCount,
    required this.blocks,
    this.footnotes = const {},
  });

  factory ChapterDoc.fromJsonString(String rawJson) =>
      ChapterDoc.fromJson(jsonDecode(rawJson) as Map<String, dynamic>);

  factory ChapterDoc.fromJson(Map<String, dynamic> json) {
    final rawFootnotes = json['footnotes'] as Map<String, dynamic>? ?? const {};
    return ChapterDoc(
      chapterIndex: (json['chapter_index'] as num).toInt(),
      title: json['title'] as String,
      wordCount: (json['word_count'] as num).toInt(),
      blocks: (json['blocks'] as List<dynamic>? ?? const [])
          .map((e) => SemanticBlock.fromJson(e as Map<String, dynamic>))
          .toList(growable: false),
      footnotes: rawFootnotes.map(
        (key, value) => MapEntry(
          key,
          FootnotePayloadDto.fromJson(value as Map<String, dynamic>),
        ),
      ),
    );
  }
  final int chapterIndex;
  final String title;
  final int wordCount;
  final List<SemanticBlock> blocks;
  final Map<String, FootnotePayloadDto> footnotes;

  static final Expando<Map<int, SemanticBlock>> _blockIndexCache =
      Expando<Map<int, SemanticBlock>>();

  SemanticBlock? blockById(int id) {
    var index = _blockIndexCache[this];
    if (index == null) {
      index = {for (final b in blocks) b.id: b};
      _blockIndexCache[this] = index;
    }
    return index[id];
  }
}

@immutable
class ReadingAnchor implements Comparable<ReadingAnchor> {

  const ReadingAnchor({
    required this.chapterIndex,
    required this.blockId,
    this.utf16Offset = 0,
  });
  final int chapterIndex;
  final int blockId;
  final int utf16Offset;

  @override
  int compareTo(ReadingAnchor other) {
    final chapterCmp = chapterIndex.compareTo(other.chapterIndex);
    if (chapterCmp != 0) return chapterCmp;
    final blockCmp = blockId.compareTo(other.blockId);
    if (blockCmp != 0) return blockCmp;
    return utf16Offset.compareTo(other.utf16Offset);
  }

  int compareWithinChapter(ReadingAnchor other) {
    final blockCmp = blockId.compareTo(other.blockId);
    if (blockCmp != 0) return blockCmp;
    return utf16Offset.compareTo(other.utf16Offset);
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ReadingAnchor &&
          chapterIndex == other.chapterIndex &&
          blockId == other.blockId &&
          utf16Offset == other.utf16Offset;

  @override
  int get hashCode => Object.hash(chapterIndex, blockId, utf16Offset);

  @override
  String toString() =>
      'ReadingAnchor(ch=$chapterIndex, block=$blockId, off=$utf16Offset)';
}

@immutable
class LayoutSignature {

  const LayoutSignature({
    required this.viewportWidth,
    required this.viewportHeight,
    required this.fontFamily,
    required this.fontSize,
    required this.lineHeight,
    required this.paragraphSpacing,
    required this.horizontalMargin,
    required this.textAlign,
    required this.hyphenationEnabled,
  });

  factory LayoutSignature.fromSettings({
    required TypographySettings settings,
    required double viewportWidth,
    required double viewportHeight,
  }) =>
      LayoutSignature(
        viewportWidth: viewportWidth,
        viewportHeight: viewportHeight,
        fontFamily: settings.fontFamily,
        fontSize: settings.fontSize,
        lineHeight: settings.lineHeight,
        paragraphSpacing: settings.paragraphSpacing,
        horizontalMargin: settings.horizontalMargin,
        textAlign: settings.textAlign,
        hyphenationEnabled: settings.hyphenationEnabled,
      );
  final double viewportWidth;
  final double viewportHeight;
  final String fontFamily;
  final double fontSize;
  final double lineHeight;
  final double paragraphSpacing;
  final double horizontalMargin;
  final TextAlign textAlign;
  final bool hyphenationEnabled;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is LayoutSignature &&
          viewportWidth == other.viewportWidth &&
          viewportHeight == other.viewportHeight &&
          fontFamily == other.fontFamily &&
          fontSize == other.fontSize &&
          lineHeight == other.lineHeight &&
          paragraphSpacing == other.paragraphSpacing &&
          horizontalMargin == other.horizontalMargin &&
          textAlign == other.textAlign &&
          hyphenationEnabled == other.hyphenationEnabled;

  @override
  int get hashCode => Object.hash(
        viewportWidth,
        viewportHeight,
        fontFamily,
        fontSize,
        lineHeight,
        paragraphSpacing,
        horizontalMargin,
        textAlign,
        hyphenationEnabled,
      );
}

@immutable
sealed class PageElement {
  const PageElement();
  int get blockId;
  double get yOffset;
  double get height;
  double get insetLeft;
}

final class TextBlockSlice extends PageElement {

  const TextBlockSlice({
    required this.blockId,
    required this.yOffset,
    required this.height,
    required this.clipTop,
    required this.clipBottom,
    required this.insetLeft,
    required this.startUtf16,
    required this.endUtf16,
    required this.lineCount,
  });
  @override
  final int blockId;
  @override
  final double yOffset;
  @override
  final double height;
  @override
  final double insetLeft;
  final double clipTop;
  final double clipBottom;
  final int startUtf16;
  final int endUtf16;
  final int lineCount;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TextBlockSlice &&
          blockId == other.blockId &&
          yOffset == other.yOffset &&
          height == other.height &&
          clipTop == other.clipTop &&
          clipBottom == other.clipBottom &&
          insetLeft == other.insetLeft &&
          startUtf16 == other.startUtf16 &&
          endUtf16 == other.endUtf16 &&
          lineCount == other.lineCount;

  @override
  int get hashCode => Object.hash(
        blockId,
        yOffset,
        height,
        clipTop,
        clipBottom,
        insetLeft,
        startUtf16,
        endUtf16,
        lineCount,
      );
}

final class VisualBlockSlice extends PageElement {

  const VisualBlockSlice({
    required this.blockId,
    required this.yOffset,
    required this.height,
    required this.insetLeft,
    required this.block,
  });
  @override
  final int blockId;
  @override
  final double yOffset;
  @override
  final double height;
  @override
  final double insetLeft;
  final SemanticBlock block;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is VisualBlockSlice &&
          blockId == other.blockId &&
          yOffset == other.yOffset &&
          height == other.height &&
          insetLeft == other.insetLeft &&
          block == other.block;

  @override
  int get hashCode => Object.hash(blockId, yOffset, height, insetLeft, block);
}

@immutable
class PageSlice {

  const PageSlice({
    required this.pageIndex,
    required this.chapterIndex,
    required this.elements,
    required this.firstAnchor,
    required this.lastAnchor,
  });
  final int pageIndex;
  final int chapterIndex;
  final List<PageElement> elements;
  final ReadingAnchor firstAnchor;
  final ReadingAnchor lastAnchor;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PageSlice &&
          pageIndex == other.pageIndex &&
          chapterIndex == other.chapterIndex &&
          firstAnchor == other.firstAnchor &&
          lastAnchor == other.lastAnchor &&
          listEquals(elements, other.elements);

  @override
  int get hashCode => Object.hash(
        pageIndex,
        chapterIndex,
        firstAnchor,
        lastAnchor,
        Object.hashAll(elements),
      );
}

@immutable
class HighlightRange {

  const HighlightRange({
    required this.annotationId,
    required this.blockId,
    required this.startUtf16,
    required this.endUtf16,
    required this.color,
  });
  final String annotationId;
  final int blockId;
  final int startUtf16;
  final int endUtf16;
  final Color color;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is HighlightRange &&
          annotationId == other.annotationId &&
          blockId == other.blockId &&
          startUtf16 == other.startUtf16 &&
          endUtf16 == other.endUtf16 &&
          color == other.color;

  @override
  int get hashCode =>
      Object.hash(annotationId, blockId, startUtf16, endUtf16, color);
}

/// Resolves a book-supplied CSS color while ensuring legibility against the
/// active reader theme background (preserving saturated hues like red titles).
Color resolveBookTextColor(int? argb, KadambariThemePalette palette) {
  if (argb == null) return palette.foreground;
  final raw = Color(argb | 0xFF000000);
  final bg = palette.background;
  final bgLum = bg.computeLuminance();
  final fgLum = raw.computeLuminance();
  final contrast = (bgLum > fgLum)
      ? (bgLum + 0.05) / (fgLum + 0.05)
      : (fgLum + 0.05) / (bgLum + 0.05);
  if (contrast >= 3.2) return raw;

  final hsl = HSLColor.fromColor(raw);
  // Neutral dark ink on dark theme (or white ink on light theme) -> use theme foreground.
  if (hsl.saturation < 0.18) return palette.foreground;

  // Saturated color (e.g. dark red chapter title on OLED black): keep hue & lift/darken lightness.
  final isDarkBg = bgLum < 0.25;
  var light = hsl.lightness;
  for (var step = 0; step < 12; step++) {
    light = isDarkBg ? (light + 0.06).clamp(0.0, 0.85) : (light - 0.06).clamp(0.15, 1.0);
    final candidate = hsl.withLightness(light).toColor();
    final cLum = candidate.computeLuminance();
    final cContrast = (bgLum > cLum)
        ? (bgLum + 0.05) / (cLum + 0.05)
        : (cLum + 0.05) / (bgLum + 0.05);
    if (cContrast >= 3.8) return candidate;
  }
  return palette.foreground;
}

/// Builds a styled [TextSpan] whose UTF-16 code unit offsets align 1:1 with the
/// source block text emitted by Rust (`InlineSpan.start` / `InlineSpan.end`),
/// or with [displayMap] when soft-hyphenation / leading indent is applied.
TextSpan buildBlockTextSpan(
  SemanticBlock block,
  TypographySettings settings, {
  DisplayTextMap displayMap = DisplayTextMap.identity,
}) {
  final palette = settings.palette;
  switch (block) {
    case HeadingBlock(:final level, :final text, :final style):
      final levelScale = switch (level) {
        <= 1 => 1.45,
        2 => 1.25,
        3 => 1.12,
        _ => 1.05,
      };
      final scale = style?.fontScale != null
          ? style!.fontScale!.clamp(0.85, 2.3)
          : levelScale;
      final weight = (style?.bold == false) ? FontWeight.w400 : FontWeight.w700;
      final fontStyle = (style?.italic ?? false) ? FontStyle.italic : FontStyle.normal;
      final displayText = displayMap.hasHyphens ? displayMap.displayText : text;
      return TextSpan(
        text: displayText,
        style: TextStyle(
          fontFamily: settings.fontFamily,
          fontFamilyFallback: kIndicAndRtlFontFallbacks,
          fontSize: settings.fontSize * scale,
          fontWeight: weight,
          fontStyle: fontStyle,
          height: (settings.lineHeight * 0.90).clamp(1.15, 1.8),
          color: resolveBookTextColor(style?.colorArgb, palette),
        ),
      );

    case ParagraphBlock(:final text, :final spans, :final style):
      final scale = (style?.fontScale ?? 1.0).clamp(0.75, 2.3);
      final base = TextStyle(
        fontFamily: settings.fontFamily,
        fontFamilyFallback: kIndicAndRtlFontFallbacks,
        fontSize: settings.fontSize * scale,
        fontWeight: (style?.bold ?? false) ? FontWeight.w700 : FontWeight.w400,
        fontStyle: (style?.italic ?? false) ? FontStyle.italic : FontStyle.normal,
        height: scale >= 1.25 ? (settings.lineHeight * 0.88).clamp(1.15, 1.75) : settings.lineHeight,
        color: resolveBookTextColor(style?.colorArgb, palette),
      );
      return _buildRichTextSpan(text, spans, base, palette, displayMap: displayMap);

    case BlockquoteBlock(:final text, :final spans, :final style):
      final scale = (style?.fontScale ?? 0.94).clamp(0.75, 2.0);
      final base = TextStyle(
        fontFamily: settings.fontFamily,
        fontFamilyFallback: kIndicAndRtlFontFallbacks,
        fontSize: settings.fontSize * scale,
        fontWeight: (style?.bold ?? false) ? FontWeight.w700 : FontWeight.w400,
        height: settings.lineHeight,
        fontStyle: style?.italic == false ? FontStyle.normal : FontStyle.italic,
        color: style?.colorArgb != null
            ? resolveBookTextColor(style!.colorArgb, palette)
            : palette.mutedForeground,
      );
      return _buildRichTextSpan(text, spans, base, palette, displayMap: displayMap);

    case CodeBlock(:final text):
      return TextSpan(
        text: text,
        style: TextStyle(
          fontFamily: 'JetBrainsMono',
          fontFamilyFallback: kIndicAndRtlFontFallbacks,
          fontSize: settings.fontSize * 0.86,
          height: 1.40,
          color: palette.foreground,
        ),
      );

    case HybridFigureBlock(:final caption):
      return TextSpan(
        text: caption ?? '',
        style: TextStyle(
          fontFamily: 'Inter',
          fontFamilyFallback: kIndicAndRtlFontFallbacks,
          fontSize: (settings.fontSize * 0.82).clamp(11.0, 18.0),
          height: 1.35,
          color: palette.mutedForeground,
        ),
      );

    case SceneBreakBlock(:final glyph):
      return TextSpan(
        text: glyph ?? '*  *  *',
        style: TextStyle(
          fontFamily: settings.fontFamily,
          fontFamilyFallback: kIndicAndRtlFontFallbacks,
          fontSize: settings.fontSize,
          height: 1.4,
          letterSpacing: 3.0,
          color: palette.mutedForeground,
        ),
      );
  }
}

TextSpan _buildRichTextSpan(
  String rawText,
  List<InlineSpanDto> spans,
  TextStyle baseStyle,
  KadambariThemePalette palette, {
  DisplayTextMap displayMap = DisplayTextMap.identity,
}) {
  final text = displayMap.hasHyphens ? displayMap.displayText : rawText;
  final hasIndent = displayMap.leadingShift > 0;

  if (spans.isEmpty || rawText.isEmpty) {
    if (!hasIndent) {
      return TextSpan(text: text, style: baseStyle);
    }
    return TextSpan(
      style: baseStyle,
      children: [
        const WidgetSpan(
          alignment: PlaceholderAlignment.baseline,
          baseline: TextBaseline.alphabetic,
          child: SizedBox.shrink(),
        ),
        TextSpan(text: text),
      ],
    );
  }

  var alreadySorted = true;
  for (var i = 1; i < spans.length; i++) {
    if (spans[i].start < spans[i - 1].start) {
      alreadySorted = false;
      break;
    }
  }
  final sorted = alreadySorted
      ? spans
      : (List<InlineSpanDto>.from(spans)
        ..sort((a, b) => a.start.compareTo(b.start)));
  final children = <InlineSpan>[];
  if (hasIndent) {
    children.add(
      const WidgetSpan(
        alignment: PlaceholderAlignment.baseline,
        baseline: TextBaseline.alphabetic,
        child: SizedBox.shrink(),
      ),
    );
  }
  var cursor = 0;

  for (final span in sorted) {
    final rawStart = span.start.clamp(cursor, rawText.length);
    final rawEnd = span.end.clamp(rawStart, rawText.length);
    final dCursor = displayMap.toDisplay(cursor) - displayMap.leadingShift;
    final dStart = displayMap.toDisplay(rawStart) - displayMap.leadingShift;
    final dEnd = displayMap.toDisplay(rawEnd) - displayMap.leadingShift;
    if (rawStart > cursor && dStart > dCursor) {
      children.add(TextSpan(text: text.substring(dCursor, dStart)));
    }
    if (rawEnd > rawStart && dEnd > dStart) {
      children.add(
        TextSpan(
          text: text.substring(dStart, dEnd),
          style: _styleForSpan(span.style, baseStyle, palette),
        ),
      );
    }
    cursor = rawEnd;
  }

  if (cursor < rawText.length) {
    final dCursor = displayMap.toDisplay(cursor) - displayMap.leadingShift;
    children.add(TextSpan(text: text.substring(dCursor)));
  }

  return TextSpan(style: baseStyle, children: children);
}

TextStyle _styleForSpan(
  InlineSpanStyle style,
  TextStyle base,
  KadambariThemePalette palette,
) {
  final fontSize = base.fontSize ?? 18.0;
  return switch (style) {
    NormalSpanStyle() => base,
    ItalicSpanStyle() => base.copyWith(fontStyle: FontStyle.italic),
    BoldSpanStyle() => base.copyWith(fontWeight: FontWeight.w700),
    BoldItalicSpanStyle() => base.copyWith(
        fontWeight: FontWeight.w700,
        fontStyle: FontStyle.italic,
      ),
    MonospaceSpanStyle() => base.copyWith(
        fontFamily: 'JetBrainsMono',
        fontSize: fontSize * 0.90,
      ),
    SuperscriptSpanStyle() => base.copyWith(
        fontSize: fontSize * 0.72,
        fontFeatures: const [FontFeature.superscripts()],
      ),
    FootnoteRefSpanStyle() => base.copyWith(
        fontSize: fontSize * 0.76,
        fontWeight: FontWeight.w600,
        color: palette.accent,
        backgroundColor: palette.footnotePill,
        fontFeatures: const [FontFeature.superscripts()],
      ),
  };
}
