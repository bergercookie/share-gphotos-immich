import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/app_state.dart';
import '../../data/failure.dart';
import '../../data/models.dart';
import '../../platform/phone.dart';
import '../../theme/theme.dart';
import '../../ui/controls.dart';
import '../../ui/crease.dart';
import '../../ui/icons.dart';
import '../../ui/page.dart';
import '../pairs/pairs_screen.dart';
import 'photo_tile.dart';

class ShareScreen extends StatefulWidget {
  const ShareScreen({super.key});

  @override
  State<ShareScreen> createState() => _ShareScreenState();
}

class _ShareScreenState extends State<ShareScreen> {
  bool _picking = false;
  String _error = '';

  Future<void> _pick() async {
    final app = AppScope.read(context);
    setState(() {
      _picking = true;
      _error = '';
    });
    try {
      final picked = await app.phone.pick();
      if (picked.isNotEmpty) app.draft.add(picked);
    } on Failure catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _share() async {
    final app = AppScope.read(context);
    setState(() => _picking = true);
    final chosen = await app.share();
    if (!mounted) return;
    setState(() => _picking = false);
    final byHand = chosen.where((p) => p.handoff).toList();
    // With several albums to pick by hand, the activity page lists them.
    context.go(byHand.length == 1 ? '/pairs/${byHand.single.id}/hand-over?now=1' : '/activity');
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final draft = app.draft;
    return ListenableBuilder(
      listenable: draft,
      builder: (context, _) => PageBody(
        title: 'Share',
        maxWidth: Shape.reading,
        children: [
          const ConnectionNotes(),
          if (_error.isNotEmpty) ...[Note(_error, kind: NoteKind.error), const SizedBox(height: Space.l)],
          if (app.pairs.isEmpty)
            EmptyState(
              title: 'First pair two albums',
              text: 'The app needs to know where your photos should go.',
              action: FoldButton('Pair two albums', onTap: () => context.go('/pairs/new')),
            )
          else if (draft.photos.isEmpty)
            EmptyState(
              title: 'Pick what to share',
              text: 'Choose photos and videos here, or share them to this app from your gallery.',
              action: FoldButton('Choose photos', busy: _picking, onTap: _pick),
            )
          else
            ..._draft(app),
        ],
      ),
    );
  }

  List<Widget> _draft(AppState app) {
    final draft = app.draft;
    final type = context.type;
    return [
      Wrap(
        spacing: Space.s,
        runSpacing: Space.s,
        children: [
          for (final p in draft.photos) _DraftTile(p, onRemove: () => draft.remove(p)),
          Tappable(
            label: 'Add more photos',
            onTap: _picking ? null : _pick,
            builder: (context, hovered, _) => Container(
              width: 88,
              height: 88,
              decoration: BoxDecoration(
                border: Border.all(color: hovered ? context.palette.ink : context.palette.inkSoft, width: Shape.stroke),
              ),
              child: Center(child: _picking ? const Working() : const GlyphIcon(Glyph.plus, size: 26)),
            ),
          ),
        ],
      ),
      const SizedBox(height: Space.xxl),
      Text('Where to', style: type.heading),
      const SizedBox(height: Space.m),
      for (final Pair p in app.pairs) ...[
        ChoiceRow(
          title: p.immichName,
          detail: p.handoff
              ? 'Then you add them to “${p.googleName}” in Google Photos'
              : p.immichName == p.googleName
              ? 'Immich and Google Photos'
              : '“${p.googleName}” in Google Photos',
          multiple: true,
          selected: draft.pairs.contains(p.id),
          onTap: () => draft.toggle(p.id),
          leading: SizedBox(width: 54, child: Diptych(aspect: 1.4, image: app.cover(p))),
        ),
        const SizedBox(height: Space.s),
      ],
      const SizedBox(height: Space.l),
      Align(
        alignment: Alignment.centerLeft,
        child: FoldButton(
          'Share ${photos(draft.photos.length)}',
          busy: _picking,
          onTap: draft.pairs.isEmpty ? null : _share,
        ),
      ),
    ];
  }
}

class _DraftTile extends StatelessWidget {
  const _DraftTile(this.photo, {required this.onRemove});

  final LocalPhoto photo;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Stack(
      children: [
        PhotoTile(name: photo.name, isVideo: photo.isVideo, image: photo.preview),
        Positioned(
          right: 0,
          top: 0,
          child: Tappable(
            label: 'Remove ${photo.name}',
            onTap: onRemove,
            builder: (context, _, _) => SizedBox.square(
              dimension: 40,
              child: Align(
                alignment: Alignment.topRight,
                child: Container(
                  color: p.rail,
                  padding: const EdgeInsets.all(5),
                  child: GlyphIcon(Glyph.close, size: 15, color: p.onRail),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
