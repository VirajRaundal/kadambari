import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kadambari/src/core/responsive/responsive_layout.dart';
import 'package:kadambari/src/core/theme/reader_theme.dart';

Future<void> showAppearanceThemeSheet(
  BuildContext context,
  WidgetRef ref,
) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      constraints: KadambariResponsive.sheetConstraints(),
      backgroundColor: Colors.transparent,
      builder: (_) => const _AppearanceThemeSheet(),
    );

enum _ThemeColorField {
  background(ValueKey('custom_color_background'), 'Background'),
  foreground(ValueKey('custom_color_foreground'), 'Foreground'),
  accent(ValueKey('custom_color_accent'), 'Accent');

  const _ThemeColorField(this.rowKey, this.label);

  final ValueKey<String> rowKey;
  final String label;

  Color read(CustomThemeConfig cfg) => switch (this) {
        _ThemeColorField.background => cfg.background,
        _ThemeColorField.foreground => cfg.foreground,
        _ThemeColorField.accent => cfg.accent,
      };

  CustomThemeConfig write(CustomThemeConfig cfg, Color next) => switch (this) {
        _ThemeColorField.background => cfg.withCustomColors(background: next),
        _ThemeColorField.foreground => cfg.withCustomColors(foreground: next),
        _ThemeColorField.accent => cfg.withCustomColors(accent: next),
      };
}

class _AppearanceThemeSheet extends ConsumerWidget {
  const _AppearanceThemeSheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(typographyProvider);
    final notifier = ref.read(typographyProvider.notifier);
    final palette = settings.palette;
    final palettes = <KadambariThemePalette>[
      KadambariThemePalette.paper,
      KadambariThemePalette.sepia,
      KadambariThemePalette.dark,
      KadambariThemePalette.oled,
      KadambariThemePalette.fromCustomConfig(settings.customTheme),
    ];

    return Container(
      decoration: BoxDecoration(
        color: palette.hudSurface,
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
        border: Border(
          top: BorderSide(
            color: palette.mutedForeground.withValues(alpha: 0.18),
          ),
        ),
      ),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(
            20,
            12,
            20,
            MediaQuery.viewInsetsOf(context).bottom + 24,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Text(
                    'Appearance',
                    style: TextStyle(
                      color: palette.foreground,
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    onPressed: () => Navigator.of(context).pop(),
                    icon: Icon(
                      Icons.close_rounded,
                      color: palette.mutedForeground,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  for (var i = 0; i < palettes.length; i++) ...[
                    if (i > 0) const SizedBox(width: 8),
                    Expanded(
                      child: _ModeChoiceCard(
                        palette: palettes[i],
                        selected: settings.themeId == palettes[i].id,
                        accent: palette.accent,
                        onTap: () => notifier.setTheme(palettes[i].id),
                      ),
                    ),
                  ],
                ],
              ),
              const SizedBox(height: 18),
              CustomThemeCustomizerCard(
                config: settings.customTheme,
                sheetPalette: palette,
                showHeader: true,
                onChanged: notifier.setCustomTheme,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ModeChoiceCard extends StatelessWidget {
  const _ModeChoiceCard({
    required this.palette,
    required this.selected,
    required this.accent,
    required this.onTap,
  });

  final KadambariThemePalette palette;
  final bool selected;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final borderColor = selected
        ? accent
        : palette.mutedForeground.withValues(alpha: 0.28);
    return InkWell(
      key: ValueKey('appearance_swatch_${palette.id.name}'),
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
        decoration: BoxDecoration(
          color: palette.background,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: borderColor, width: selected ? 2.2 : 1),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 18,
              height: 18,
              decoration: BoxDecoration(
                color: palette.foreground,
                shape: BoxShape.circle,
                border: Border.all(color: palette.accent, width: 2),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              palette.id == KadambariThemeId.custom ? 'Custom' : palette.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: palette.foreground,
                fontSize: 11,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class CustomThemeCustomizerCard extends StatefulWidget {
  const CustomThemeCustomizerCard({
    super.key,
    required this.config,
    required this.sheetPalette,
    required this.onChanged,
    this.showHeader = false,
  });

  final CustomThemeConfig config;
  final KadambariThemePalette sheetPalette;
  final ValueChanged<CustomThemeConfig> onChanged;
  final bool showHeader;

  @override
  State<CustomThemeCustomizerCard> createState() =>
      _CustomThemeCustomizerCardState();
}

class _CustomThemeCustomizerCardState extends State<CustomThemeCustomizerCard> {
  bool _previewExpanded = false;

  Future<void> _editColor(_ThemeColorField field) async {
    final picked = await showDialog<Color>(
      context: context,
      builder: (_) => _HexColorPickerDialog(
        title: field.label,
        initialColor: field.read(widget.config),
        palette: widget.sheetPalette,
      ),
    );
    if (picked != null && mounted) {
      widget.onChanged(field.write(widget.config, picked));
    }
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.sheetPalette;
    final config = widget.config;
    final cardBg = palette.background.withValues(alpha: 0.72);
    final divider = palette.mutedForeground.withValues(alpha: 0.16);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.showHeader) ...[
          Text(
            'Custom Theme',
            style: TextStyle(
              color: palette.foreground,
              fontSize: 14.5,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 10),
        ],
        Container(
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: divider),
          ),
          child: Column(
            children: [
              _SettingsRow(
                label: 'Preset',
                palette: palette,
                trailing: PopupMenuButton<KadambariThemePreset>(
                  key: const ValueKey('custom_preset_dropdown'),
                  color: palette.hudSurface,
                  initialValue: config.preset,
                  onSelected: (next) {
                    if (next == KadambariThemePreset.custom) return;
                    widget.onChanged(CustomThemeConfig.fromPreset(next));
                  },
                  itemBuilder: (_) => [
                    for (final preset in KadambariThemePreset.values)
                      if (preset != KadambariThemePreset.custom)
                        PopupMenuItem<KadambariThemePreset>(
                          value: preset,
                          child: Row(
                            children: [
                              _ColorDot(
                                color: preset.background,
                                border: preset.accent,
                              ),
                              const SizedBox(width: 10),
                              Text(
                                preset.label,
                                style: TextStyle(color: palette.foreground),
                              ),
                            ],
                          ),
                        ),
                  ],
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: palette.hudSurface.withValues(alpha: 0.7),
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: divider),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Text(
                            config.preset.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: palette.foreground,
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Icon(
                          Icons.keyboard_arrow_down_rounded,
                          size: 16,
                          color: palette.mutedForeground,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              for (final field in _ThemeColorField.values) ...[
                Divider(height: 1, color: divider),
                _SettingsRow(
                  rowKey: field.rowKey,
                  label: field.label,
                  palette: palette,
                  onTap: () => unawaited(_editColor(field)),
                  trailing: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: palette.hudSurface.withValues(alpha: 0.7),
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: divider),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        _ColorDot(
                          color: field.read(config),
                          border: palette.mutedForeground.withValues(alpha: 0.35),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          CustomThemeConfig.formatHex(field.read(config)),
                          style: TextStyle(
                            color: palette.foreground,
                            fontSize: 12.5,
                            fontFamily: 'JetBrainsMono',
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
              Divider(height: 1, color: divider),
              _SettingsRow(
                rowKey: const ValueKey('custom_theme_preview_toggle'),
                label: 'Reader Preview',
                palette: palette,
                onTap: () => setState(() => _previewExpanded = !_previewExpanded),
                trailing: Icon(
                  _previewExpanded
                      ? Icons.keyboard_arrow_up_rounded
                      : Icons.keyboard_arrow_right_rounded,
                  color: palette.mutedForeground,
                  size: 18,
                ),
              ),
              if (_previewExpanded)
                Container(
                  margin: const EdgeInsets.fromLTRB(14, 0, 14, 14),
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: config.background,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: config.accent.withValues(alpha: 0.45),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Chapter Preview',
                        style: TextStyle(
                          color: config.accent,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '“Simplicity is about subtracting the obvious and adding the meaningful.”',
                        style: TextStyle(
                          color: config.foreground,
                          fontSize: 13.5,
                          height: 1.5,
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _SettingsRow extends StatelessWidget {
  const _SettingsRow({
    required this.label,
    required this.palette,
    required this.trailing,
    this.rowKey,
    this.onTap,
  });

  final Key? rowKey;
  final String label;
  final KadambariThemePalette palette;
  final Widget trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => InkWell(
        key: rowKey,
        onTap: onTap,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: kMinInteractiveDimension),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
            child: LayoutBuilder(
              builder: (context, constraints) => Row(
                children: [
                  Expanded(
                    child: Text(
                      label,
                      style: TextStyle(
                        color: palette.foreground,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: constraints.maxWidth * 0.62,
                    ),
                    child: trailing,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
}

class _ColorDot extends StatelessWidget {
  const _ColorDot({required this.color, required this.border});

  final Color color;
  final Color border;

  @override
  Widget build(BuildContext context) => Container(
        width: 14,
        height: 14,
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(4),
          border: Border.all(color: border),
        ),
      );
}

enum _RgbChannel {
  red('R', Colors.redAccent),
  green('G', Colors.greenAccent),
  blue('B', Colors.blueAccent);

  const _RgbChannel(this.label, this.activeColor);

  final String label;
  final Color activeColor;

  int read(Color c) => switch (this) {
        _RgbChannel.red => (c.r * 255).round(),
        _RgbChannel.green => (c.g * 255).round(),
        _RgbChannel.blue => (c.b * 255).round(),
      };

  Color write(Color c, int v) => Color.fromARGB(
        255,
        this == _RgbChannel.red ? v : (c.r * 255).round(),
        this == _RgbChannel.green ? v : (c.g * 255).round(),
        this == _RgbChannel.blue ? v : (c.b * 255).round(),
      );
}

class _HexColorPickerDialog extends StatefulWidget {
  const _HexColorPickerDialog({
    required this.title,
    required this.initialColor,
    required this.palette,
  });

  final String title;
  final Color initialColor;
  final KadambariThemePalette palette;

  @override
  State<_HexColorPickerDialog> createState() => _HexColorPickerDialogState();
}

class _HexColorPickerDialogState extends State<_HexColorPickerDialog> {
  late Color _color = widget.initialColor;
  late final TextEditingController _hexCtrl = TextEditingController(
    text: CustomThemeConfig.formatHex(widget.initialColor),
  );
  bool _invalid = false;

  @override
  void dispose() {
    _hexCtrl.dispose();
    super.dispose();
  }

  void _setColor(Color next) {
    setState(() {
      _color = next;
      _invalid = false;
      _hexCtrl.text = CustomThemeConfig.formatHex(next);
    });
  }

  @override
  Widget build(BuildContext context) {
    final palette = widget.palette;
    return AlertDialog(
      backgroundColor: palette.hudSurface,
      title: Text(
        'Custom ${widget.title}',
        style: TextStyle(color: palette.foreground, fontSize: 16),
      ),
      content: KadambariScrollableDialogContent(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: _color,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: palette.mutedForeground.withValues(alpha: 0.4),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    key: const ValueKey('hex_color_input'),
                    controller: _hexCtrl,
                    style: TextStyle(
                      color: palette.foreground,
                      fontFamily: 'JetBrainsMono',
                    ),
                    decoration: InputDecoration(
                      hintText: '#1A1B1E',
                      errorText: _invalid ? 'Enter 6 hex digits' : null,
                      isDense: true,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    onChanged: (raw) {
                      final parsed = CustomThemeConfig.tryParseHex(raw);
                      setState(() {
                        if (parsed != null) {
                          _color = parsed;
                          _invalid = false;
                        } else {
                          _invalid = raw.trim().isNotEmpty;
                        }
                      });
                    },
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            for (final ch in _RgbChannel.values)
              Row(
                children: [
                  Text(
                    ch.label,
                    style: TextStyle(
                      color: palette.mutedForeground,
                      fontWeight: FontWeight.w700,
                      fontSize: 12,
                    ),
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    child: Slider(
                      value: ch.read(_color).toDouble(),
                      max: 255,
                      activeColor: ch.activeColor,
                      onChanged: (v) => _setColor(ch.write(_color, v.round())),
                    ),
                  ),
                  ConstrainedBox(
                    constraints: const BoxConstraints(minWidth: 32),
                    child: Text(
                      '${ch.read(_color)}',
                      textAlign: TextAlign.end,
                      style: TextStyle(
                        color: palette.foreground,
                        fontSize: 12,
                        fontFamily: 'JetBrainsMono',
                        fontFeatures: KadambariResponsive.tabularFigures,
                      ),
                    ),
                  ),
                ],
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text('Cancel', style: TextStyle(color: palette.mutedForeground)),
        ),
        FilledButton(
          key: const ValueKey('hex_color_apply_btn'),
          style: FilledButton.styleFrom(backgroundColor: palette.accent),
          onPressed: () {
            final parsed = CustomThemeConfig.tryParseHex(_hexCtrl.text) ?? _color;
            Navigator.of(context).pop(parsed);
          },
          child: const Text('Apply'),
        ),
      ],
    );
  }
}
