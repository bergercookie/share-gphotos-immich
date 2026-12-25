import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/app_state.dart';
import '../../data/models.dart';
import '../../theme/theme.dart';
import '../../ui/controls.dart';
import '../../ui/crease.dart';
import '../../ui/icons.dart';
import '../../ui/page.dart';

String photos(int n) => n == 1 ? '1 photo' : '$n photos';

/// One line on how a pair is doing.
String pairSummary(Pair p) {
  if (p.failed > 0) return '${photos(p.failed)} could not be delivered';
  if (p.syncError.isNotEmpty) return p.syncError;
  if (p.waiting > 0) return '${photos(p.waiting)} to add in Google Photos';
  if (p.pending > 0) return '${photos(p.pending)} on the way';
  if (p.syncing) return 'Comparing albums';
  if (p.total == 0) return 'Nothing shared yet';
  return p.total == 1 ? '1 photo, up to date' : '${p.total} photos, up to date';
}

class PairsScreen extends StatelessWidget {
  const PairsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final pairs = app.status.pairs;
    return PageBody(
      title: 'Pairs',
      onRefresh: app.refresh,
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
    final trouble = pair.failed > 0 || pair.syncError.isNotEmpty;
    return Tappable(
      label: '${pair.name}. ${pairSummary(pair)}',
      onTap: () => context.go('/pairs/${pair.id}'),
      builder: (context, hovered, pressed) => AnimatedSlide(
        duration: Motion.quick(context),
        offset: hovered && !pressed && !Motion.reduced(context) ? const Offset(0, -0.012) : Offset.zero,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Diptych(image: pair.cover.isEmpty ? null : app.picture('/links/${pair.id}/cover', version: pair.cover)),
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
              child: pair.waiting > 0 && !trouble
                  ? Container(
                      color: p.tape,
                      padding: const EdgeInsets.symmetric(horizontal: Space.s, vertical: 3),
                      child: Text(pairSummary(pair), style: type.smallStrong.copyWith(color: p.onTape)),
                    )
                  : Text(pairSummary(pair), style: trouble ? type.smallStrong.copyWith(color: p.wax) : type.small),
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

/// Problems with a service that only the owner can fix, and lost contact with
/// the server.
class ConnectionNotes extends StatelessWidget {
  const ConnectionNotes({super.key});

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final notes = [
      if (app.problem.isNotEmpty) Note(app.problem, kind: NoteKind.error, action: 'Try again', onAction: app.refresh),
      if (app.status.immich.problem.isNotEmpty)
        Note(
          app.status.immich.problem,
          kind: NoteKind.error,
          action: 'Fix it',
          onAction: () => context.go('/settings'),
        ),
      if (app.status.google.problem.isNotEmpty)
        Note(
          app.status.google.problem,
          kind: NoteKind.error,
          action: 'Fix it',
          onAction: () => context.go('/settings'),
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
