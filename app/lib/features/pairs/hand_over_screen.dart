import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/api.dart';
import '../../data/app_state.dart';
import '../../data/models.dart';
import '../../platform/photos.dart';
import '../../theme/theme.dart';
import '../../ui/controls.dart';
import '../../ui/page.dart';
import '../onboarding/connect_forms.dart';
import '../share/photo_tile.dart';
import 'pairs_screen.dart';

/// Adds photos to a Google Photos album that Twofold did not create. Google
/// allows no app to do that, so Google Photos opens with the files, the owner
/// picks the album there, and then confirms here.
class HandOverScreen extends StatefulWidget {
  const HandOverScreen({super.key, required this.id, this.openNow = false});

  final int id;

  /// Opens Google Photos right away, straight after sharing.
  final bool openNow;

  @override
  State<HandOverScreen> createState() => _HandOverScreenState();
}

class _HandOverScreenState extends State<HandOverScreen> {
  late Future<List<Item>> _items = AppScope.read(context).api.waiting(widget.id);
  bool _busy = false, _opened = false;
  int _fetched = 0;
  String _error = '';

  @override
  void initState() {
    super.initState();
    if (widget.openNow) {
      _items.then((items) {
        if (mounted && items.isNotEmpty) _open(items);
      }, onError: (_) {});
    }
  }

  Future<void> _open(List<Item> items) async {
    final app = AppScope.read(context);
    setState(() {
      _busy = true;
      _error = '';
      _fetched = 0;
    });
    try {
      final files = <LocalPhoto>[];
      for (final i in items) {
        files.add(app.draft.kept[i.id] ??= await app.photos.download(app.api, i));
        if (!mounted) return;
        setState(() => _fetched++);
      }
      final result = await app.photos.handOff(files);
      if (!mounted) return;
      setState(() {
        if (result == HandOff.opened) {
          _opened = true;
        } else {
          _error = 'Google Photos is not installed on this phone.';
        }
      });
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirm(List<Item> items) async {
    final app = AppScope.read(context);
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      await app.api.call(
        'POST',
        '/links/${widget.id}/handed-over',
        body: {
          'items': [for (final i in items) i.id],
        },
      );
      for (final i in items) {
        // Google Photos may still be reading the file, so it is not deleted
        // here. The Android side does that two days later.
        app.draft.kept.remove(i.id);
      }
      await app.refresh();
      final rest = await app.api.waiting(widget.id);
      if (!mounted) return;
      if (rest.isEmpty) return context.go('/pairs/${widget.id}');
      setState(() {
        _opened = false;
        _items = Future.value(rest);
      });
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final pair = app.status.pair(widget.id);
    final album = pair?.googleName ?? '';
    final phone = app.photos.canHandOff;
    return PageBody(
      title: 'Add to “$album”',
      intro: phone ? 'Google Photos opens with these photos. Pick “$album” there, then come back.' : 'Open Twofold on your Android phone to add these in one go. Or open the album here and upload them yourself.',
      maxWidth: Shape.reading,
      back: () => context.go('/pairs/${widget.id}'),
      children: [
        FutureBuilder(
          future: _items,
          builder: (context, snapshot) => Loaded(
            snapshot: snapshot,
            onRetry: () => setState(() => _items = app.api.waiting(widget.id)),
            builder: (items) {
              if (items.isEmpty) return Text('Everything is in place.', style: context.type.body);
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: Space.s,
                    runSpacing: Space.s,
                    children: [
                      for (final i in items)
                        PhotoTile(
                          name: i.name,
                          isVideo: i.isVideo,
                          image:
                              app.draft.kept[i.id]?.preview ??
                              (i.hasThumb ? app.picture('/items/${i.id}/thumbnail') : null),
                        ),
                    ],
                  ),
                  const SizedBox(height: Space.xl),
                  if (_error.isNotEmpty) ...[Note(_error, kind: NoteKind.error), const SizedBox(height: Space.l)],
                  if (_opened) ...[
                    Text('Are they in “$album” now?', style: context.type.heading),
                    const SizedBox(height: Space.m),
                    Wrap(
                      spacing: Space.m,
                      runSpacing: Space.m,
                      children: [
                        FoldButton('Yes, they are in', busy: _busy, onTap: () => _confirm(items)),
                        PlainButton('No, open it again', onTap: _busy ? null : () => _open(items)),
                      ],
                    ),
                  ] else
                    Wrap(
                      spacing: Space.m,
                      runSpacing: Space.m,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (phone)
                          FoldButton(
                            _busy && _fetched < items.length
                                ? 'Preparing ${_fetched + 1} of ${items.length}'
                                : 'Add ${photos(items.length)} in Google Photos',
                            busy: _busy,
                            onTap: () => _open(items),
                          )
                        else if (pair != null)
                          FoldButton(
                            'Open Google Photos',
                            onTap: () =>
                                openLink(pair.googleUrl.isEmpty ? 'https://photos.google.com/albums' : pair.googleUrl),
                          ),
                        PlainButton('Mark as added', onTap: _busy ? null : () => _confirm(items)),
                      ],
                    ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }
}
