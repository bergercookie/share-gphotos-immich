import 'package:material_ui/material_ui.dart';

import 'tokens.dart';

/// The text styles of the app.
class TypeScale {
  const TypeScale(this.palette);

  final Palette palette;

  static const display = 'Sofia Sans Extra Condensed';
  static const text = 'Commissioner';
  static const fallback = ['Noto Emoji'];

  TextStyle _display(double size, double height) => TextStyle(
    fontFamily: display,
    fontFamilyFallback: fallback,
    fontWeight: FontWeight.w800,
    fontSize: size,
    height: height,
    letterSpacing: 0.1,
    color: palette.ink,
  );

  TextStyle _text(double size, double height, {bool strong = false, Color? color}) => TextStyle(
    fontFamily: text,
    fontFamilyFallback: fallback,
    fontWeight: strong ? FontWeight.w600 : FontWeight.w400,
    fontSize: size,
    height: height,
    leadingDistribution: TextLeadingDistribution.even,
    color: color ?? palette.ink,
  );

  TextStyle get cover => _display(90, 0.94);
  TextStyle get poster => _display(60, 0.94);
  TextStyle get title => _display(44, 1);
  TextStyle get heading => _display(29, 1.08);
  TextStyle get name => _display(24, 1.1);

  TextStyle get body => _text(16, 1.5);
  TextStyle get strong => _text(16, 1.4, strong: true);
  TextStyle get soft => _text(15, 1.5, color: palette.inkSoft);
  TextStyle get small => _text(13.5, 1.4, color: palette.inkSoft);
  TextStyle get smallStrong => _text(13.5, 1.4, strong: true);
}
