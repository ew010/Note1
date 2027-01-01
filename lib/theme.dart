import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum AppThemeMode { system, light, dark, black }

const themeModePrefKey = 'app_theme_mode';

String themeModeLabel(AppThemeMode mode) {
  switch (mode) {
    case AppThemeMode.system:
      return '跟随系统';
    case AppThemeMode.light:
      return '浅色模式';
    case AppThemeMode.dark:
      return '深色模式';
    case AppThemeMode.black:
      return '黑暗模式';
  }
}

/// 主题偏好保存在本机，重启 App 后保持不变。
class AppTheme {
  static Future<AppThemeMode> loadMode() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(themeModePrefKey);
    switch (raw) {
      case 'light':
        return AppThemeMode.light;
      case 'dark':
        return AppThemeMode.dark;
      case 'black':
        return AppThemeMode.black;
      default:
        return AppThemeMode.system;
    }
  }

  static Future<void> saveMode(AppThemeMode mode) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = mode == AppThemeMode.light
        ? 'light'
        : (mode == AppThemeMode.dark
            ? 'dark'
            : (mode == AppThemeMode.black ? 'black' : 'system'));
    await prefs.setString(themeModePrefKey, raw);
  }

  static ThemeMode materialThemeMode(AppThemeMode mode) {
    switch (mode) {
      case AppThemeMode.light:
        return ThemeMode.light;
      case AppThemeMode.dark:
      case AppThemeMode.black:
        return ThemeMode.dark;
      case AppThemeMode.system:
        return ThemeMode.system;
    }
  }

  static Brightness effectiveBrightness(
    AppThemeMode mode,
    Brightness platformBrightness,
  ) {
    if (mode == AppThemeMode.light) return Brightness.light;
    if (mode == AppThemeMode.dark || mode == AppThemeMode.black) {
      return Brightness.dark;
    }
    return platformBrightness;
  }

  static ThemeData light() =>
      _build(Brightness.light, const AppPalette.light());
  static ThemeData dark() => _build(Brightness.dark, const AppPalette.dark());
  static ThemeData black() => _build(Brightness.dark, const AppPalette.black());

  static ThemeData _build(Brightness brightness, AppPalette palette) {
    final isDark = brightness == Brightness.dark;
    return ThemeData(
      useMaterial3: true,
      colorScheme: ColorScheme.fromSeed(
        seedColor: const Color(0xFF4F46E5),
        brightness: brightness,
      ).copyWith(
        primary: palette.primary,
        onPrimary: isDark ? const Color(0xFF0B1120) : Colors.white,
        secondary: isDark ? const Color(0xFF5EEAD4) : const Color(0xFF0F766E),
        surface: palette.surface,
        onSurface: palette.textTitle,
        surfaceTint: Colors.transparent,
      ),
      scaffoldBackgroundColor: palette.scaffold,
      appBarTheme: AppBarTheme(
        backgroundColor: palette.surface,
        foregroundColor: palette.textTitle,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        centerTitle: false,
      ),
      dividerTheme: DividerThemeData(color: palette.divider, space: 1),
      dialogTheme: DialogTheme(
        backgroundColor: palette.surface,
        titleTextStyle: TextStyle(
          fontSize: 20,
          fontWeight: FontWeight.w600,
          color: palette.textTitle,
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(color: palette.surface),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: palette.inputFill,
        hintStyle: TextStyle(color: palette.textSecondary),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: palette.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: BorderSide(color: palette.border),
        ),
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      ),
      cardTheme: CardTheme(
        elevation: 0,
        color: palette.card,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: palette.border),
        ),
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
        ),
      ),
      extensions: <ThemeExtension<dynamic>>[AppPaletteTheme(palette)],
    );
  }

  static SystemUiOverlayStyle overlayStyle(
    Brightness brightness, {
    AppThemeMode mode = AppThemeMode.system,
  }) {
    final isDark = brightness == Brightness.dark;
    return SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarIconBrightness: isDark ? Brightness.light : Brightness.dark,
      systemNavigationBarColor: mode == AppThemeMode.black
          ? Colors.black
          : (isDark ? const Color(0xFF0B1120) : const Color(0xFFF6F7FB)),
      systemNavigationBarIconBrightness:
          isDark ? Brightness.light : Brightness.dark,
    );
  }
}

/// 语义颜色：所有界面统一从这里取色，避免硬编码颜色在深色模式下失效。
class AppPalette {
  const AppPalette.light()
      : brightness = Brightness.light,
        scaffold = const Color(0xFFF6F7FB),
        surface = const Color(0xFFFBFBFD),
        sidebar = const Color(0xFFF1F3F9),
        inputFill = const Color(0xFFFFFFFF),
        card = const Color(0xFFFFFFFF),
        cardSelected = const Color(0xFFEEF2FF),
        sidebarSelected = const Color(0xFFE0E7FF),
        border = const Color(0xFFE2E8F0),
        divider = const Color(0xFFE8ECF3),
        primary = const Color(0xFF4F46E5),
        primaryIcon = const Color(0xFF6366F1),
        primarySoft = const Color(0xFFEEF2FF),
        primarySoftBorder = const Color(0xFFC7D2FE),
        primaryText = const Color(0xFF4338CA),
        selectedTitle = const Color(0xFF3730A3),
        textStrong = const Color(0xFF0F172A),
        textTitle = const Color(0xFF1E293B),
        textBody = const Color(0xFF334155),
        textSecondary = const Color(0xFF64748B),
        textMuted = const Color(0xFF94A3B8),
        successBanner = const Color(0xFFECFDF5),
        successText = const Color(0xFF047857),
        infoBanner = const Color(0xFFEEF2FF),
        infoText = const Color(0xFF4338CA),
        errorBanner = const Color(0xFFFEF2F2),
        errorBorder = const Color(0xFFFECACA),
        errorText = const Color(0xFFB91C1C),
        previewFill = const Color(0xFFF8FAFC),
        saveIcon = const Color(0xFF16A34A);

  const AppPalette.dark()
      : brightness = Brightness.dark,
        scaffold = const Color(0xFF0B1120),
        surface = const Color(0xFF111827),
        sidebar = const Color(0xFF0F172A),
        inputFill = const Color(0xFF1E293B),
        card = const Color(0xFF151E2E),
        cardSelected = const Color(0xFF202A50),
        sidebarSelected = const Color(0xFF232B57),
        border = const Color(0xFF334155),
        divider = const Color(0xFF263248),
        primary = const Color(0xFF818CF8),
        primaryIcon = const Color(0xFFA5B4FC),
        primarySoft = const Color(0xFF1E2450),
        primarySoftBorder = const Color(0xFF3730A3),
        primaryText = const Color(0xFFC7D2FE),
        selectedTitle = const Color(0xFFC7D2FE),
        textStrong = const Color(0xFFF8FAFC),
        textTitle = const Color(0xFFE2E8F0),
        textBody = const Color(0xFFCBD5E1),
        textSecondary = const Color(0xFF94A3B8),
        textMuted = const Color(0xFF64748B),
        successBanner = const Color(0xFF062E24),
        successText = const Color(0xFF6EE7B7),
        infoBanner = const Color(0xFF1E2450),
        infoText = const Color(0xFFC7D2FE),
        errorBanner = const Color(0xFF3B1218),
        errorBorder = const Color(0xFF7F1D1D),
        errorText = const Color(0xFFFCA5A5),
        previewFill = const Color(0xFF0F172A),
        saveIcon = const Color(0xFF4ADE80);

  const AppPalette.black()
      : brightness = Brightness.dark,
        scaffold = Colors.black,
        surface = const Color(0xFF050505),
        sidebar = const Color(0xFF030303),
        inputFill = const Color(0xFF121212),
        card = const Color(0xFF0B0B0B),
        cardSelected = const Color(0xFF17172A),
        sidebarSelected = const Color(0xFF1B1B35),
        border = const Color(0xFF2A2A2A),
        divider = const Color(0xFF202020),
        primary = const Color(0xFFA5B4FC),
        primaryIcon = const Color(0xFFC7D2FE),
        primarySoft = const Color(0xFF18183A),
        primarySoftBorder = const Color(0xFF3730A3),
        primaryText = const Color(0xFFC7D2FE),
        selectedTitle = const Color(0xFFE0E7FF),
        textStrong = Colors.white,
        textTitle = const Color(0xFFF5F5F5),
        textBody = const Color(0xFFD4D4D4),
        textSecondary = const Color(0xFFA3A3A3),
        textMuted = const Color(0xFF737373),
        successBanner = const Color(0xFF041F17),
        successText = const Color(0xFF6EE7B7),
        infoBanner = const Color(0xFF18183A),
        infoText = const Color(0xFFC7D2FE),
        errorBanner = const Color(0xFF2B0B0E),
        errorBorder = const Color(0xFF7F1D1D),
        errorText = const Color(0xFFFCA5A5),
        previewFill = const Color(0xFF0A0A0A),
        saveIcon = const Color(0xFF4ADE80);

  static AppPalette of(BuildContext context) {
    final theme = Theme.of(context);
    for (final extension in theme.extensions.values) {
      if (extension is AppPaletteTheme) return extension.palette;
    }
    return theme.brightness == Brightness.dark
        ? const AppPalette.dark()
        : const AppPalette.light();
  }

  final Brightness brightness;
  final Color scaffold;
  final Color surface;
  final Color sidebar;
  final Color inputFill;
  final Color card;
  final Color cardSelected;
  final Color sidebarSelected;
  final Color border;
  final Color divider;
  final Color primary;
  final Color primaryIcon;
  final Color primarySoft;
  final Color primarySoftBorder;
  final Color primaryText;
  final Color selectedTitle;
  final Color textStrong;
  final Color textTitle;
  final Color textBody;
  final Color textSecondary;
  final Color textMuted;
  final Color successBanner;
  final Color successText;
  final Color infoBanner;
  final Color infoText;
  final Color errorBanner;
  final Color errorBorder;
  final Color errorText;
  final Color previewFill;
  final Color saveIcon;
}

/// 把当前语义配色挂载到 Theme，供黑暗模式等自定义主题使用。
class AppPaletteTheme extends ThemeExtension<AppPaletteTheme> {
  const AppPaletteTheme(this.palette);

  final AppPalette palette;

  @override
  AppPaletteTheme copyWith({AppPalette? palette}) =>
      AppPaletteTheme(palette ?? this.palette);

  @override
  AppPaletteTheme lerp(covariant AppPaletteTheme? other, double t) => this;
}
