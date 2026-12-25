import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../data/models.dart';
import '../theme/theme.dart';
import 'icons.dart';

/// The outline of a folded card: both long edges dip in the centre.
Path creasePath(Rect r, double depth) => Path()
  ..moveTo(r.left, r.top)
  ..lineTo(r.center.dx, r.top + depth)
  ..lineTo(r.right, r.top)
  ..lineTo(r.right, r.bottom - depth)
  ..lineTo(r.center.dx, r.bottom)
  ..lineTo(r.left, r.bottom - depth)
  ..close();

/// Paints a folded card with one colour on each side.
class CreasePainter extends CustomPainter {
  const CreasePainter({required this.left, required this.right, required this.depth, this.outline});

  final Color left, right;
  final double depth;
  final Color? outline;

  @override
  void paint(Canvas canvas, Size size) {
    final r = Offset.zero & size;
    final path = creasePath(r, depth);
    canvas
      ..save()
      ..clipPath(path)
      ..drawRect(Rect.fromLTRB(0, 0, size.width / 2, size.height), Paint()..color = left)
      ..drawRect(Rect.fromLTRB(size.width / 2, 0, size.width, size.height), Paint()..color = right)
      ..restore();
    if (outline case final c?) {
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = Shape.stroke
          ..color = c,
      );
    }
  }

  @override
  bool shouldRepaint(CreasePainter old) =>
      old.left != left || old.right != right || old.depth != depth || old.outline != outline;
}

/// A photo across the fold: a cyanotype on the left, natural on the right.
class Diptych extends StatelessWidget {
  const Diptych({super.key, this.image, this.aspect = 1.6, this.label});

  final ImageProvider? image;
  final double aspect;
  final String? label;

  static List<double> _cyanotype() {
    List<double> row(double lo, double hi) => [
      for (final weight in const [0.299, 0.587, 0.114]) weight * (hi - lo),
      0,
      lo * 255,
    ];
    const lo = Palette.cyanDark, hi = Palette.cyanLight;
    return [...row(lo.r, hi.r), ...row(lo.g, hi.g), ...row(lo.b, hi.b), 0, 0, 0, 1, 0];
  }

  static final _filter = ColorFilter.matrix(_cyanotype());

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Semantics(
      label: label,
      image: label != null,
      child: AspectRatio(
        aspectRatio: aspect,
        child: LayoutBuilder(
          builder: (context, box) {
            final w = box.maxWidth, h = box.maxHeight;
            final depth = w * 0.035;
            Widget half({required bool left}) {
              final stand = DecoratedBox(
                decoration: BoxDecoration(color: left ? Palette.cyanDark : p.sheet),
                child: Center(
                  child: GlyphIcon(Glyph.photo, size: h * 0.2, color: left ? Palette.cyanLight : p.inkSoft),
                ),
              );
              Widget face = stand;
              if (image case final image?) {
                face = OverflowBox(
                  alignment: left ? Alignment.centerLeft : Alignment.centerRight,
                  maxWidth: w,
                  minWidth: w,
                  child: Image(
                    image: image,
                    width: w,
                    height: h,
                    fit: BoxFit.cover,
                    gaplessPlayback: true,
                    excludeFromSemantics: true,
                    errorBuilder: (_, _, _) => Row(
                      children: [
                        for (final _ in const [0, 1])
                          Expanded(
                            child: SizedBox(height: h, child: stand),
                          ),
                      ],
                    ),
                  ),
                );
                if (left) face = ColorFiltered(colorFilter: _filter, child: face);
              }
              return Positioned(
                left: left ? 0 : w / 2,
                top: left ? 0 : depth,
                width: w / 2,
                height: h - depth,
                child: Transform(
                  transform: Matrix4.skewY(math.atan(depth / (w / 2)) * (left ? 1 : -1)),
                  child: ClipRect(
                    child: DecoratedBox(
                      position: DecorationPosition.foreground,
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: left ? Alignment.centerRight : Alignment.centerLeft,
                          end: left ? Alignment.centerLeft : Alignment.centerRight,
                          colors: [
                            Palette.cyanDark.withValues(alpha: left ? 0.42 : 0.22),
                            Palette.cyanDark.withValues(alpha: 0),
                          ],
                          stops: const [0, 0.32],
                        ),
                      ),
                      child: face,
                    ),
                  ),
                ),
              );
            }

            return Stack(clipBehavior: Clip.none, children: [half(left: true), half(left: false)]);
          },
        ),
      ),
    );
  }
}

/// A tiny folded card that shows how far a photo got on each side.
class StateGlyph extends StatelessWidget {
  const StateGlyph({super.key, required this.immich, required this.google, this.width = 38});

  final DeliveryState immich, google;
  final double width;

  @override
  Widget build(BuildContext context) => Semantics(
    label: 'Immich: ${immich.label}. Google Photos: ${google.label}.',
    child: CustomPaint(size: Size(width, width * 0.72), painter: _StatePainter(immich, google, context.palette)),
  );
}

class _StatePainter extends CustomPainter {
  const _StatePainter(this.immich, this.google, this.palette);

  final DeliveryState immich, google;
  final Palette palette;

  @override
  void paint(Canvas canvas, Size size) {
    final path = creasePath(Offset.zero & size, size.width * 0.11);
    canvas
      ..save()
      ..clipPath(path);
    _half(canvas, Rect.fromLTRB(0, 0, size.width / 2, size.height), immich);
    _half(canvas, Rect.fromLTRB(size.width / 2, 0, size.width, size.height), google);
    canvas.restore();
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = Shape.stroke
      ..color = palette.ink;
    canvas
      ..drawPath(path, line)
      ..drawLine(Offset(size.width / 2, size.width * 0.11), Offset(size.width / 2, size.height), line);
  }

  void _half(Canvas canvas, Rect r, DeliveryState state) {
    final fill = switch (state) {
      DeliveryState.done => palette.blue,
      DeliveryState.failed => palette.wax,
      DeliveryState.manual => palette.tape,
      DeliveryState.pending || DeliveryState.skipped => palette.sheet,
    };
    canvas.drawRect(r, Paint()..color = fill);
    if (state == DeliveryState.pending) {
      final hatch = Paint()
        ..color = palette.blue
        ..strokeWidth = 1.5;
      canvas
        ..save()
        ..clipRect(r);
      for (var x = r.left - r.height; x < r.right; x += 4.5) {
        canvas.drawLine(Offset(x, r.bottom), Offset(x + r.height, r.top), hatch);
      }
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_StatePainter old) => old.immich != immich || old.google != google || old.palette != palette;
}

/// The name with its folded print.
class Wordmark extends StatelessWidget {
  const Wordmark({super.key, this.color, this.size = 34});

  final Color? color;
  final double size;

  @override
  Widget build(BuildContext context) {
    final c = color ?? context.palette.ink;
    return Semantics(
      label: 'share-gphotos-immich',
      excludeSemantics: true,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.centerLeft,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            CustomPaint(
              size: Size(size * 1.12, size * 0.82),
              painter: CreasePainter(left: c, right: Colors.transparent, depth: size * 0.13, outline: c),
            ),
            SizedBox(width: size * 0.3),
            Text(
              'share-gphotos-immich',
              style: context.type.title.copyWith(color: c, fontSize: size, height: 1),
            ),
          ],
        ),
      ),
    );
  }
}
