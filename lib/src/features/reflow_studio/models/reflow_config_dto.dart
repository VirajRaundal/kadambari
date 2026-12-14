import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:vellum/src/features/reader/pagination/models.dart';

typedef ReflowCropRect = NormRectDto;

enum ReflowLayoutProfile {
  auto(
    wireValue: 'auto',
    label: 'Auto Detect',
    subtitle: 'Adaptive paragraphs & columns',
  ),
  novel(
    wireValue: 'novel',
    label: 'Novel',
    subtitle: 'Prose-first dehyphenation',
  ),
  academic(
    wireValue: 'academic_multi_column',
    label: 'Academic',
    subtitle: 'Multi-column & footnotes',
  ),
  technical(
    wireValue: 'technical_preserve_code',
    label: 'Technical',
    subtitle: 'Code indentation & diagrams',
  );

  final String wireValue;
  final String label;
  final String subtitle;

  const ReflowLayoutProfile({
    required this.wireValue,
    required this.label,
    required this.subtitle,
  });

  static ReflowLayoutProfile fromWire(String wire) => switch (wire) {
        'auto' => ReflowLayoutProfile.auto,
        'academic_multi_column' => ReflowLayoutProfile.academic,
        'technical_preserve_code' => ReflowLayoutProfile.technical,
        _ => ReflowLayoutProfile.novel,
      };
}

@immutable
class ReflowConfigDto {
  final ReflowLayoutProfile profile;
  final ReflowCropRect cropRect;
  final bool stripHeadersFooters;
  final bool dehyphenate;
  final double paragraphGapMultiplier;
  final bool extractHybridFigures;
  final bool detectFootnotes;

  const ReflowConfigDto({
    this.profile = ReflowLayoutProfile.novel,
    this.cropRect = ReflowCropRect.fullPage,
    this.stripHeadersFooters = true,
    this.dehyphenate = true,
    this.paragraphGapMultiplier = 1.30,
    this.extractHybridFigures = false,
    this.detectFootnotes = true,
  });

  factory ReflowConfigDto.fromJson(Map<String, dynamic> json) {
    if (json.isEmpty) return const ReflowConfigDto();
    return ReflowConfigDto(
      profile: ReflowLayoutProfile.fromWire(json['profile'] as String? ?? 'novel'),
      cropRect: json['crop_rect'] is Map<String, dynamic>
          ? ReflowCropRect.fromJson(json['crop_rect'] as Map<String, dynamic>)
          : ReflowCropRect.fullPage,
      stripHeadersFooters: json['strip_headers_footers'] as bool? ?? true,
      dehyphenate: json['dehyphenate'] as bool? ?? true,
      paragraphGapMultiplier:
          (json['paragraph_gap_multiplier'] as num? ?? 1.30)
              .toDouble()
              .clamp(1.10, 1.80),
      extractHybridFigures: json['extract_hybrid_figures'] as bool? ?? false,
      detectFootnotes: json['detect_footnotes'] as bool? ?? true,
    );
  }

  Map<String, dynamic> toJson() => {
        'profile': profile.wireValue,
        'crop_rect': cropRect.toJson(),
        'strip_headers_footers': stripHeadersFooters,
        'dehyphenate': dehyphenate,
        'paragraph_gap_multiplier': paragraphGapMultiplier,
        'extract_hybrid_figures': extractHybridFigures,
        'detect_footnotes': detectFootnotes,
      };

  String toRustJsonString() => jsonEncode(toJson());

  ReflowConfigDto copyWith({
    ReflowLayoutProfile? profile,
    ReflowCropRect? cropRect,
    bool? stripHeadersFooters,
    bool? dehyphenate,
    double? paragraphGapMultiplier,
    bool? extractHybridFigures,
    bool? detectFootnotes,
  }) {
    return ReflowConfigDto(
      profile: profile ?? this.profile,
      cropRect: cropRect ?? this.cropRect,
      stripHeadersFooters: stripHeadersFooters ?? this.stripHeadersFooters,
      dehyphenate: dehyphenate ?? this.dehyphenate,
      paragraphGapMultiplier:
          paragraphGapMultiplier ?? this.paragraphGapMultiplier,
      extractHybridFigures: extractHybridFigures ?? this.extractHybridFigures,
      detectFootnotes: detectFootnotes ?? this.detectFootnotes,
    );
  }

  ReflowConfigDto applyProfilePreset(ReflowLayoutProfile next) {
    return switch (next) {
      ReflowLayoutProfile.auto => copyWith(
          profile: next,
          stripHeadersFooters: true,
          dehyphenate: true,
          paragraphGapMultiplier: 1.35,
          extractHybridFigures: true,
          detectFootnotes: true,
        ),
      ReflowLayoutProfile.novel => copyWith(
          profile: next,
          stripHeadersFooters: true,
          dehyphenate: true,
          paragraphGapMultiplier: 1.30,
          extractHybridFigures: false,
          detectFootnotes: true,
        ),
      ReflowLayoutProfile.academic => copyWith(
          profile: next,
          stripHeadersFooters: true,
          dehyphenate: true,
          paragraphGapMultiplier: 1.25,
          extractHybridFigures: true,
          detectFootnotes: true,
        ),
      ReflowLayoutProfile.technical => copyWith(
          profile: next,
          stripHeadersFooters: true,
          dehyphenate: false,
          paragraphGapMultiplier: 1.45,
          extractHybridFigures: true,
          detectFootnotes: false,
        ),
    };
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ReflowConfigDto &&
          profile == other.profile &&
          cropRect == other.cropRect &&
          stripHeadersFooters == other.stripHeadersFooters &&
          dehyphenate == other.dehyphenate &&
          paragraphGapMultiplier == other.paragraphGapMultiplier &&
          extractHybridFigures == other.extractHybridFigures &&
          detectFootnotes == other.detectFootnotes;

  @override
  int get hashCode => Object.hash(
        profile,
        cropRect,
        stripHeadersFooters,
        dehyphenate,
        paragraphGapMultiplier,
        extractHybridFigures,
        detectFootnotes,
      );
}
