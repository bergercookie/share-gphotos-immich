import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/app_state.dart';
import '../../data/library.dart';
import '../../data/models.dart';
import '../../theme/theme.dart';
import '../../ui/controls.dart';
import '../../ui/crease.dart';
import '../../ui/icons.dart';
import '../../ui/page.dart';

String photos(int n) => n == 1 ? '1 photo' : '$n photos';

/// How many photos of a pair are in which state.
class PairCounts {
  PairCounts(Library library, Pair pair) {
    for (final i in library.of(pair.id)) {
      total++;
      if (i.failed) failed++;
      if (i.pending) pending++;
      if (i.waiting) waiting++;
    }
  }

  int total = 0, failed = 0, pending = 0, waiting = 0;
}

/// One line on how a pair is doing.
String pairSummary(Library library, Pair p) {
  final c = PairCounts(library, p);
  if (c.failed > 0) return '${photos(c.failed)} could not be delivered';
  if (p.problem.isNotEmpty) return p.problem;
  if (c.waiting > 0) return '${photos(c.waiting)} to add in Google Photos';
  if (c.pending > 0) return '${photos(c.pending)} on the way';
  if (p.comparing) return 'Comparing albums';
  if (c.total == 0) return 'Nothing shared yet';
  return c.total == 1 ? '1 photo, up to date' : '${c.total} photos, up to date';
}

class PairsScreen extends StatelessWidget {
  const PairsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final pairs = app.pairs;
    return PageBody(
      title: 'Pairs',
      onRefresh: () => app.compareAll(force: true),
      trailing: pairs.isEmpty
          ? null
          : PlainButton('Pair two albums', glyph: Glyph.plus, onTap: () => context.go('/pairs/new')),
      children: [
        const ConnectionNotes(),
        if (pairs.isEmpty)
          EmptyState(
            title: 'No albums are paired yet',
            text: 'Pair an Immich album with a Google Photos album. Then share photos once, and they go to both.',
            action: FoldButton('Pair two albums', onTap: () => context.go('/pairs/new')),
          )
        else
          LayoutBuilder(
            builder: (context, box) {
              final columns = (box.maxWidth / 330).floor().clamp(1, 3);
              const gap = Space.xl;
              final width = (box.maxWidth - gap * (columns - 1)) / columns;
              return Wrap(
                spacing: gap,
                runSpacing: Space.xxl,
                children: [
                  for (final p in pairs)
                    SizedBox(
                      width: width,
                      child: _PairCard(pair: p),
                    ),
                ],
              );
            },
          ),
      ],
    );
  }
}

class _PairCard extends StatelessWidget {
  const _PairCard({required this.pair});

  final Pair pair;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final type = context.type;
    final app = AppScope.of(context);
    final counts = PairCounts(app.library, pair);
    final trouble = counts.failed > 0 || pair.problem.isNotEmpty;
    final summary = pairSummary(app.library, pair);
    return Tappable(
      label: '${pair.name}. $summary',
      onTap: () => context.go('/pairs/${pair.id}'),
      builder: (context, hovered, pressed) => AnimatedSlide(
        duration: Motion.quick(context),
        offset: hovered && !pressed && !Motion.reduced(context) ? const Offset(0, -0.012) : Offset.zero,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Diptych(image: app.cover(pair)),
            const SizedBox(height: Space.s),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: _side(context, 'Immich', pair.immichName)),
                const SizedBox(width: Space.l),
                Expanded(child: _side(context, 'Google Photos', pair.googleName)),
              ],
            ),
            const SizedBox(height: Space.s),
            Align(
              alignment: Alignment.centerLeft,
              child: counts.waiting > 0 && !trouble
                  ? Container(
                      color: p.tape,
                      padding: const EdgeInsets.symmetric(horizontal: Space.s, vertical: 3),
                      child: Text(summary, style: type.smallStrong.copyWith(color: p.onTape)),
                    )
                  : Text(summary, style: trouble ? type.smallStrong.copyWith(color: p.wax) : type.small),
            ),
          ],
        ),
      ),
    );
  }

  Widget _side(BuildContext context, String service, String album) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(service, style: context.type.small),
      Text(album, style: context.type.name, maxLines: 2, overflow: TextOverflow.ellipsis),
    ],
  );
}

/// Problems that only the owner can fix.
class ConnectionNotes extends StatelessWidget {
  const ConnectionNotes({super.key});

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    void settings() => context.go('/settings');
    final needsGoogle = !app.googleConnected && app.pairs.any((p) => !p.handoff);
    final notes = [
      if (app.problem.isNotEmpty)
        Note(app.problem, kind: NoteKind.error, action: 'Close', onAction: () => app.setProblem('')),
      if (app.immichProblem.isNotEmpty)
        Note(app.immichProblem, kind: NoteKind.error, action: 'Fix it', onAction: settings),
      if (needsGoogle || app.googleProblem.isNotEmpty)
        Note(
          needsGoogle ? 'Google Photos is not connected, so its albums are not filled.' : app.googleProblem,
          kind: NoteKind.error,
          action: 'Fix it',
          onAction: settings,
        ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final n in notes) ...[n, const SizedBox(height: Space.l)],
      ],
    );
  }
}
