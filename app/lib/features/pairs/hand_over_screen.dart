import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/app_state.dart';
import '../../data/failure.dart';
import '../../data/models.dart';
import '../../theme/theme.dart';
import '../../ui/controls.dart';
import '../../ui/page.dart';
import '../onboarding/connect_forms.dart';
import '../share/photo_tile.dart';
import 'pairs_screen.dart';

/// Guides the owner through adding photos to a Google Photos album that this
/// app did not create. No app may do that. Sharing to Google Photos only
/// uploads to the library, so the owner adds the photos to the album there.
class HandOverScreen extends StatefulWidget {
  const HandOverScreen({super.key, required this.id});

  final int id;

  @override
  State<HandOverScreen> createState() => _HandOverScreenState();
}

class _HandOverScreenState extends State<HandOverScreen> {
  bool _busy = false;
  int _fetched = 0;
  String _error = '';

  List<Item> _waiting(AppState app) => app.library.of(widget.id).where((i) => i.waiting).toList();

  Future<void> _upload(List<Item> items) async {
    final app = AppScope.read(context);
    setState(() {
      _busy = true;
      _error = '';
      _fetched = 0;
    });
    try {
      final files = <String>[];
      for (final i in items) {
        files.add((await app.engine.fetch(i)).path);
        if (!mounted) return;
        setState(() => _fetched++);
      }
      final opened = await app.phone.handOff(files);
      if (opened) {
        for (final i in items) {
          i.handedOver = true;
        }
        app.library.changed();
      }
      if (!mounted) return;
      if (!opened) setState(() => _error = _missing);
    } on Failure catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  static const _missing = 'Google Photos is not installed on this phone.';

  Future<void> _openAlbum(String url) async {
    if (url.isNotEmpty) return openLink(url);
    final opened = await AppScope.read(context).phone.openGooglePhotos();
    if (mounted) setState(() => _error = opened ? '' : _missing);
  }

  Future<void> _confirm(List<Item> items) async {
    await AppScope.read(context).engine.confirm(items);
    if (mounted) context.go('/pairs/${widget.id}');
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final pair = app.library.pair(widget.id);
    final album = pair?.googleName ?? '', url = pair?.googleUrl ?? '';
    final items = _waiting(app);
    final uploaded = items.isNotEmpty && items.every((i) => i.handedOver);
    return PageBody(
      title: 'Add to “$album”',
      intro: 'Google lets only you add photos to this album. It takes two steps in Google Photos.',
      maxWidth: Shape.reading,
      back: () => context.go('/pairs/${widget.id}'),
      children: [
        if (items.isEmpty) Text('Everything is in place.', style: context.type.body),
        Wrap(
          spacing: Space.s,
          runSpacing: Space.s,
          children: [for (final i in items) PhotoTile(name: i.name, isVideo: i.isVideo, image: app.picture(i))],
        ),
        const SizedBox(height: Space.xl),
        if (_error.isNotEmpty) ...[Note(_error, kind: NoteKind.error), const SizedBox(height: Space.l)],
        if (items.isNotEmpty) ...[
          _step(
            '1. Upload them',
            uploaded
                ? 'Sent to Google Photos. Wait there until the upload is done.'
                : 'Skip this if Google Photos already has them, for example because it backs up this phone.',
            PlainButton(
              _busy
                  ? 'Preparing ${(_fetched + 1).clamp(1, items.length)} of ${items.length}'
                  : uploaded
                  ? 'Upload again'
                  : 'Upload ${photos(items.length)}',
              busy: _busy,
              onTap: () => _upload(items),
            ),
          ),
          _step(
            '2. Add them to the album',
            url.isEmpty
                ? 'In Google Photos, open “$album”, tap Add photos and choose the ones above.'
                : 'In the album, tap Add photos and choose the ones above.',
            PlainButton(url.isEmpty ? 'Open Google Photos' : 'Open the album', onTap: () => _openAlbum(url)),
          ),
          FoldButton('They are in the album', onTap: _busy ? null : () => _confirm(items)),
        ],
      ],
    );
  }

  Widget _step(String title, String text, Widget button) => Padding(
    padding: const EdgeInsets.only(bottom: Space.xl),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(title, style: context.type.heading),
        const SizedBox(height: Space.xs),
        Text(text, style: context.type.body),
        const SizedBox(height: Space.m),
        button,
      ],
    ),
  );
}
