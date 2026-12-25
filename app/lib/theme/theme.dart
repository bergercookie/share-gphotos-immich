import 'package:material_ui/material_ui.dart';

import 'tokens.dart';
import 'type.dart';

export 'tokens.dart';
export 'type.dart';

extension ThemeOf on BuildContext {
  Palette get palette => Theme.of(this).extension<Palette>()!;
  TypeScale get type => TypeScale(palette);
}

/// Builds the framework theme from our tokens. Material widgets appear only
/// as building blocks (text input, menus of the text input), never as the look.
ThemeData buildTheme(Palette p) {
  final type = TypeScale(p);
  OutlineInputBorder border(Color c, [double w = Shape.stroke]) => OutlineInputBorder(
    borderRadius: Shape.corner,
    borderSide: BorderSide(color: c, width: w),
  );
  return ThemeData(
    brightness: p.brightness,
    fontFamily: TypeScale.text,
    fontFamilyFallback: TypeScale.fallback,
    scaffoldBackgroundColor: p.board,
    canvasColor: p.sheet,
    splashFactory: NoSplash.splashFactory,
    highlightColor: Colors.transparent,
    hoverColor: Colors.transparent,
    colorScheme: ColorScheme(
      brightness: p.brightness,
      primary: p.blue,
      onPrimary: p.onBlue,
      secondary: p.blue,
      onSecondary: p.onBlue,
      error: p.wax,
      onError: p.sheet,
      surface: p.sheet,
      onSurface: p.ink,
      outline: p.rule,
    ),
    textTheme: TextTheme(bodyLarge: type.body, bodyMedium: type.body, bodySmall: type.small, titleMedium: type.body),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: p.blue,
      selectionColor: p.blue.withValues(alpha: 0.28),
      selectionHandleColor: p.blue,
    ),
    inputDecorationTheme: InputDecorationThemeData(
      filled: true,
      fillColor: p.sheet,
      hoverColor: Colors.transparent,
      hintStyle: type.body.copyWith(color: p.inkSoft),
      errorStyle: type.small.copyWith(color: p.wax),
      errorMaxLines: 4,
      contentPadding: const EdgeInsets.symmetric(horizontal: Space.l, vertical: 15),
      enabledBorder: border(p.inkSoft),
      focusedBorder: border(p.blue, 2.5),
      errorBorder: border(p.wax),
      focusedErrorBorder: border(p.wax, 2.5),
    ),
    extensions: [p],
  );
}
