import 'package:material_ui/material_ui.dart';

class AppThemePreset {
  final String id;
  final String name;
  final String subtitle;
  final bool isDark;
  final Color bg;
  final Color surface;
  final Color surfaceAlt;
  final Color border;
  final Color textPrimary;
  final Color textSecondary;
  final Color green;
  final Color blue;
  final Color amber;
  final Color red;
  final Color purple;
  final Color onAccent;

  const AppThemePreset({
    required this.id,
    required this.name,
    required this.subtitle,
    required this.isDark,
    required this.bg,
    required this.surface,
    required this.surfaceAlt,
    required this.border,
    required this.textPrimary,
    required this.textSecondary,
    required this.green,
    required this.blue,
    required this.amber,
    required this.red,
    required this.purple,
    required this.onAccent,
  });
}

class AppTheme {
  static const List<AppThemePreset> presets = [
    AppThemePreset(
      id: 'midnight_slate',
      name: 'Gece Gişesi',
      subtitle: 'Klasik koyu (Varsayılan)',
      isDark: true,
      bg: Color(0xFF0B0F14),
      surface: Color(0xFF131922),
      surfaceAlt: Color(0xFF1B2330),
      border: Color(0xFF2B3545),
      textPrimary: Color(0xFFF1F5F9),
      textSecondary: Color(0xFF94A3B8),
      green: Color(0xFF22C55E),
      blue: Color(0xFF38BDF8),
      amber: Color(0xFFF59E0B),
      red: Color(0xFFEF4444),
      purple: Color(0xFFA855F7),
      onAccent: Color(0xFF06131E),
    ),
    AppThemePreset(
      id: 'daylight_clean',
      name: 'Gündüz Aydınlık',
      subtitle: 'Yüksek okunabilirlik',
      isDark: false,
      bg: Color(0xFFF1F5F9),
      surface: Color(0xFFFFFFFF),
      surfaceAlt: Color(0xFFE2E8F0),
      border: Color(0xFFCBD5E1),
      textPrimary: Color(0xFF0F172A),
      textSecondary: Color(0xFF475569),
      green: Color(0xFF15803D),
      blue: Color(0xFF0284C7),
      amber: Color(0xFFD97706),
      red: Color(0xFFDC2626),
      purple: Color(0xFF7E22CE),
      onAccent: Color(0xFFFFFFFF),
    ),
    AppThemePreset(
      id: 'obsidian_amber',
      name: 'Endüstriyel Karbon',
      subtitle: 'Yüksek kontrast',
      isDark: true,
      bg: Color(0xFF121212),
      surface: Color(0xFF1B1B1E),
      surfaceAlt: Color(0xFF26262B),
      border: Color(0xFF42424A),
      textPrimary: Color(0xFFFAFAFA),
      textSecondary: Color(0xFFA1A1AA),
      green: Color(0xFF4ADE80),
      blue: Color(0xFFF59E0B),
      amber: Color(0xFFFBBF24),
      red: Color(0xFFF87171),
      purple: Color(0xFFC084FC),
      onAccent: Color(0xFF141106),
    ),
    AppThemePreset(
      id: 'deep_teal',
      name: 'Zümrüt Operasyon',
      subtitle: '/wash ve /display ekran',
      isDark: true,
      bg: Color(0xFF071318),
      surface: Color(0xFF0E2027),
      surfaceAlt: Color(0xFF152E37),
      border: Color(0xFF244956),
      textPrimary: Color(0xFFF0FDFA),
      textSecondary: Color(0xFF99F6E4),
      green: Color(0xFF10B981),
      blue: Color(0xFF2DD4BF),
      amber: Color(0xFFF59E0B),
      red: Color(0xFFFB7185),
      purple: Color(0xFFA78BFA),
      onAccent: Color(0xFF042F2E),
    ),
    AppThemePreset(
      id: 'executive_navy',
      name: 'Kurumsal Lacivert',
      subtitle: 'Yönetim ve raporlama bilgisayarı',
      isDark: true,
      bg: Color(0xFF091426),
      surface: Color(0xFF11213A),
      surfaceAlt: Color(0xFF193052),
      border: Color(0xFF2B4975),
      textPrimary: Color(0xFFF1F5F9),
      textSecondary: Color(0xFF93C5FD),
      green: Color(0xFF34D399),
      blue: Color(0xFF60A5FA),
      amber: Color(0xFFFBBF24),
      red: Color(0xFFF87171),
      purple: Color(0xFFC084FC),
      onAccent: Color(0xFF071324),
    ),
    AppThemePreset(
      id: 'warm_residence',
      name: 'Sıcak Rezidans',
      subtitle: 'Site & rezidans gündüz paleti',
      isDark: false,
      bg: Color(0xFFF6F2EB),
      surface: Color(0xFFFFFFFF),
      surfaceAlt: Color(0xFFEDE6DA),
      border: Color(0xFFDFD5C5),
      textPrimary: Color(0xFF26221D),
      textSecondary: Color(0xFF6E655B),
      green: Color(0xFF1F7A5C),
      blue: Color(0xFF2B6CB0),
      amber: Color(0xFFC27803),
      red: Color(0xFFC53030),
      purple: Color(0xFF7B5EA7),
      onAccent: Color(0xFFFFFFFF),
    ),
    AppThemePreset(
      id: 'warm_night',
      name: 'Sıcak Gece',
      subtitle: 'Site gece vardiyası paleti',
      isDark: true,
      bg: Color(0xFF191614),
      surface: Color(0xFF231F1B),
      surfaceAlt: Color(0xFF2E2823),
      border: Color(0xFF423A33),
      textPrimary: Color(0xFFF5EFE6),
      textSecondary: Color(0xFFB5A99B),
      green: Color(0xFF34A87E),
      blue: Color(0xFF63A4E5),
      amber: Color(0xFFE5A443),
      red: Color(0xFFE06464),
      purple: Color(0xFFB197D9),
      onAccent: Color(0xFF191614),
    ),
  ];

  static AppThemePreset byId(String? id) {
    return presets.firstWhere((p) => p.id == id, orElse: () => presets.first);
  }

  static ThemeData dark() => build(presets.first);

  static ThemeData build(AppThemePreset p) {
    final base = p.isDark
        ? ThemeData.dark(useMaterial3: true)
        : ThemeData.light(useMaterial3: true);
    return base.copyWith(
      brightness: p.isDark ? Brightness.dark : Brightness.light,
      scaffoldBackgroundColor: p.bg,
      colorScheme:
          (p.isDark ? const ColorScheme.dark() : const ColorScheme.light())
              .copyWith(
                primary: p.blue,
                secondary: p.green,
                error: p.red,
                surface: p.surface,
                onPrimary: p.onAccent,
                onSecondary: p.onAccent,
                onSurface: p.textPrimary,
              ),
      iconTheme: IconThemeData(color: p.textPrimary),
      cardTheme: CardThemeData(
        color: p.surface,
        elevation: 0,
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(color: p.border),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: p.surface,
        surfaceTintColor: Colors.transparent,
        titleTextStyle: TextStyle(
          color: p.textPrimary,
          fontSize: 16,
          fontWeight: FontWeight.w800,
        ),
        contentTextStyle: TextStyle(color: p.textPrimary, fontSize: 13.5),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: p.border),
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: p.surface,
        surfaceTintColor: Colors.transparent,
        textStyle: TextStyle(color: p.textPrimary, fontSize: 13),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(10),
          side: BorderSide(color: p.border),
        ),
      ),
      tabBarTheme: TabBarThemeData(
        labelColor: p.blue,
        unselectedLabelColor: p.textSecondary,
        indicatorColor: p.blue,
        dividerColor: p.border,
      ),
      dividerTheme: DividerThemeData(color: p.border, thickness: 1, space: 1),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: p.bg,
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 12,
          vertical: 11,
        ),
        labelStyle: TextStyle(color: p.textSecondary, fontSize: 13),
        hintStyle: TextStyle(color: p.textSecondary, fontSize: 13),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: p.border),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: p.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: p.blue, width: 1.5),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(8),
          borderSide: BorderSide(color: p.red),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: p.blue,
          foregroundColor: p.onAccent,
          elevation: 0,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          textStyle: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: p.textPrimary,
          side: BorderSide(color: p.border),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: p.blue,
          textStyle: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
        ),
      ),
      dataTableTheme: DataTableThemeData(
        headingRowColor: WidgetStateProperty.all(p.surfaceAlt),
        dataRowColor: WidgetStateProperty.all(p.surface),
        headingTextStyle: TextStyle(
          color: p.textSecondary,
          fontWeight: FontWeight.w700,
          fontSize: 12,
        ),
        dataTextStyle: TextStyle(color: p.textPrimary, fontSize: 13),
        dividerThickness: 1,
        columnSpacing: 20,
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: p.surfaceAlt,
        contentTextStyle: TextStyle(color: p.textPrimary, fontSize: 13),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: BorderSide(color: p.border),
        ),
      ),
    );
  }
}

class AppColors {
  static AppThemePreset _active = AppTheme.presets.first;

  static void apply(AppThemePreset preset) {
    _active = preset;
  }

  static bool get isDark => _active.isDark;
  static Color get bg => _active.bg;
  static Color get surface => _active.surface;
  static Color get surfaceAlt => _active.surfaceAlt;
  static Color get border => _active.border;
  static Color get textPrimary => _active.textPrimary;
  static Color get textSecondary => _active.textSecondary;
  static Color get green => _active.green;
  static Color get blue => _active.blue;
  static Color get amber => _active.amber;
  static Color get red => _active.red;
  static Color get purple => _active.purple;
  static Color get onAccent => _active.onAccent;
}
