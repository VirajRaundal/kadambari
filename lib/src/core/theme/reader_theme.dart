import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

enum KadambariThemeId { paper, sepia, dark, oled, custom }

enum ReadingDirectionMode { auto, ltr, rtl }

const List<String> kIndicAndRtlFontFallbacks = <String>[
  'Noto Sans Devanagari',
  'Noto Serif Devanagari',
  'Noto Sans Bengali',
  'Noto Sans Gujarati',
  'Noto Sans Gurmukhi',
  'Noto Sans Kannada',
  'Noto Sans Malayalam',
  'Noto Sans Oriya',
  'Noto Sans Tamil',
  'Noto Sans Telugu',
  'Noto Sans Sinhala',
  'Noto Sans Meetei Mayek',
  'Noto Sans Ol Chiki',
  'Noto Naskh Arabic',
  'Noto Sans Arabic',
  'Noto Sans Hebrew',
  'Noto Sans',
];

enum PageTurnMode { slide, curl, instant, scroll }

/// Shared RGBA color inversion filter used across dark-mode figure cards,
/// X-Ray Source Peek, and Reflow Studio PDF previews.
const ColorFilter kNightInvertColorFilter = ColorFilter.matrix(<double>[
  -1, 0, 0, 0, 255, //
  0, -1, 0, 0, 255, //
  0, 0, -1, 0, 255, //
  0, 0, 0, 1, 0, //
]);

@immutable
class KadambariFontOption {

  const KadambariFontOption({required this.family, required this.label});
  final String family;
  final String label;
}

const List<KadambariFontOption> kKadambariFonts = [
  KadambariFontOption(family: 'Literata', label: 'Literata'),
  KadambariFontOption(family: 'Bitter', label: 'Bitter'),
  KadambariFontOption(family: 'NotoSerif', label: 'Noto Serif'),
  KadambariFontOption(family: 'Lora', label: 'Lora'),
  KadambariFontOption(family: 'CrimsonPro', label: 'Crimson Pro'),
  KadambariFontOption(family: 'EBGaramond', label: 'EB Garamond'),
  KadambariFontOption(family: 'Inter', label: 'Inter'),
  KadambariFontOption(family: 'AtkinsonHyperlegible', label: 'Atkinson'),
  KadambariFontOption(family: 'OpenDyslexic', label: 'OpenDyslexic'),
  KadambariFontOption(family: 'JetBrainsMono', label: 'Mono'),
];

enum KadambariThemePreset {
  crispPaper(
    'Paper White',
    Color(0xFFFAF9F6),
    Color(0xFF1C1B18),
    Color(0xFFB45309),
  ),
  pureWhite(
    'Pure White',
    Color(0xFFFFFFFF),
    Color(0xFF111318),
    Color(0xFF2563EB),
  ),
  softCream(
    'Warm Cream',
    Color(0xFFFBF5E8),
    Color(0xFF2E261C),
    Color(0xFFB45309),
  ),
  classicSepia(
    'Classic Sepia',
    Color(0xFFF4ECD8),
    Color(0xFF33291E),
    Color(0xFF9A3412),
  ),
  mintPaper(
    'Soft Mint',
    Color(0xFFEEF4EF),
    Color(0xFF1D2B22),
    Color(0xFF0F766E),
  ),
  warmSlate(
    'Warm Slate',
    Color(0xFF1A1B1E),
    Color(0xFFDADCE0),
    Color(0xFFF59E0B),
  ),
  defaultDark(
    'Default Dark',
    Color(0xFF070708),
    Color(0xFFFFFFFF),
    Color(0xFF2F71E3),
  ),
  nordicNight(
    'Nordic Night',
    Color(0xFF0F1419),
    Color(0xFFE6EDF3),
    Color(0xFF38BDF8),
  ),
  rosePine(
    'Rosé Pine',
    Color(0xFF191724),
    Color(0xFFE0DEF4),
    Color(0xFFEB6F92),
  ),
  pureOled(
    'Pure OLED',
    Color(0xFF000000),
    Color(0xFFCFCFCF),
    Color(0xFFF59E0B),
  ),
  cobaltOled(
    'Cobalt OLED',
    Color(0xFF000000),
    Color(0xFFF3F4F6),
    Color(0xFF3B82F6),
  ),
  custom(
    'Custom',
    Color(0xFF070708),
    Color(0xFFFFFFFF),
    Color(0xFF2F71E3),
  );

  const KadambariThemePreset(
    this.label,
    this.background,
    this.foreground,
    this.accent,
  );

  final String label;
  final Color background;
  final Color foreground;
  final Color accent;
}

@immutable
class CustomThemeConfig {

  const CustomThemeConfig({
    this.preset = KadambariThemePreset.defaultDark,
    this.background = const Color(0xFF070708),
    this.foreground = const Color(0xFFFFFFFF),
    this.accent = const Color(0xFF2F71E3),
  });

  factory CustomThemeConfig.fromPreset(KadambariThemePreset preset) => CustomThemeConfig(
      preset: preset,
      background: preset.background,
      foreground: preset.foreground,
      accent: preset.accent,
    );

  factory CustomThemeConfig.fromJson(Map<String, dynamic> json) {
    final presetName = json['preset'] as String?;
    final preset = KadambariThemePreset.values.firstWhere(
      (e) => e.name == presetName,
      orElse: () => KadambariThemePreset.defaultDark,
    );
    final bg = json['background'] is int
        ? Color(json['background'] as int)
        : preset.background;
    final fg = json['foreground'] is int
        ? Color(json['foreground'] as int)
        : preset.foreground;
    final ac =
        json['accent'] is int ? Color(json['accent'] as int) : preset.accent;
    return CustomThemeConfig(
      preset: preset,
      background: bg,
      foreground: fg,
      accent: ac,
    );
  }
  final KadambariThemePreset preset;
  final Color background;
  final Color foreground;
  final Color accent;

  static const defaultConfig = CustomThemeConfig();

  CustomThemeConfig withCustomColors({
    Color? background,
    Color? foreground,
    Color? accent,
  }) {
    final bg = background ?? this.background;
    final fg = foreground ?? this.foreground;
    final ac = accent ?? this.accent;
    for (final pItem in KadambariThemePreset.values) {
      if (pItem == KadambariThemePreset.custom) continue;
      if (pItem.background.toARGB32() == bg.toARGB32() &&
          pItem.foreground.toARGB32() == fg.toARGB32() &&
          pItem.accent.toARGB32() == ac.toARGB32()) {
        return CustomThemeConfig(
          preset: pItem,
          background: bg,
          foreground: fg,
          accent: ac,
        );
      }
    }
    return CustomThemeConfig(
      preset: KadambariThemePreset.custom,
      background: bg,
      foreground: fg,
      accent: ac,
    );
  }

  static String formatHex(Color color) {
    final rgb = color.toARGB32() & 0x00FFFFFF;
    return '#${rgb.toRadixString(16).padLeft(6, '0').toUpperCase()}';
  }

  static Color? tryParseHex(String raw) {
    var clean = raw.trim().replaceFirst('#', '');
    if (clean.length == 3) {
      clean = clean.split('').map((c) => '$c$c').join();
    }
    if (clean.length != 6) return null;
    final parsed = int.tryParse(clean, radix: 16);
    if (parsed == null) return null;
    return Color(0xFF000000 | parsed);
  }

  Map<String, dynamic> toJson() => {
        'preset': preset.name,
        'background': background.toARGB32(),
        'foreground': foreground.toARGB32(),
        'accent': accent.toARGB32(),
      };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is CustomThemeConfig &&
          preset == other.preset &&
          background.toARGB32() == other.background.toARGB32() &&
          foreground.toARGB32() == other.foreground.toARGB32() &&
          accent.toARGB32() == other.accent.toARGB32();

  @override
  int get hashCode => Object.hash(
        preset,
        background.toARGB32(),
        foreground.toARGB32(),
        accent.toARGB32(),
      );
}

@immutable
class KadambariThemePalette {

  const KadambariThemePalette({
    required this.id,
    required this.label,
    required this.background,
    required this.foreground,
    required this.mutedForeground,
    required this.hudSurface,
    required this.accent,
    required this.footnotePill,
    required this.brightness,
  });
  final KadambariThemeId id;
  final String label;
  final Color background;
  final Color foreground;
  final Color mutedForeground;
  final Color hudSurface;
  final Color accent;
  final Color footnotePill;
  final Brightness brightness;

  bool get isDark => brightness == Brightness.dark;

  static const paper = KadambariThemePalette(
    id: KadambariThemeId.paper,
    label: 'Paper',
    background: Color(0xFFFAF9F6),
    foreground: Color(0xFF1C1B18),
    mutedForeground: Color(0xFF6B675E),
    hudSurface: Color(0xF2F3F0EA),
    accent: Color(0xFFB45309),
    footnotePill: Color(0xFFE7E2D8),
    brightness: Brightness.light,
  );

  static const sepia = KadambariThemePalette(
    id: KadambariThemeId.sepia,
    label: 'Sepia',
    background: Color(0xFFF4ECD8),
    foreground: Color(0xFF33291E),
    mutedForeground: Color(0xFF7A6A56),
    hudSurface: Color(0xF2EAE0C8),
    accent: Color(0xFF9A3412),
    footnotePill: Color(0xFFE2D5BA),
    brightness: Brightness.light,
  );

  static const dark = KadambariThemePalette(
    id: KadambariThemeId.dark,
    label: 'Dark',
    background: Color(0xFF1A1B1E),
    foreground: Color(0xFFDADCE0),
    mutedForeground: Color(0xFF8E929B),
    hudSurface: Color(0xF225272C),
    accent: Color(0xFFF59E0B),
    footnotePill: Color(0xFF2E3138),
    brightness: Brightness.dark,
  );

  static const oled = KadambariThemePalette(
    id: KadambariThemeId.oled,
    label: 'OLED',
    background: Color(0xFF000000),
    foreground: Color(0xFFCFCFCF),
    mutedForeground: Color(0xFF787878),
    hudSurface: Color(0xF2121214),
    accent: Color(0xFFF59E0B),
    footnotePill: Color(0xFF1E1E22),
    brightness: Brightness.dark,
  );

  static KadambariThemePalette fromCustomConfig(CustomThemeConfig config) {
    final bg = config.background;
    final fg = config.foreground;
    final isDark = bg.computeLuminance() < 0.35;
    final surfaceTarget =
        isDark ? const Color(0xFF20232B) : const Color(0xFFEAE8E1);
    final hudSurface = Color.lerp(
      bg,
      surfaceTarget,
      isDark
          ? (bg.computeLuminance() < 0.02 ? 0.38 : 0.28)
          : (bg.computeLuminance() > 0.92 ? 0.35 : 0.22),
    )!
        .withValues(alpha: 0.95);
    return KadambariThemePalette(
      id: KadambariThemeId.custom,
      label: 'Custom',
      background: bg,
      foreground: fg,
      mutedForeground: Color.lerp(fg, bg, 0.38)!,
      hudSurface: hudSurface,
      accent: config.accent,
      footnotePill: Color.lerp(bg, fg, 0.12)!,
      brightness: isDark ? Brightness.dark : Brightness.light,
    );
  }

  static KadambariThemePalette fromId(
    KadambariThemeId id, {
    CustomThemeConfig customTheme = CustomThemeConfig.defaultConfig,
  }) =>
      switch (id) {
        KadambariThemeId.paper => paper,
        KadambariThemeId.sepia => sepia,
        KadambariThemeId.dark => dark,
        KadambariThemeId.oled => oled,
        KadambariThemeId.custom => fromCustomConfig(customTheme),
      };
}

@immutable
class TypographySettings {

  const TypographySettings({
    this.themeId = KadambariThemeId.sepia,
    this.customTheme = CustomThemeConfig.defaultConfig,
    this.fontFamily = 'Literata',
    this.fontSize = 18.0,
    this.lineHeight = 1.50,
    this.paragraphSpacing = 12.0,
    this.horizontalMargin = 22.0,
    this.textAlign = TextAlign.justify,
    this.hyphenationEnabled = true,
    this.turnMode = PageTurnMode.slide,
    this.directionMode = ReadingDirectionMode.auto,
  });

  factory TypographySettings.fromJson(Map<String, dynamic> json) {
    final themeName = json['theme_id'] as String?;
    final themeId = KadambariThemeId.values.firstWhere(
      (e) => e.name == themeName,
      orElse: () => KadambariThemeId.sepia,
    );
    final alignName = json['text_align'] as String?;
    final align = alignName == TextAlign.left.name
        ? TextAlign.left
        : TextAlign.justify;
    final turnName = json['turn_mode'] as String?;
    final turnMode = PageTurnMode.values.firstWhere(
      (e) => e.name == turnName,
      orElse: () => PageTurnMode.slide,
    );
    final dirName = json['direction_mode'] as String?;
    final directionMode = ReadingDirectionMode.values.firstWhere(
      (e) => e.name == dirName,
      orElse: () => ReadingDirectionMode.auto,
    );
    final rawCustom = json['custom_theme'] ?? json['dark_theme'];
    return TypographySettings(
      themeId: themeId,
      customTheme: rawCustom is Map<String, dynamic>
          ? CustomThemeConfig.fromJson(rawCustom)
          : CustomThemeConfig.defaultConfig,
      fontFamily: json['font_family'] as String? ?? 'Literata',
      fontSize: (json['font_size'] as num? ?? 18.0).toDouble().clamp(12.0, 34.0),
      lineHeight:
          (json['line_height'] as num? ?? 1.50).toDouble().clamp(1.15, 2.05),
      paragraphSpacing:
          (json['paragraph_spacing'] as num? ?? 12.0).toDouble().clamp(4.0, 32.0),
      horizontalMargin:
          (json['horizontal_margin'] as num? ?? 22.0).toDouble().clamp(12.0, 44.0),
      textAlign: align,
      hyphenationEnabled: json['hyphenation_enabled'] as bool? ?? true,
      turnMode: turnMode,
      directionMode: directionMode,
    );
  }
  final KadambariThemeId themeId;
  final CustomThemeConfig customTheme;
  final String fontFamily;
  final double fontSize;
  final double lineHeight;
  final double paragraphSpacing;
  final double horizontalMargin;
  final TextAlign textAlign;
  final bool hyphenationEnabled;
  final PageTurnMode turnMode;
  final ReadingDirectionMode directionMode;

  KadambariThemePalette get palette =>
      KadambariThemePalette.fromId(themeId, customTheme: customTheme);

  int get paletteSignature => Object.hash(
        themeId,
        palette.background.toARGB32(),
        palette.foreground.toARGB32(),
        palette.accent.toARGB32(),
      );

  TypographySettings copyWith({
    KadambariThemeId? themeId,
    CustomThemeConfig? customTheme,
    String? fontFamily,
    double? fontSize,
    double? lineHeight,
    double? paragraphSpacing,
    double? horizontalMargin,
    TextAlign? textAlign,
    bool? hyphenationEnabled,
    PageTurnMode? turnMode,
    ReadingDirectionMode? directionMode,
  }) => TypographySettings(
      themeId: themeId ?? this.themeId,
      customTheme: customTheme ?? this.customTheme,
      fontFamily: fontFamily ?? this.fontFamily,
      fontSize: fontSize ?? this.fontSize,
      lineHeight: lineHeight ?? this.lineHeight,
      paragraphSpacing: paragraphSpacing ?? this.paragraphSpacing,
      horizontalMargin: horizontalMargin ?? this.horizontalMargin,
      textAlign: textAlign ?? this.textAlign,
      hyphenationEnabled: hyphenationEnabled ?? this.hyphenationEnabled,
      turnMode: turnMode ?? this.turnMode,
      directionMode: directionMode ?? this.directionMode,
    );

  Map<String, dynamic> toJson() => {
        'theme_id': themeId.name,
        'custom_theme': customTheme.toJson(),
        'font_family': fontFamily,
        'font_size': fontSize,
        'line_height': lineHeight,
        'paragraph_spacing': paragraphSpacing,
        'horizontal_margin': horizontalMargin,
        'text_align': textAlign.name,
        'hyphenation_enabled': hyphenationEnabled,
        'turn_mode': turnMode.name,
        'direction_mode': directionMode.name,
      };

  bool requiresRepagination(TypographySettings other) =>
      fontFamily != other.fontFamily ||
      fontSize != other.fontSize ||
      lineHeight != other.lineHeight ||
      paragraphSpacing != other.paragraphSpacing ||
      horizontalMargin != other.horizontalMargin ||
      textAlign != other.textAlign ||
      hyphenationEnabled != other.hyphenationEnabled ||
      directionMode != other.directionMode;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TypographySettings &&
          themeId == other.themeId &&
          customTheme == other.customTheme &&
          fontFamily == other.fontFamily &&
          fontSize == other.fontSize &&
          lineHeight == other.lineHeight &&
          paragraphSpacing == other.paragraphSpacing &&
          horizontalMargin == other.horizontalMargin &&
          textAlign == other.textAlign &&
          hyphenationEnabled == other.hyphenationEnabled &&
          turnMode == other.turnMode &&
          directionMode == other.directionMode;

  @override
  int get hashCode => Object.hash(
        themeId,
        customTheme,
        fontFamily,
        fontSize,
        lineHeight,
        paragraphSpacing,
        horizontalMargin,
        textAlign,
        hyphenationEnabled,
        turnMode,
        directionMode,
      );
}

class TypographyNotifier extends Notifier<TypographySettings> {

  TypographyNotifier([this._initial = const TypographySettings()]);
  final TypographySettings _initial;

  @override
  TypographySettings build() => _initial;

  void update(TypographySettings next) {
    state = next;
    unawaited(_persist(next));
  }

  void setTheme(KadambariThemeId id) => update(state.copyWith(themeId: id));

  void setCustomTheme(CustomThemeConfig config) => update(
        state.copyWith(
          customTheme: config,
          themeId: KadambariThemeId.custom,
        ),
      );

  void setFontFamily(String family) => update(state.copyWith(fontFamily: family));
  void setTurnMode(PageTurnMode mode) => update(state.copyWith(turnMode: mode));
  void setTextAlign(TextAlign align) => update(state.copyWith(textAlign: align));
  void setDirectionMode(ReadingDirectionMode mode) =>
      update(state.copyWith(directionMode: mode));

  static Future<TypographySettings> loadPersistedSettings() async {
    try {
      final docsDir = await getApplicationDocumentsDirectory();
      final file = File(p.join(docsDir.path, 'kadambari_appearance.json'));
      if (!file.existsSync()) return const TypographySettings();
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map<String, dynamic>) {
        return TypographySettings.fromJson(decoded);
      }
    } on Exception catch (_) {}
    return const TypographySettings();
  }

  static Future<void> _persist(TypographySettings settings) async {
    try {
      final docsDir = await getApplicationDocumentsDirectory();
      final file = File(p.join(docsDir.path, 'kadambari_appearance.json'));
      await file.writeAsString(jsonEncode(settings.toJson()));
    } on Exception catch (_) {}
  }
}

final typographyProvider =
    NotifierProvider<TypographyNotifier, TypographySettings>(TypographyNotifier.new);
