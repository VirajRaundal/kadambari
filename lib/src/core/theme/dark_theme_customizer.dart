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
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: _ModeChoiceCard(
                          palette: VellumThemePalette.fromId(
                            id,
                            darkTheme: settings.darkTheme,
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
              DarkThemeCustomizerCard(
                config: settings.darkTheme,
                titleColor: palette.foreground,
                onChanged: notifier.setDarkTheme,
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
            height: 44,
            decoration: BoxDecoration(
              color: palette.background,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: selected
                    ? activeAccent
                    : palette.mutedForeground.withValues(alpha: 0.30),
                width: selected ? 2.4 : 1.0,
              ),
            ),
            child: Center(
              child: Text(
                'Aa',
                style: TextStyle(
                  color: palette.foreground,
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            palette.label,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              color: selected ? activeAccent : labelColor,
            ),
          ),
        ],
      ),
    );
  }
}

/// Antigravity-inspired Dark Theme card with Preset dropdown, Background/Foreground/Accent
/// hex color pills, and an expandable live preview.
class DarkThemeCustomizerCard extends StatefulWidget {
  final DarkThemeConfig config;
  final Color? titleColor;
  final ValueChanged<DarkThemeConfig> onChanged;

  const DarkThemeCustomizerCard({
    super.key,
    required this.config,
    this.titleColor,
    required this.onChanged,
  });

  @override
  State<DarkThemeCustomizerCard> createState() =>
      _DarkThemeCustomizerCardState();
}

class _DarkThemeCustomizerCardState extends State<DarkThemeCustomizerCard> {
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
    const cardBg = Color(0xFF0D0E12);
    const borderCol = Color(0xFF23252C);
    const pillBg = Color(0xFF171920);
    const textCol = Color(0xFFF3F4F6);
    const mutedCol = Color(0xFF9CA3AF);

    final config = widget.config;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 2, bottom: 8),
          child: Text(
            'Dark Theme',
            style: TextStyle(
              color: widget.titleColor ?? textCol,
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
                trailing: PopupMenuButton<DarkThemePreset>(
                  key: const ValueKey('dark_preset_dropdown'),
                  color: const Color(0xFF16181F),
                  initialValue: config.preset,
                  onSelected: (preset) {
                    if (preset == DarkThemePreset.custom) return;
                    widget.onChanged(DarkThemeConfig.fromPreset(preset));
                  },
                  itemBuilder: (_) => [
                    for (final preset in DarkThemePreset.values)
                      if (preset != DarkThemePreset.custom)
                        PopupMenuItem<DarkThemePreset>(
                          value: preset,
                          child: Row(
                            children: [
                              Container(
                                width: 14,
                                height: 14,
                                decoration: BoxDecoration(
                                  color: preset.background,
                                  borderRadius: BorderRadius.circular(4),
                                  border: Border.all(color: preset.accent),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Text(
                                preset.label,
                                style: const TextStyle(color: textCol),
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
                          style: const TextStyle(
                            color: textCol,
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(width: 6),
                        const Icon(
                          Icons.keyboard_arrow_down_rounded,
                          size: 16,
                          color: mutedCol,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const Divider(height: 1, thickness: 1, color: borderCol),
              _ColorSettingRow(
                rowKey: const ValueKey('dark_color_background'),
                label: 'Background',
                color: config.background,
                onTap: () => _pickColor(
                  title: 'Background Color',
                  initial: config.background,
                  onPicked: (c) => widget.onChanged(
                    config.withCustomColors(background: c),
                  ),
                ),
              ),
              const Divider(height: 1, thickness: 1, color: borderCol),
              _ColorSettingRow(
                rowKey: const ValueKey('dark_color_foreground'),
                label: 'Foreground',
                color: config.foreground,
                onTap: () => _pickColor(
                  title: 'Foreground Color',
                  initial: config.foreground,
                  onPicked: (c) => widget.onChanged(
                    config.withCustomColors(foreground: c),
                  ),
                ),
              ),
              const Divider(height: 1, thickness: 1, color: borderCol),
              _ColorSettingRow(
                rowKey: const ValueKey('dark_color_accent'),
                label: 'Accent',
                color: config.accent,
                onTap: () => _pickColor(
                  title: 'Accent Color',
                  initial: config.accent,
                  onPicked: (c) => widget.onChanged(
                    config.withCustomColors(accent: c),
                  ),
                ),
              ),
              const Divider(height: 1, thickness: 1, color: borderCol),
              InkWell(
                key: const ValueKey('dark_theme_preview_toggle'),
                onTap: () => setState(() => _showPreview = !_showPreview),
                borderRadius:
                    const BorderRadius.vertical(bottom: Radius.circular(14)),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
                  child: Row(
                    children: [
                      const Text(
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
  final Widget trailing;

  const _SettingsRow({required this.label, required this.trailing});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            style: const TextStyle(
              color: Color(0xFFF3F4F6),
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
  final VoidCallback onTap;

  const _ColorSettingRow({
    required this.rowKey,
    required this.label,
    required this.color,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return _SettingsRow(
      label: label,
      trailing: InkWell(
        key: rowKey,
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: const Color(0xFF171920),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: const Color(0xFF23252C)),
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
                  border: Border.all(color: const Color(0xFF3A3D47)),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                DarkThemeConfig.formatHex(color),
                style: const TextStyle(
                  color: Color(0xFFE5E7EB),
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
    Color(0xFF070708),
    Color(0xFF000000),
    Color(0xFF121418),
    Color(0xFF1A1B1E),
    Color(0xFF191724),
    Color(0xFFFFFFFF),
    Color(0xFFE5E7EB),
    Color(0xFFDADCE0),
    Color(0xFF2F71E3),
    Color(0xFF38BDF8),
    Color(0xFF10B981),
    Color(0xFFF59E0B),
    Color(0xFFEB6F92),
    Color(0xFFA78BFA),
  ];

  late Color _color;
  late TextEditingController _hexCtrl;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _color = widget.initial;
    _hexCtrl = TextEditingController(text: DarkThemeConfig.formatHex(_color));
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
        _hexCtrl.text = DarkThemeConfig.formatHex(c);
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
                final parsed = DarkThemeConfig.tryParseHex(raw);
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
