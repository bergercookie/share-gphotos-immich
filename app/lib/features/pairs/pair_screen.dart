import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/app_state.dart';
import '../../data/models.dart';
import '../../theme/theme.dart';
import '../../ui/controls.dart';
import '../../ui/crease.dart';
import '../../ui/icons.dart';
import '../../ui/page.dart';
import '../onboarding/connect_forms.dart';
import 'pairs_screen.dart';

String ago(DateTime t) {
  final d = DateTime.now().difference(t);
  if (d.inMinutes < 1) return 'just now';
  if (d.inMinutes < 60) return d.inMinutes == 1 ? 'a minute ago' : '${d.inMinutes} minutes ago';
  if (d.inHours < 24) return d.inHours == 1 ? 'an hour ago' : '${d.inHours} hours ago';
  return d.inDays == 1 ? 'yesterday' : '${d.inDays} days ago';
}

class PairScreen extends StatefulWidget {
  const PairScreen({super.key, required this.id});

  final int id;

  @override
  State<PairScreen> createState() => _PairScreenState();
}

class _PairScreenState extends State<PairScreen> {
  Future<void> _remove(Pair pair) async {
    final yes = await confirm(
      context,
      title: 'Remove this pair?',
      text: 'Both albums and all their photos stay as they are. Only photos still on their way are dropped.',
      action: 'Remove pair',
    );
    if (!yes) return;
    if (!mounted) return;
    context.go('/pairs');
    await AppScope.read(context).engine.removePair(pair);
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final pair = app.library.pair(widget.id);
    if (pair == null) {
      return PageBody(
        title: 'Nothing here',
        intro: 'This pair no longer exists.',
        back: () => context.go('/pairs'),
        children: const [],
      );
    }
    final counts = PairCounts(app.library, pair);
    final wide = MediaQuery.sizeOf(context).width >= Shape.wide;
    final cover = Diptych(image: app.cover(pair));
    final details = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (counts.failed > 0) ...[
          Note(
            '${photos(counts.failed)} could not be delivered.',
            kind: NoteKind.error,
            action: 'See why',
            onAction: () => context.go('/activity'),
          ),
          const SizedBox(height: Space.l),
        ],
        if (pair.problem.isNotEmpty) ...[Note(pair.problem, kind: NoteKind.error), const SizedBox(height: Space.l)],
        if (counts.waiting > 0) ...[
          Note(
            '${photos(counts.waiting)} to add to “${pair.googleName}” in Google Photos.',
            kind: NoteKind.waiting,
            action: 'Add them',
            onAction: () => context.go('/pairs/${pair.id}/hand-over'),
          ),
          const SizedBox(height: Space.l),
        ],
        Wrap(
          spacing: Space.m,
          runSpacing: Space.m,
          children: [
            FoldButton(
              'Share photos to this pair',
              onTap: () {
                app.draft.choose(pair.id);
                context.go('/share');
              },
            ),
            PlainButton(
              pair.comparing ? 'Comparing' : 'Compare now',
              glyph: Glyph.refresh,
              busy: pair.comparing,
              onTap: () => app.engine.compare(pair),
            ),
          ],
        ),
        const SizedBox(height: Space.xl),
        Sheet(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _fact(context, 'Photos', '${counts.total}'),
              const Rule(),
              _fact(context, 'Last compared', pair.comparedAt == null ? 'Not yet' : ago(pair.comparedAt!)),
              const Rule(),
              _fact(context, 'Google side', pair.handoff ? 'You add photos yourself' : 'Fills itself'),
              const Rule(),
              const SizedBox(height: Space.xs),
              FoldSwitch(
                label: 'Watch the Immich album',
                detail: 'Photos added to it elsewhere are picked up when you open this app.',
                value: pair.watch,
                onChanged: (v) => app.setWatch(pair, v),
              ),
            ],
          ),
        ),
        const SizedBox(height: Space.l),
        Wrap(
          spacing: Space.xl,
          children: [
            if (pair.googleUrl.isNotEmpty)
              TextLink('Open in Google Photos', glyph: Glyph.external, onTap: () => openLink(pair.googleUrl)),
            TextLink('Remove pair', onTap: () => _remove(pair)),
          ],
        ),
      ],
    );
    return PageBody(
      title: pair.immichName,
      intro: 'In Immich, and as “${pair.googleName}” in Google Photos.',
      back: () => context.go('/pairs'),
      onRefresh: () => app.engine.compare(pair),
      children: [
        if (wide)
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: cover),
              const SizedBox(width: Space.huge),
              Expanded(child: details),
            ],
          )
        else ...[
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: Shape.reading),
            child: cover,
          ),
          const SizedBox(height: Space.xl),
          details,
        ],
      ],
    );
  }

  Widget _fact(BuildContext context, String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: Space.m),
    child: Row(
      children: [
        Expanded(child: Text(label, style: context.type.soft)),
        const SizedBox(width: Space.l),
        Flexible(
          child: Text(value, style: context.type.strong, textAlign: TextAlign.right),
        ),
      ],
    ),
  );
}
