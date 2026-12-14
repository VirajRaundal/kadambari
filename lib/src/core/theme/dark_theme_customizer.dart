import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:vellum/src/core/theme/reader_theme.dart';

Future<void> showAppearanceThemeSheet(
  BuildContext context,
  WidgetRef ref,
) async {
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => const _AppearanceThemeSheet(),
  );
}

class _AppearanceThemeSheet extends ConsumerWidget {
  const _AppearanceThemeSheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(typographyProvider);
    final palette = settings.palette;
    final notifier = ref.read(typographyProvider.notifier);

    return Container(
      decoration: BoxDecoration(
        color: palette.hudSurface.withValues(alpha: 1.0),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      child: SafeArea(
        top: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  width: 38,
                  height: 4,
                  decoration: BoxDecoration(
                    color: palette.mutedForeground.withValues(alpha: 0.35),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Text(
                'Appearance',
                style: TextStyle(
                  color: palette.foreground,
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 14),
              Row(
                children: [
                  for (final id in VellumThemeId.values)
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 3),
                        child: _ModeChoiceCard(
                          palette: VellumThemePalette.fromId(
                            id,
                            customTheme: settings.customTheme,
                          ),
                          selected: settings.themeId == id,
                          activeAccent: palette.accent,
                          labelColor: palette.foreground,
                          onTap: () => notifier.setTheme(id),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 18),
              CustomThemeCustomizerCard(
                config: settings.customTheme,
                sheetPalette: palette,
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
  final VellumThemePalette palette;
  final bool selected;
  final Color activeAccent;
  final Color labelColor;
  final VoidCallback onTap;

  const _ModeChoiceCard({
    required this.palette,
    required this.selected,
    required this.activeAccent,
    required this.labelColor,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      key: ValueKey('appearance_swatch_${palette.id.name}'),
      onTap: onTap,
      child: Column(
        children: [
          AnimatedContainer(
            duration: const Duration(milliseconds: 140),
            height: 42,
            decoration: BoxDecoration(
              color: palette.background,
              borderRadius: BorderRadius.circular(11),
              border: Border.all(
                color: selected
                    ? activeAccent
                    : palette.mutedForeground.withValues(alpha: 0.30),
                width: selected ? 2.4 : 1.0,
              ),
            ),
            child: Center(
              child: Text(
                palette.id == VellumThemeId.custom ? '✦' : 'Aa',
                style: TextStyle(
                  color: palette.id == VellumThemeId.custom
                      ? palette.accent
                      : palette.foreground,
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
          const SizedBox(height: 5),
          Text(
            palette.label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected ? activeAccent : labelColor,
            ),
          ),
        ],
      ),
    );
  }
}

/// Customizable Theme card supporting both Light (Paper/Cream/Sepia) and Dark/OLED
/// presets, custom Background/Foreground/Accent hex/RGB pickers, and a live preview.
class CustomThemeCustomizerCard extends StatefulWidget {
  final CustomThemeConfig config;
  final VellumThemePalette? sheetPalette;
  final ValueChanged<CustomThemeConfig> onChanged;

  const CustomThemeCustomizerCard({
    super.key,
    required this.config,
    this.sheetPalette,
    required this.onChanged,
  });

  @override
  State<CustomThemeCustomizerCard> createState() =>
      _CustomThemeCustomizerCardState();
}

class _CustomThemeCustomizerCardState extends State<CustomThemeCustomizerCard> {
  bool _showPreview = false;

  Future<void> _pickColor({
    required String title,
    required Color initial,
    required ValueChanged<Color> onPicked,
  }) async {
    final chosen = await showDialog<Color>(
      context: context,
      builder: (_) => _HexColorPickerDialog(title: title, initial: initial),
    );
    if (chosen != null) {
      onPicked(chosen);
    }
  }

  @override
  Widget build(BuildContext context) {
    final active = widget.sheetPalette;
    final isDarkCard = active?.isDark ?? true;
    final cardBg = isDarkCard ? const Color(0xFF0D0E12) : active!.background;
    final borderCol = isDarkCard
        ? const Color(0xFF23252C)
        : active!.mutedForeground.withValues(alpha: 0.22);
    final pillBg = isDarkCard ? const Color(0xFF171920) : active!.hudSurface;
    final textCol = isDarkCard ? const Color(0xFFF3F4F6) : active!.foreground;
    final mutedCol =
        isDarkCard ? const Color(0xFF9CA3AF) : active!.mutedForeground;
    final headingCol = active?.foreground ?? const Color(0xFFF3F4F6);

    final config = widget.config;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 2, bottom: 8),
          child: Text(
            'Custom Theme',
            style: TextStyle(
              color: headingCol,
              fontSize: 14,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        Container(
          decoration: BoxDecoration(
            color: cardBg,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: borderCol),
          ),
          child: Column(
            children: [
              _SettingsRow(
                label: 'Preset',
                textCol: textCol,
                trailing: PopupMenuButton<VellumThemePreset>(
                  key: const ValueKey('custom_preset_dropdown'),
                  color: pillBg,
                  initialValue: config.preset,
                  onSelected: (preset) {
                    if (preset == VellumThemePreset.custom) return;
                    widget.onChanged(CustomThemeConfig.fromPreset(preset));
                  },
                  itemBuilder: (_) => [
                    for (final preset in VellumThemePreset.values)
                      if (preset != VellumThemePreset.custom)
                        PopupMenuItem<VellumThemePreset>(
                          value: preset,
                          child: Row(
                            children: [
                              Container(
                                width: 16,
                                height: 16,
                                decoration: BoxDecoration(
                                  color: preset.background,
                                  borderRadius: BorderRadius.circular(4),
                                  border: Border.all(
                                    color: preset.accent,
                                    width: 1.5,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Text(
                                preset.label,
                                style: TextStyle(color: textCol),
                              ),
                            ],
                          ),
                        ),
                  ],
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                    decoration: BoxDecoration(
                      color: pillBg,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: borderCol),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          config.preset.label,
                          style: TextStyle(
                            color: textCol,
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Icon(
                          Icons.keyboard_arrow_down_rounded,
                          size: 16,
                          color: mutedCol,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              Divider(height: 1, thickness: 1, color: borderCol),
              _ColorSettingRow(
                rowKey: const ValueKey('custom_color_background'),
                label: 'Background',
                color: config.background,
                textCol: textCol,
                pillBg: pillBg,
                borderCol: borderCol,
                onTap: () => _pickColor(
                  title: 'Background Color',
                  initial: config.background,
                  onPicked: (c) => widget.onChanged(
                    config.withCustomColors(background: c),
                  ),
                ),
              ),
              Divider(height: 1, thickness: 1, color: borderCol),
              _ColorSettingRow(
                rowKey: const ValueKey('custom_color_foreground'),
                label: 'Foreground',
                color: config.foreground,
                textCol: textCol,
                pillBg: pillBg,
                borderCol: borderCol,
                onTap: () => _pickColor(
                  title: 'Foreground Color',
                  initial: config.foreground,
                  onPicked: (c) => widget.onChanged(
                    config.withCustomColors(foreground: c),
                  ),
                ),
              ),
              Divider(height: 1, thickness: 1, color: borderCol),
              _ColorSettingRow(
                rowKey: const ValueKey('custom_color_accent'),
                label: 'Accent',
                color: config.accent,
                textCol: textCol,
                pillBg: pillBg,
                borderCol: borderCol,
                onTap: () => _pickColor(
                  title: 'Accent Color',
                  initial: config.accent,
                  onPicked: (c) => widget.onChanged(
                    config.withCustomColors(accent: c),
                  ),
                ),
              ),
              Divider(height: 1, thickness: 1, color: borderCol),
              InkWell(
                key: const ValueKey('custom_theme_preview_toggle'),
                onTap: () => setState(() => _showPreview = !_showPreview),
                borderRadius:
                    const BorderRadius.vertical(bottom: Radius.circular(14)),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                  child: Row(
                    children: [
                      Text(
                        'Theme Preview',
                        style: TextStyle(
                          color: mutedCol,
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Icon(
                        _showPreview
                            ? Icons.keyboard_arrow_down_rounded
                            : Icons.chevron_right_rounded,
                        size: 16,
                        color: mutedCol,
                      ),
                    ],
                  ),
                ),
              ),
              if (_showPreview)
                Container(
                  width: double.infinity,
                  margin: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: config.background,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: borderCol),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Chapter I · The Abyss',
                        style: TextStyle(
                          color: config.accent,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'It was the best of times, it was the age of wisdom.',
                        style: TextStyle(
                          color: config.foreground,
                          fontSize: 13.5,
                          height: 1.45,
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
  final String label;
  final Color textCol;
  final Widget trailing;

  const _SettingsRow({
    required this.label,
    required this.textCol,
    required this.trailing,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            style: TextStyle(
              color: textCol,
              fontSize: 13.5,
              fontWeight: FontWeight.w500,
            ),
          ),
          trailing,
        ],
      ),
    );
  }
}

class _ColorSettingRow extends StatelessWidget {
  final Key rowKey;
  final String label;
  final Color color;
  final Color textCol;
  final Color pillBg;
  final Color borderCol;
  final VoidCallback onTap;

  const _ColorSettingRow({
    required this.rowKey,
    required this.label,
    required this.color,
    required this.textCol,
    required this.pillBg,
    required this.borderCol,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return _SettingsRow(
      label: label,
      textCol: textCol,
      trailing: InkWell(
        key: rowKey,
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: pillBg,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: borderCol),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 16,
                height: 16,
                decoration: BoxDecoration(
                  color: color,
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(color: borderCol),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                CustomThemeConfig.formatHex(color),
                style: TextStyle(
                  color: textCol,
                  fontSize: 12.5,
                  fontFamily: 'JetBrainsMono',
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HexColorPickerDialog extends StatefulWidget {
  final String title;
  final Color initial;

  const _HexColorPickerDialog({
    required this.title,
    required this.initial,
  });

  @override
  State<_HexColorPickerDialog> createState() => _HexColorPickerDialogState();
}

class _HexColorPickerDialogState extends State<_HexColorPickerDialog> {
  static const List<Color> _swatches = [
    Color(0xFFFAF9F6),
    Color(0xFFFFFFFF),
    Color(0xFFF4ECD8),
    Color(0xFFEEF4EF),
    Color(0xFF1C1B18),
    Color(0xFF070708),
    Color(0xFF000000),
    Color(0xFF1A1B1E),
    Color(0xFF191724),
    Color(0xFF2F71E3),
    Color(0xFF38BDF8),
    Color(0xFF0F766E),
    Color(0xFFF59E0B),
    Color(0xFFEB6F92),
  ];

  late Color _color;
  late TextEditingController _hexCtrl;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _color = widget.initial;
    _hexCtrl = TextEditingController(text: CustomThemeConfig.formatHex(_color));
  }

  @override
  void dispose() {
    _hexCtrl.dispose();
    super.dispose();
  }

  void _setColor(Color c, {bool updateText = true}) {
    setState(() {
      _color = c;
      _errorText = null;
      if (updateText) {
        _hexCtrl.text = CustomThemeConfig.formatHex(c);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final argb = _color.toARGB32();
    final r = (argb >> 16) & 0xFF;
    final g = (argb >> 8) & 0xFF;
    final b = argb & 0xFF;

    return AlertDialog(
      backgroundColor: const Color(0xFF14161C),
      title: Text(
        widget.title,
        style: const TextStyle(color: Colors.white, fontSize: 16),
      ),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              height: 44,
              decoration: BoxDecoration(
                color: _color,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: const Color(0xFF3A3D47)),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('hex_color_input'),
              controller: _hexCtrl,
              style: const TextStyle(
                color: Colors.white,
                fontFamily: 'JetBrainsMono',
                fontSize: 14,
              ),
              decoration: InputDecoration(
                labelText: 'Hex Color',
                labelStyle: const TextStyle(color: Color(0xFF9CA3AF)),
                errorText: _errorText,
                border: const OutlineInputBorder(),
              ),
              onChanged: (raw) {
                final parsed = CustomThemeConfig.tryParseHex(raw);
                if (parsed == null) {
                  setState(() => _errorText = 'Use #RRGGBB format');
                } else {
                  _setColor(parsed, updateText: false);
                }
              },
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final swatch in _swatches)
                  GestureDetector(
                    onTap: () => _setColor(swatch),
                    child: Container(
                      width: 26,
                      height: 26,
                      decoration: BoxDecoration(
                        color: swatch,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: _color.toARGB32() == swatch.toARGB32()
                              ? Colors.white
                              : const Color(0xFF3A3D47),
                          width: _color.toARGB32() == swatch.toARGB32() ? 2 : 1,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            _RgbSlider(
              label: 'R',
              value: r,
              activeColor: Colors.redAccent,
              onChanged: (v) => _setColor(Color.fromARGB(255, v, g, b)),
            ),
            _RgbSlider(
              label: 'G',
              value: g,
              activeColor: Colors.greenAccent,
              onChanged: (v) => _setColor(Color.fromARGB(255, r, v, b)),
            ),
            _RgbSlider(
              label: 'B',
              value: b,
              activeColor: Colors.blueAccent,
              onChanged: (v) => _setColor(Color.fromARGB(255, r, g, v)),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const ValueKey('hex_color_apply_btn'),
          onPressed: _errorText == null ? () => Navigator.of(context).pop(_color) : null,
          child: const Text('Apply'),
        ),
      ],
    );
  }
}

class _RgbSlider extends StatelessWidget {
  final String label;
  final int value;
  final Color activeColor;
  final ValueChanged<int> onChanged;

  const _RgbSlider({
    required this.label,
    required this.value,
    required this.activeColor,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        SizedBox(
          width: 18,
          child: Text(
            label,
            style: const TextStyle(color: Color(0xFF9CA3AF), fontSize: 12),
          ),
        ),
        Expanded(
          child: Slider(
            value: value.toDouble(),
            min: 0,
            max: 255,
            activeColor: activeColor,
            onChanged: (v) => onChanged(v.round()),
          ),
        ),
        SizedBox(
          width: 30,
          child: Text(
            '$value',
            textAlign: TextAlign.end,
            style: const TextStyle(color: Color(0xFFE5E7EB), fontSize: 12),
          ),
        ),
      ],
    );
  }
}
