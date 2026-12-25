import 'package:flutter/foundation.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/api.dart';
import '../../data/app_state.dart';
import '../../data/models.dart';
import '../../data/share_draft.dart';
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
      final picked = await app.photos.pick();
      if (picked.isNotEmpty) app.draft.add(picked);
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  Future<void> _send() async {
    final app = AppScope.read(context);
    final done = await app.draft.send();
    if (!done || !mounted || !app.photos.canHandOff) return;
    final byHand = [
      for (final id in app.draft.pairs)
        if (app.status.pair(id)?.handoff ?? false) id,
    ];
    if (byHand.length == 1) {
      app.draft.clear();
      context.go('/pairs/${byHand.single}/hand-over?now=1');
    }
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
          if (app.status.pairs.isEmpty)
            EmptyState(
              title: 'First pair two albums',
              text: 'Twofold needs to know where your photos should go.',
              action: FoldButton('Pair two albums', onTap: () => context.go('/pairs/new')),
            )
          else if (draft.photos.isEmpty)
            EmptyState(
              title: 'Pick what to share',
              text: kIsWeb
                  ? 'Choose photos and videos, or drop them anywhere on this page.'
                  : 'Choose photos and videos here, or share them to Twofold from your gallery.',
              action: FoldButton('Choose photos', busy: _picking, onTap: _pick),
            )
          else if (draft.finished)
            _finished(app)
          else
            ..._draft(app),
        ],
      ),
    );
  }

  List<Widget> _draft(AppState app) {
    final draft = app.draft;
    final type = context.type;
    final failed = draft.photos.where((p) => p.state == SendState.failed).toList();
    return [
      Wrap(
        spacing: Space.s,
        runSpacing: Space.s,
        children: [
          for (final p in draft.photos) _DraftTile(p, onRemove: draft.sending ? null : () => draft.remove(p)),
          if (!draft.sending)
            Tappable(
              label: 'Add more photos',
              onTap: _picking ? null : _pick,
              builder: (context, hovered, _) => Container(
                width: 88,
                height: 88,
                decoration: BoxDecoration(
                  border: Border.all(
                    color: hovered ? context.palette.ink : context.palette.inkSoft,
                    width: Shape.stroke,
                  ),
                ),
                child: Center(child: _picking ? const Working() : const GlyphIcon(Glyph.plus, size: 26)),
              ),
            ),
        ],
      ),
      if (failed.isNotEmpty && !draft.sending) ...[
        const SizedBox(height: Space.l),
        Note('${photos(failed.length)} did not get through. ${failed.first.error}.', kind: NoteKind.error),
      ],
      const SizedBox(height: Space.xxl),
      Text('Where to', style: type.heading),
      const SizedBox(height: Space.m),
      for (final Pair p in app.status.pairs) ...[
        ChoiceRow(
          title: p.immichName,
          detail: p.handoff
              ? 'Then you add them to “${p.googleName}” in Google Photos'
              : p.immichName == p.googleName
              ? 'Immich and Google Photos'
              : '“${p.googleName}” in Google Photos',
          multiple: true,
          selected: draft.pairs.contains(p.id),
          onTap: draft.sending ? null : () => draft.toggle(p.id),
          leading: SizedBox(
            width: 54,
            child: Diptych(
              aspect: 1.4,
              image: p.cover.isEmpty ? null : app.picture('/links/${p.id}/cover', version: p.cover),
            ),
          ),
        ),
        const SizedBox(height: Space.s),
      ],
      const SizedBox(height: Space.l),
      if (draft.sending) ...[_Progress(draft.progress), const SizedBox(height: Space.l)],
      Align(
        alignment: Alignment.centerLeft,
        child: FoldButton(
          draft.sending
              ? 'Sending ${draft.sentCount + 1 > draft.photos.length ? draft.photos.length : draft.sentCount + 1} of ${draft.photos.length}'
              : draft.hasFailed
              ? 'Try again'
              : 'Share ${photos(draft.photos.length)}',
          busy: draft.sending,
          onTap: draft.pairs.isEmpty ? null : _send,
        ),
      ),
    ];
  }

  Widget _finished(AppState app) {
    final draft = app.draft;
    final byHand = [
      for (final id in draft.pairs)
        if (app.status.pair(id) case final p? when p.handoff) p,
    ];
    void again() {
      draft.clear();
      _pick();
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const StateGlyph(immich: DeliveryState.done, google: DeliveryState.done, width: 120),
        const SizedBox(height: Space.xl),
        Text('Twofold has ${photos(draft.photos.length)}', style: context.type.heading),
        const SizedBox(height: Space.s),
        Text(
          byHand.isEmpty
              ? 'The server is passing them on. You can close the app.'
              : 'Immich gets them by itself. In Google Photos, you still pick the album.',
          style: context.type.soft,
        ),
        const SizedBox(height: Space.xl),
        Wrap(
          spacing: Space.m,
          runSpacing: Space.m,
          children: [
            for (final p in byHand)
              FoldButton('Add to “${p.googleName}”', onTap: () => context.go('/pairs/${p.id}/hand-over?now=1')),
            PlainButton('Follow progress', onTap: () => context.go('/activity')),
            PlainButton('Share more', onTap: again),
          ],
        ),
      ],
    );
  }
}

class _DraftTile extends StatelessWidget {
  const _DraftTile(this.entry, {required this.onRemove});

  final DraftPhoto entry;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final photo = entry.photo;
    return Stack(
      children: [
        PhotoTile(
          name: photo.name,
          isVideo: photo.isVideo,
          image: photo.preview,
          dimmed: entry.state == SendState.sending,
        ),
        if (entry.state == SendState.failed)
          Positioned.fill(
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(border: Border.all(color: p.wax, width: 4)),
              ),
            ),
          ),
        if (entry.state == SendState.sending)
          Positioned(
            left: 0,
            bottom: 0,
            child: Container(width: 88 * entry.progress, height: 6, color: p.blue),
          ),
        if (entry.state == SendState.sent)
          Positioned(
            right: 0,
            bottom: 0,
            child: Container(
              color: p.blue,
              padding: const EdgeInsets.all(4),
              child: GlyphIcon(Glyph.check, size: 16, color: p.onBlue),
            ),
          )
        else if (onRemove != null)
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

class _Progress extends StatelessWidget {
  const _Progress(this.value);

  final double value;

  @override
  Widget build(BuildContext context) => Semantics(
    label: 'Sending',
    value: '${(value * 100).round()}%',
    child: Container(
      height: 8,
      color: context.palette.rule,
      alignment: Alignment.centerLeft,
      child: FractionallySizedBox(
        widthFactor: value.clamp(0, 1),
        child: Container(color: context.palette.blue),
      ),
    ),
  );
}
