import 'package:flutter/material.dart';

/// Figma「鹿事故防止アプリ」のデザイントークン（ダーク／ライト）。
@immutable
class ShikaColors extends ThemeExtension<ShikaColors> {
  const ShikaColors({
    required this.ink,
    required this.muted,
    required this.lime,
    required this.edge,
    required this.amber,
    required this.background,
    required this.card,
    required this.selectedBg,
    required this.selectedBorder,
    required this.selectedFg,
    required this.rowSelected,
    required this.weatherGradient,
    required this.riskBorder,
    required this.riskGradient,
    required this.riskText,
    required this.riskArt,
    required this.riskRing,
    required this.mapPanel,
    required this.mapPanelBorder,
    required this.alertBg,
    required this.alertBorder,
    required this.alertFg,
    required this.softButtonBg,
    required this.cloudFill,
    required this.cloudStroke,
  });

  final Color ink;
  final Color muted;
  final Color lime;
  final Color edge;
  final Color amber;
  final Color background;
  final Color card;
  final Color selectedBg;
  final Color selectedBorder;
  final Color selectedFg;
  final Color rowSelected;
  final List<Color> weatherGradient;
  final Color riskBorder;
  final List<Color> riskGradient;
  final Color riskText;
  final Color riskArt;
  final Color riskRing;
  final Color mapPanel;
  final Color mapPanelBorder;
  final Color alertBg;
  final Color alertBorder;
  final Color alertFg;
  final Color softButtonBg;
  final Color cloudFill;
  final Color cloudStroke;

  /// 主ボタン（走行開始）の文字色。テーマによらず同じ。
  static const primaryFg = Color(0xFF172314);
  static const urgentBg = Color(0xFFFFC376);
  static const urgentBorder = Color(0xFFFFD393);
  static const urgentFg = Color(0xFF301D12);

  static const dark = ShikaColors(
    ink: Color(0xFFF1F3ED),
    muted: Color(0xFFB6BEB4),
    lime: Color(0xFFC4EF88),
    edge: Color(0xFF36423A),
    amber: Color(0xFFFFC376),
    background: Color(0xFF171E19),
    card: Color(0xFF202923),
    selectedBg: Color(0xFF34472E),
    selectedBorder: Color(0xFF6B8855),
    selectedFg: Color(0xFFC4EF88),
    rowSelected: Color(0xFF28342B),
    weatherGradient: [Color(0xFF252F28), Color(0xFF202923)],
    riskBorder: Color(0xFF765337),
    riskGradient: [Color(0xFF3B2A1D), Color(0xFF3B2B20), Color(0xFF4A3422)],
    riskText: Color(0xFFF1D6B4),
    riskArt: Color(0xFFB17B48),
    riskRing: Color(0xFF865D37),
    mapPanel: Color(0xFF19221C),
    mapPanelBorder: Color(0xFF46554A),
    alertBg: Color(0xFF3B2B1E),
    alertBorder: Color(0xFFB78145),
    alertFg: Color(0xFFFFD49A),
    softButtonBg: Color(0xFF263128),
    cloudFill: Color(0xFF354039),
    cloudStroke: Color(0xFFBCC9B9),
  );

  static const light = ShikaColors(
    ink: Color(0xFF20251F),
    muted: Color(0xFF626B62),
    lime: Color(0xFF436C20),
    edge: Color(0xFFCCD5C9),
    amber: Color(0xFF965517),
    background: Color(0xFFF2F5EF),
    card: Color(0xFFFFFFFF),
    selectedBg: Color(0xFFDFEECF),
    selectedBorder: Color(0xFF78965E),
    selectedFg: Color(0xFF355C16),
    rowSelected: Color(0xFFEEF4E9),
    weatherGradient: [Color(0xFFFFFFFF), Color(0xFFEDF3EA)],
    riskBorder: Color(0xFFD79A55),
    riskGradient: [Color(0xFFFFF2DE), Color(0xFFFAE8CF), Color(0xFFFAE8CF)],
    riskText: Color(0xFF704820),
    riskArt: Color(0x8CCC8B48),
    riskRing: Color(0x8CDFA96D),
    mapPanel: Color(0xFFFBFDF9),
    mapPanelBorder: Color(0xFFCCD5C9),
    alertBg: Color(0xFFFFF0DA),
    alertBorder: Color(0xFFBD7B36),
    alertFg: Color(0xFF6D3D12),
    softButtonBg: Color(0xFFE7F0DF),
    cloudFill: Color(0xFFD9E2D7),
    cloudStroke: Color(0xFF657064),
  );

  /// 地図に重ねるパネルの影。
  Color get panelShadow => identical(this, light) ? const Color(0x281E2B20) : const Color(0x700A120E);

  /// 走行開始ボタンの背景。ライトでもデザインどおり明るい黄緑のまま。
  Color get primaryBg => const Color(0xFFC4EF88);

  @override
  ShikaColors copyWith() => this;

  @override
  ShikaColors lerp(ShikaColors? other, double t) => t < 0.5 || other == null ? this : other;
}

extension ShikaColorsX on BuildContext {
  ShikaColors get shika => Theme.of(this).extension<ShikaColors>()!;
}

/// 同梱の日本語フォント（pubspec.yaml の fonts）。端末の既定フォントだと
/// 「図」「突」などが中国語の字形になることがあるため、アプリ全体で使う（#38）。
const appFontFamily = 'NotoSansJP';

ThemeData buildTheme(Brightness brightness) {
  final c = brightness == Brightness.dark ? ShikaColors.dark : ShikaColors.light;
  final scheme = ColorScheme.fromSeed(
    seedColor: const Color(0xFFC4EF88),
    brightness: brightness,
  ).copyWith(
    primary: c.lime,
    onPrimary: brightness == Brightness.dark ? ShikaColors.primaryFg : Colors.white,
    surface: c.background,
    onSurface: c.ink,
    onSurfaceVariant: c.muted,
    surfaceContainerLow: c.card,
    surfaceContainer: c.card,
    surfaceContainerHigh: c.card,
    outline: c.edge,
    outlineVariant: c.edge,
    tertiaryContainer: c.alertBg,
    onTertiaryContainer: c.alertFg,
  );
  final base = ThemeData(colorScheme: scheme, brightness: brightness, fontFamily: appFontFamily);
  return base.copyWith(
    scaffoldBackgroundColor: c.background,
    extensions: [c],
    textTheme: base.textTheme.apply(bodyColor: c.ink, displayColor: c.ink),
    dividerTheme: DividerThemeData(color: c.edge, space: 1, thickness: 1),
    appBarTheme: AppBarTheme(
      backgroundColor: c.background,
      foregroundColor: c.ink,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: Border(bottom: BorderSide(color: c.edge)),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: c.card,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        side: BorderSide(color: c.edge),
      ),
      showDragHandle: true,
      dragHandleColor: const Color(0xFF677367),
      dragHandleSize: const Size(36, 4),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: c.card,
      surfaceTintColor: Colors.transparent,
      indicatorColor: c.selectedBg,
      indicatorShape: const StadiumBorder(),
      height: 68,
      labelTextStyle: WidgetStateProperty.resolveWith(
        (s) => TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: s.contains(WidgetState.selected) ? c.ink : c.muted,
        ),
      ),
      iconTheme: WidgetStateProperty.resolveWith(
        (s) => IconThemeData(
          size: 21,
          color: s.contains(WidgetState.selected) ? c.selectedFg : c.muted,
        ),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: c.edge),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: c.edge),
      ),
      isDense: true,
    ),
  );
}
