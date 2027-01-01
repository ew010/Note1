import 'package:shared_preferences/shared_preferences.dart';

const fontScalePrefKey = 'app_font_scale';
const double minFontScale = 0.8;
const double maxFontScale = 1.6;
const double defaultFontScale = 1.0;
const double fontScaleStep = 0.05;

class FontScalePreset {
  const FontScalePreset(this.label, this.scale);

  final String label;
  final double scale;
}

const fontScalePresets = <FontScalePreset>[
  FontScalePreset('小', 0.85),
  FontScalePreset('标准', 1.0),
  FontScalePreset('大', 1.15),
  FontScalePreset('特大', 1.3),
];

/// 将字号倍率限制在允许范围，并按 0.05 步进对齐。
double normalizeFontScale(double value) {
  final clamped = value.clamp(minFontScale, maxFontScale).toDouble();
  final steps = (clamped / fontScaleStep).round();
  final snapped = steps * fontScaleStep;
  return double.parse(snapped.toStringAsFixed(2));
}

String fontScaleLabel(double scale) => '${(scale * 100).round()}%';

/// 正文字号倍率保存在本机，重启 App 后保持不变。
class FontScalePreference {
  static Future<double> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getDouble(fontScalePrefKey);
    if (raw == null) return defaultFontScale;
    return normalizeFontScale(raw);
  }

  static Future<void> save(double scale) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(fontScalePrefKey, normalizeFontScale(scale));
  }
}
