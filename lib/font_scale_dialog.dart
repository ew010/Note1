import 'package:flutter/material.dart';

import 'font_scale.dart';
import 'theme.dart';

/// 打开字号调节弹窗：滑块、增减按钮与快捷档位，修改后立即生效并保存。
Future<void> showFontScaleDialog(
  BuildContext context, {
  required double initialScale,
  required ValueChanged<double> onChanged,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => FontScaleDialog(
      initialScale: initialScale,
      onChanged: onChanged,
    ),
  );
}

class FontScaleDialog extends StatefulWidget {
  const FontScaleDialog({
    Key? key,
    required this.initialScale,
    required this.onChanged,
  }) : super(key: key);

  final double initialScale;
  final ValueChanged<double> onChanged;

  @override
  State<FontScaleDialog> createState() => _FontScaleDialogState();
}

class _FontScaleDialogState extends State<FontScaleDialog> {
  late double _selected;

  @override
  void initState() {
    super.initState();
    _selected = normalizeFontScale(widget.initialScale);
  }

  void _apply(double value) {
    final next = normalizeFontScale(value);
    if (next == _selected) return;
    setState(() => _selected = next);
    widget.onChanged(next);
  }

  @override
  Widget build(BuildContext context) {
    final palette = AppPalette.of(context);
    final steps = ((maxFontScale - minFontScale) / fontScaleStep).round();

    return AlertDialog(
      title: const Text('字体大小'),
      content: SizedBox(
        width: 340,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '当前字号：${fontScaleLabel(_selected)}',
              style: TextStyle(fontSize: 13, color: palette.textSecondary),
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
              decoration: BoxDecoration(
                color: palette.sidebar,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: palette.divider),
              ),
              child: Text(
                '正文预览 Aa 123',
                style: TextStyle(
                  fontSize: 16 * _selected,
                  height: 1.5,
                  color: palette.textBody,
                ),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                IconButton(
                  tooltip: '减小字号',
                  onPressed: () => _apply(_selected - fontScaleStep),
                  icon: const Icon(Icons.text_decrease),
                ),
                Expanded(
                  child: Slider(
                    value: _selected,
                    min: minFontScale,
                    max: maxFontScale,
                    divisions: steps,
                    label: fontScaleLabel(_selected),
                    onChanged: _apply,
                  ),
                ),
                IconButton(
                  tooltip: '增大字号',
                  onPressed: () => _apply(_selected + fontScaleStep),
                  icon: const Icon(Icons.text_increase),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final preset in fontScalePresets)
                  ChoiceChip(
                    label: Text(
                      '${preset.label} ${fontScaleLabel(preset.scale)}',
                    ),
                    selected:
                        _selected == normalizeFontScale(preset.scale),
                    onSelected: (_) => _apply(preset.scale),
                  ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => _apply(defaultFontScale),
          child: const Text('恢复默认'),
        ),
        ElevatedButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('完成'),
        ),
      ],
    );
  }
}
