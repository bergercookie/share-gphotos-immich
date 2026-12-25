import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../theme/theme.dart';

/// Our own icons, drawn on a 24 px grid. In the path notation, M and L move
/// and draw, Q curves, Z closes, O is a circle (x y r) and A an arc
/// (x y r start sweep, in degrees).
enum Glyph {
  pairs('M3 5 L12 8 L21 5 L21 16 L12 19 L3 16 Z M12 8 L12 19'),
  share('M12 16 L12 4 M7 9 L12 4 L17 9 M4 14 L4 20 L20 20 L20 14'),
  activity('M3 6 L15 6 M3 12 L21 12 M3 18 L10 18'),
  settings('M3 7 L12.5 7 M17.5 7 L21 7 O 15 7 2.5 M3 17 L6.5 17 M11.5 17 L21 17 O 9 17 2.5'),
  plus('M12 4 L12 20 M4 12 L20 12'),
  check('M4 12.5 L9.5 18 L20 6.5'),
  close('M5 5 L19 19 M19 5 L5 19'),
  back('M14.5 5 L7.5 12 L14.5 19'),
  forward('M9.5 5 L16.5 12 L9.5 19'),
  external('M10 5 L5 5 L5 19 L19 19 L19 14 M14 5 L19 5 L19 10 M19 5 L11 13'),
  refresh('A 12 12 8 -40 310 M20.5 3.5 L18.5 7.5 L14.5 6.5'),
  copy('M9 9 L20 9 L20 20 L9 20 Z M4 15 L4 4 L15 4'),
  eye('M2 12 Q12 2.5 22 12 Q12 21.5 2 12 Z O 12 12 3'),
  eyeOff('M2 12 Q12 2.5 22 12 Q12 21.5 2 12 Z O 12 12 3 M4 20 L20 4'),
  photo('M3 5 L21 5 L21 19 L3 19 Z M3 16 L9 10 L13.5 14.5 L16.5 11.5 L21 16'),
  video('M3 6 L15 6 L15 18 L3 18 Z M15 11 L21 7.5 L21 16.5 L15 13'),
  phone('M7 3 L17 3 L17 21 L7 21 Z M10.5 18 L13.5 18'),
  alert('M12 4 L21.5 20 L2.5 20 Z M12 10 L12 14.5 M12 16.6 L12 17.6'),
  logout('M10 4 L4 4 L4 20 L10 20 M9 12 L20 12 M16 8 L20 12 L16 16'),
  link('M10 7 L4 7 L4 17 L10 17 M14 7 L20 7 L20 17 L14 17 M8 12 L16 12');

  const Glyph(this.path);
  final String path;
}

class GlyphIcon extends StatelessWidget {
  const GlyphIcon(this.glyph, {super.key, this.size = Shape.icon, this.color});

  final Glyph glyph;
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: CustomPaint(size: Size.square(size), painter: _GlyphPainter(glyph, color ?? context.palette.ink)),
  );
}

class _GlyphPainter extends CustomPainter {
  const _GlyphPainter(this.glyph, this.color);

  final Glyph glyph;
  final Color color;

  static final _cache = <Glyph, Path>{};

  static Path _parse(String source) {
    final tokens = source.replaceAllMapped(RegExp('[A-Z]'), (m) => ' ${m[0]} ').trim().split(RegExp(r'\s+'));
    final path = Path();
    var i = 0;
    double next() => double.parse(tokens[i++]);
    while (i < tokens.length) {
      switch (tokens[i++]) {
        case 'M':
          path.moveTo(next(), next());
        case 'L':
          path.lineTo(next(), next());
        case 'Q':
          path.quadraticBezierTo(next(), next(), next(), next());
        case 'Z':
          path.close();
        case 'O':
          path.addOval(Rect.fromCircle(center: Offset(next(), next()), radius: next()));
        case 'A':
          final circle = Rect.fromCircle(center: Offset(next(), next()), radius: next());
          path.addArc(circle, next() * math.pi / 180, next() * math.pi / 180);
        case final other:
          throw FormatException('Unknown command $other in icon', source);
      }
    }
    return path;
  }

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 24);
    canvas.drawPath(
      _cache[glyph] ??= _parse(glyph.path),
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.9
        ..strokeJoin = StrokeJoin.miter,
    );
  }

  @override
  bool shouldRepaint(_GlyphPainter old) => old.glyph != glyph || old.color != color;
}
