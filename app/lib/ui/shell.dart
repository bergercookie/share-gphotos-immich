import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../data/app_state.dart';
import '../data/version.dart';
import '../theme/theme.dart';
import 'controls.dart';
import 'crease.dart';
import 'icons.dart';
import 'page.dart';

const _places = [
  (path: '/pairs', glyph: Glyph.pairs, label: 'Pairs'),
  (path: '/share', glyph: Glyph.share, label: 'Share'),
  (path: '/activity', glyph: Glyph.activity, label: 'Activity'),
  (path: '/settings', glyph: Glyph.settings, label: 'Settings'),
];

/// Navigation around the main screens: a rail at the side, or a bar below.
class Shell extends StatelessWidget {
  const Shell({super.key, required this.location, required this.child});

  final String location;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= Shape.sideNavigation;
    final app = AppScope.of(context);
    final attention = app.phase == Phase.signedIn && app.status.failed + app.status.waiting > 0;
    final items = [
      for (final place in _places)
        _NavItem(
          glyph: place.glyph,
          label: place.label,
          wide: wide,
          selected: location.startsWith(place.path),
          marked: attention && place.path == '/activity',
          onTap: () => context.go(place.path),
        ),
    ];
    if (wide) {
      return Row(
        children: [
          _Rail(items: items),
          Expanded(child: child),
        ],
      );
    }
    return Column(
      children: [
        Expanded(
          child: MediaQuery.removePadding(context: context, removeBottom: true, child: child),
        ),
        CustomPaint(
          painter: _BarPainter(context.palette.rail),
          child: SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.only(top: Space.s),
              child: Row(children: [for (final i in items) Expanded(child: i)]),
            ),
          ),
        ),
      ],
    );
  }
}

/// The phone's navigation bar, whose top edge dips like a folded card.
class _BarPainter extends CustomPainter {
  const _BarPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) => canvas.drawPath(
    Path()
      ..lineTo(size.width / 2, Shape.creasePressed)
      ..lineTo(size.width, 0)
      ..lineTo(size.width, size.height)
      ..lineTo(0, size.height),
    Paint()..color = color,
  );

  @override
  bool shouldRepaint(_BarPainter old) => old.color != color;
}

class _Rail extends StatelessWidget {
  const _Rail({required this.items});

  final List<Widget> items;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Container(
      width: Shape.rail,
      color: p.rail,
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(Space.xl, Space.xxl + 4, Space.xl, Space.xxl),
              child: Wordmark(color: p.onRail, size: 30),
            ),
            ...items,
            const Spacer(),
            Padding(
              padding: const EdgeInsets.all(Space.xl),
              child: Text('Version $appVersion', style: context.type.small.copyWith(color: p.onRailSoft)),
            ),
          ],
        ),
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  const _NavItem({
    required this.glyph,
    required this.label,
    required this.wide,
    required this.selected,
    required this.marked,
    required this.onTap,
  });

  final Glyph glyph;
  final String label;
  final bool wide, selected, marked;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Tappable(
      label: marked ? '$label, needs attention' : label,
      selected: selected,
      ringColor: p.onRail,
      onTap: onTap,
      builder: (context, hovered, _) {
        final color = selected || hovered ? p.onRail : p.onRailSoft;
        final icon = Stack(
          clipBehavior: Clip.none,
          children: [
            GlyphIcon(glyph, color: color, size: wide ? 21 : 24),
            if (marked) Positioned(right: -7, top: -4, child: Container(width: 10, height: 10, color: p.tape)),
          ],
        );
        if (wide) {
          return Container(
            height: 50,
            padding: const EdgeInsets.symmetric(horizontal: Space.xl),
            color: selected ? p.railActive : null,
            child: Row(
              children: [
                icon,
                const SizedBox(width: Space.m + 2),
                Text(label, style: context.type.strong.copyWith(color: color)),
              ],
            ),
          );
        }
        return Padding(
          padding: const EdgeInsets.only(top: Space.m, bottom: Space.s),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              icon,
              const SizedBox(height: 5),
              Text(label, style: context.type.smallStrong.copyWith(color: color)),
              const SizedBox(height: 5),
              Container(height: 3, width: 28, color: selected ? p.onRail : Colors.transparent),
            ],
          ),
        );
      },
    );
  }
}

/// Shown while the app looks for its server, and when it cannot find it.
class StartingScreen extends StatelessWidget {
  const StartingScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    return SafeArea(
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(Space.xl),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 420),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Wordmark(size: 44),
                const SizedBox(height: Space.xxl),
                if (app.phase == Phase.unreachable)
                  Note(app.problem, kind: NoteKind.error, action: 'Try again', onAction: app.start)
                else
                  const Working(size: 34),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class NotFoundScreen extends StatelessWidget {
  const NotFoundScreen({super.key});

  @override
  Widget build(BuildContext context) => PageBody(
    title: 'Nothing here',
    intro: 'This address does not lead to a page.',
    children: [
      Align(
        alignment: Alignment.centerLeft,
        child: PlainButton('Go to your pairs', onTap: () => context.go('/pairs')),
      ),
    ],
  );
}
