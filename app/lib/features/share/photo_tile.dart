import 'package:material_ui/material_ui.dart';

import '../../theme/theme.dart';
import '../../ui/icons.dart';

/// A small square picture, with a stand-in for videos and unreadable formats.
class PhotoTile extends StatelessWidget {
  const PhotoTile({
    super.key,
    required this.name,
    required this.isVideo,
    this.image,
    this.size = 88,
    this.dimmed = false,
  });

  final String name;
  final bool isVideo, dimmed;
  final ImageProvider? image;
  final double size;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final stand = ColoredBox(
      color: p.rail,
      child: Center(
        child: GlyphIcon(isVideo ? Glyph.video : Glyph.photo, color: p.onRailSoft, size: size * 0.36),
      ),
    );
    return Semantics(
      label: name,
      image: true,
      child: SizedBox.square(
        dimension: size,
        child: Opacity(
          opacity: dimmed ? 0.45 : 1,
          child: image == null
              ? stand
              : Image(
                  image: image!,
                  fit: BoxFit.cover,
                  gaplessPlayback: true,
                  excludeFromSemantics: true,
                  errorBuilder: (_, _, _) => stand,
                ),
        ),
      ),
    );
  }
}
