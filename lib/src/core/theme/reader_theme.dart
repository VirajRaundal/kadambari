import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

enum VellumThemeId { paper, sepia, dark, oled }

enum PageTurnMode { slide, instant, scroll }

enum DarkThemePreset {
  defaultDark(
    'Default Dark',
    Color(0xFF070708),
    Color(0xFFFFFFFF),
    Color(0xFF2F71E3),
  ),
  warmSlate(
    'Warm Slate',
    Color(0xFF1A1B1E),
    Color(0xFFDADCE0),
    Color(0xFFF59E0B),
  ),
  pureOled(
    'Pure OLED',
    Color(0xFF000000),
    Color(0xFFCFCFCF),
    Color(0xFFF59E0B),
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
  custom(
    'Custom',
    Color(0xFF070708),
    Color(0xFFFFFFFF),
    Color(0xFF2F71E3),
  );

  final String label;
  final Color background;
  final Color foreground;
  final Color accent;

  const DarkThemePreset(
    this.label,
    this.background,
    this.foreground,
    this.accent,
  );
}

@immutable
class DarkThemeConfig {
  final DarkThemePreset preset;
  final Color background;
  final Color foreground;
  final Color accent;

  const DarkThemeConfig({
    this.preset = DarkThemePreset.defaultDark,
    this.background = const Color(0xFF070708),
    this.foreground = const Color(0xFFFFFFFF),
    this.accent = const Color(0xFF2F71E3),
  });

  static const defaultDark = DarkThemeConfig();

  factory DarkThemeConfig.fromPreset(DarkThemePreset preset) {
    return DarkThemeConfig(
      preset: preset,
      background: preset.background,
      foreground: preset.foreground,
      accent: preset.accent,
    );
  }

  DarkThemeConfig withCustomColors({
    Color? background,
    Color? foreground,
    Color? accent,
  }) {
    final bg = background ?? this.background;
    final fg = foreground ?? this.foreground;
    final ac = accent ?? this.accent;
    for (final pItem in DarkThemePreset.values) {
      if (pItem == DarkThemePreset.custom) continue;
      if (pItem.background.toARGB32() == bg.toARGB32() &&
          pItem.foreground.toARGB32() == fg.toARGB32() &&
          pItem.accent.toARGB32() == ac.toARGB32()) {
        return DarkThemeConfig(
          preset: pItem,
          background: bg,
          foreground: fg,
          accent: ac,
        );
      }
    }
    return DarkThemeConfig(
      preset: DarkThemePreset.custom,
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

  factory DarkThemeConfig.fromJson(Map<String, dynamic> json) {
    final presetName = json['preset'] as String?;
    final preset = DarkThemePreset.values.firstWhere(
      (e) => e.name == presetName,
      orElse: () => DarkThemePreset.defaultDark,
    );
    final bg = json['background'] is int
        ? Color(json['background'] as int)
        : preset.background;
    final fg = json['foreground'] is int
        ? Color(json['foreground'] as int)
        : preset.foreground;
    final ac =
        json['accent'] is int ? Color(json['accent'] as int) : preset.accent;
    return DarkThemeConfig(
      preset: preset,
      background: bg,
      foreground: fg,
      accent: ac,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DarkThemeConfig &&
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
class VellumThemePalette {
  final VellumThemeId id;
  final String label;
  final Color background;
  final Color foreground;
  final Color mutedForeground;
  final Color hudSurface;
  final Color accent;
  final Color footnotePill;
  final Brightness brightness;

  const VellumThemePalette({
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

  bool get isDark => brightness == Brightness.dark;

  static const paper = VellumThemePalette(
    id: VellumThemeId.paper,
    label: 'Paper',
    background: Color(0xFFFAF9F6),
    foreground: Color(0xFF1C1B18),
    mutedForeground: Color(0xFF6B675E),
    hudSurface: Color(0xF2F3F0EA),
    accent: Color(0xFFB45309),
    footnotePill: Color(0xFFE7E2D8),
    brightness: Brightness.light,
  );

  static const sepia = VellumThemePalette(
    id: VellumThemeId.sepia,
    label: 'Sepia',
    background: Color(0xFFF4ECD8),
    foreground: Color(0xFF33291E),
    mutedForeground: Color(0xFF7A6A56),
    hudSurface: Color(0xF2EAE0C8),
    accent: Color(0xFF9A3412),
    footnotePill: Color(0xFFE2D5BA),
    brightness: Brightness.light,
  );

  static const dark = VellumThemePalette(
    id: VellumThemeId.dark,
    label: 'Dark',
    background: Color(0xFF070708),
    foreground: Color(0xFFFFFFFF),
    mutedForeground: Color(0xFF9CA3AF),
    hudSurface: Color(0xF2141519),
    accent: Color(0xFF2F71E3),
    footnotePill: Color(0xFF1F222A),
    brightness: Brightness.dark,
  );

  static const oled = VellumThemePalette(
    id: VellumThemeId.oled,
    label: 'OLED',
    background: Color(0xFF000000),
    foreground: Color(0xFFCFCFCF),
    mutedForeground: Color(0xFF787878),
    hudSurface: Color(0xF2121214),
    accent: Color(0xFFF59E0B),
    footnotePill: Color(0xFF1E1E22),
    brightness: Brightness.dark,
  );

  static VellumThemePalette darkFromConfig(DarkThemeConfig config) {
    final bg = config.background;
    final fg = config.foreground;
    final isDark = bg.computeLuminance() < 0.35;
    final surfaceTarget =
        isDark ? const Color(0xFF20232B) : const Color(0xFFE5E7EB);
    final hudSurface = Color.lerp(
      bg,
      surfaceTarget,
      bg.computeLuminance() < 0.02 ? 0.38 : 0.28,
    )!
        .withValues(alpha: 0.95);
    return VellumThemePalette(
      id: VellumThemeId.dark,
      label: 'Dark',
      background: bg,
      foreground: fg,
      mutedForeground: Color.lerp(fg, bg, 0.38)!,
      hudSurface: hudSurface,
      accent: config.accent,
      footnotePill: Color.lerp(bg, fg, 0.12)!,
      brightness: isDark ? Brightness.dark : Brightness.light,
    );
  }

  static VellumThemePalette fromId(
    VellumThemeId id, {
    DarkThemeConfig darkTheme = DarkThemeConfig.defaultDark,
  }) =>
      switch (id) {
        VellumThemeId.paper => paper,
        VellumThemeId.sepia => sepia,
        VellumThemeId.dark => darkFromConfig(darkTheme),
        VellumThemeId.oled => oled,
      };
}

@immutable
class TypographySettings {
  final VellumThemeId themeId;
  final DarkThemeConfig darkTheme;
  final String fontFamily;
  final double fontSize;
  final double lineHeight;
  final double paragraphSpacing;
  final double horizontalMargin;
  final TextAlign textAlign;
  final bool hyphenationEnabled;
  final PageTurnMode turnMode;

  const TypographySettings({
    this.themeId = VellumThemeId.sepia,
    this.darkTheme = DarkThemeConfig.defaultDark,
    this.fontFamily = 'Literata',
    this.fontSize = 18.0,
    this.lineHeight = 1.50,
    this.paragraphSpacing = 12.0,
    this.horizontalMargin = 22.0,
    this.textAlign = TextAlign.justify,
    this.hyphenationEnabled = true,
    this.turnMode = PageTurnMode.slide,
  });

  VellumThemePalette get palette =>
      VellumThemePalette.fromId(themeId, darkTheme: darkTheme);

  TypographySettings copyWith({
    VellumThemeId? themeId,
    DarkThemeConfig? darkTheme,
    String? fontFamily,
    double? fontSize,
    double? lineHeight,
    double? paragraphSpacing,
    double? horizontalMargin,
    TextAlign? textAlign,
    bool? hyphenationEnabled,
    PageTurnMode? turnMode,
  }) {
    return TypographySettings(
      themeId: themeId ?? this.themeId,
      darkTheme: darkTheme ?? this.darkTheme,
      fontFamily: fontFamily ?? this.fontFamily,
      fontSize: fontSize ?? this.fontSize,
      lineHeight: lineHeight ?? this.lineHeight,
      paragraphSpacing: paragraphSpacing ?? this.paragraphSpacing,
      horizontalMargin: horizontalMargin ?? this.horizontalMargin,
      textAlign: textAlign ?? this.textAlign,
      hyphenationEnabled: hyphenationEnabled ?? this.hyphenationEnabled,
      turnMode: turnMode ?? this.turnMode,
    );
  }

  Map<String, dynamic> toJson() => {
        'theme_id': themeId.name,
        'dark_theme': darkTheme.toJson(),
        'font_family': fontFamily,
        'font_size': fontSize,
        'line_height': lineHeight,
        'paragraph_spacing': paragraphSpacing,
        'horizontal_margin': horizontalMargin,
        'text_align': textAlign.name,
        'hyphenation_enabled': hyphenationEnabled,
        'turn_mode': turnMode.name,
      };

  factory TypographySettings.fromJson(Map<String, dynamic> json) {
    final themeName = json['theme_id'] as String?;
    final themeId = VellumThemeId.values.firstWhere(
      (e) => e.name == themeName,
      orElse: () => VellumThemeId.sepia,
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
    return TypographySettings(
      themeId: themeId,
      darkTheme: json['dark_theme'] is Map<String, dynamic>
          ? DarkThemeConfig.fromJson(json['dark_theme'] as Map<String, dynamic>)
          : DarkThemeConfig.defaultDark,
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
    );
  }

  bool requiresRepagination(TypographySettings other) =>
      fontFamily != other.fontFamily ||
      fontSize != other.fontSize ||
      lineHeight != other.lineHeight ||
      paragraphSpacing != other.paragraphSpacing ||
      horizontalMargin != other.horizontalMargin ||
      textAlign != other.textAlign ||
      hyphenationEnabled != other.hyphenationEnabled;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is TypographySettings &&
          themeId == other.themeId &&
          darkTheme == other.darkTheme &&
          fontFamily == other.fontFamily &&
          fontSize == other.fontSize &&
          lineHeight == other.lineHeight &&
          paragraphSpacing == other.paragraphSpacing &&
          horizontalMargin == other.horizontalMargin &&
          textAlign == other.textAlign &&
          hyphenationEnabled == other.hyphenationEnabled &&
          turnMode == other.turnMode;

  @override
  int get hashCode => Object.hash(
        themeId,
        darkTheme,
        fontFamily,
        fontSize,
        lineHeight,
        paragraphSpacing,
        horizontalMargin,
        textAlign,
        hyphenationEnabled,
        turnMode,
      );
}

class TypographyNotifier extends Notifier<TypographySettings> {
  final TypographySettings _initial;

  TypographyNotifier([this._initial = const TypographySettings()]);

  @override
  TypographySettings build() => _initial;

  void update(TypographySettings next) {
    state = next;
    unawaited(_persist(next));
  }

  void setTheme(VellumThemeId id) => update(state.copyWith(themeId: id));

  void setDarkTheme(DarkThemeConfig config) => update(
        state.copyWith(
          darkTheme: config,
          themeId: VellumThemeId.dark,
        ),
      );

  void setFontFamily(String family) => update(state.copyWith(fontFamily: family));
  void setTurnMode(PageTurnMode mode) => update(state.copyWith(turnMode: mode));
  void setTextAlign(TextAlign align) => update(state.copyWith(textAlign: align));

  static Future<TypographySettings> loadPersistedSettings() async {
    try {
      final docsDir = await getApplicationDocumentsDirectory();
      final file = File(p.join(docsDir.path, 'vellum_appearance.json'));
      if (!file.existsSync()) return const TypographySettings();
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is Map<String, dynamic>) {
        return TypographySettings.fromJson(decoded);
      }
    } catch (_) {}
    return const TypographySettings();
  }

  static Future<void> _persist(TypographySettings settings) async {
    try {
      final docsDir = await getApplicationDocumentsDirectory();
      final file = File(p.join(docsDir.path, 'vellum_appearance.json'));
      await file.writeAsString(jsonEncode(settings.toJson()));
    } catch (_) {}
  }
}

final typographyProvider =
    NotifierProvider<TypographyNotifier, TypographySettings>(TypographyNotifier.new);
