import 'package:material_ui/material_ui.dart';

/// The colours of the app. See docs/design.md for what each one means.
class Palette extends ThemeExtension<Palette> {
  const Palette({
    required this.brightness,
    required this.board,
    required this.sheet,
    required this.ink,
    required this.inkSoft,
    required this.rule,
    required this.blue,
    required this.blueLit,
    required this.onBlue,
    required this.rail,
    required this.onRail,
    required this.onRailSoft,
    required this.railActive,
    required this.wax,
    required this.waxWash,
    required this.tape,
    required this.onTape,
  });

  final Brightness brightness;
  final Color board, sheet, ink, inkSoft, rule;
  final Color blue, blueLit, onBlue;
  final Color rail, onRail, onRailSoft, railActive;
  final Color wax, waxWash, tape, onTape;

  /// The two ends of the cyanotype print, the same in both themes.
  static const cyanDark = Color(0xFF06243D);
  static const cyanLight = Color(0xFFDDEBF3);

  static const light = Palette(
    brightness: Brightness.light,
    board: Color(0xFFDEE6EA),
    sheet: Color(0xFFF9FBFB),
    ink: Color(0xFF0A2540),
    inkSoft: Color(0xFF43607A),
    rule: Color(0xFFB5C4CE),
    blue: Color(0xFF0F4C81),
    blueLit: Color(0xFF1D639F),
    onBlue: Color(0xFFF4F9FC),
    rail: Color(0xFF0B3558),
    onRail: Color(0xFFF1F7FA),
    onRailSoft: Color(0xFFA9C6DA),
    railActive: Color(0xFF17507F),
    wax: Color(0xFFB5341A),
    waxWash: Color(0xFFF6DFD8),
    tape: Color(0xFFF3CF5E),
    onTape: Color(0xFF332600),
  );

  static const dark = Palette(
    brightness: Brightness.dark,
    board: Color(0xFF071726),
    sheet: Color(0xFF0E2740),
    ink: Color(0xFFE1ECF3),
    inkSoft: Color(0xFF9AB4C7),
    rule: Color(0xFF28486A),
    blue: Color(0xFF8DC6EE),
    blueLit: Color(0xFFA9D6F5),
    onBlue: Color(0xFF06213A),
    rail: Color(0xFF0A1F34),
    onRail: Color(0xFFE1ECF3),
    onRailSoft: Color(0xFF8FACC2),
    railActive: Color(0xFF173A5B),
    wax: Color(0xFFFF9478),
    waxWash: Color(0xFF3B2220),
    tape: Color(0xFFE9C45C),
    onTape: Color(0xFF2A1E00),
  );

  @override
  Palette copyWith() => this;

  @override
  Palette lerp(Palette? other, double t) => other == null || t < 0.5 ? this : other;
}

/// Spacing steps.
abstract final class Space {
  static const double xs = 4, s = 8, m = 12, l = 16, xl = 24, xxl = 32, huge = 48;
}

/// Corners, strokes and sizes.
abstract final class Shape {
  static const double stroke = 1.5;
  static const double creaseSmall = 4, creasePressed = 8;
  static const double control = 52, icon = 22;
  static const double rail = 232, reading = 640, wide = 1080;
  static const corner = BorderRadius.all(Radius.circular(2));

  /// From this width on, navigation sits at the side.
  static const double sideNavigation = 840;
}

/// How long things move.
abstract final class Motion {
  static const _quick = Duration(milliseconds: 120);
  static const _page = Duration(milliseconds: 240);

  static bool reduced(BuildContext context) => MediaQuery.maybeDisableAnimationsOf(context) ?? false;
  static Duration quick(BuildContext context) => reduced(context) ? Duration.zero : _quick;
  static Duration page(BuildContext context) => reduced(context) ? Duration.zero : _page;

  static const curve = Curves.easeOutCubic;
}
