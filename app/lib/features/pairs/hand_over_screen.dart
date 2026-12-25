import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/app_state.dart';
import '../../data/failure.dart';
import '../../data/models.dart';
import '../../theme/theme.dart';
import '../../ui/controls.dart';
import '../../ui/page.dart';
import '../share/photo_tile.dart';
import 'pairs_screen.dart';

/// Adds photos to a Google Photos album that this app did not create. Google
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
  bool _busy = false, _opened = false;
  int _fetched = 0;
  String _error = '';

  List<Item> _waiting(AppState app) => app.library.of(widget.id).where((i) => i.waiting).toList();

  @override
  void initState() {
    super.initState();
    if (widget.openNow) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final items = _waiting(AppScope.read(context));
        if (items.isNotEmpty) _open(items);
      });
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
      setState(() {
        _opened = opened;
        if (!opened) _error = 'Google Photos is not installed on this phone.';
      });
    } on Failure catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _confirm(List<Item> items) async {
    await AppScope.read(context).engine.confirm(items);
    if (mounted) context.go('/pairs/${widget.id}');
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final pair = app.library.pair(widget.id);
    final album = pair?.googleName ?? '';
    final items = _waiting(app);
    return PageBody(
      title: 'Add to “$album”',
      intro: 'Google Photos opens with these photos. Pick “$album” there, then come back.',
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
        if (items.isNotEmpty && _opened) ...[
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
        ] else if (items.isNotEmpty)
          Wrap(
            spacing: Space.m,
            runSpacing: Space.m,
            children: [
              FoldButton(
                _busy && _fetched < items.length
                    ? 'Preparing ${_fetched + 1} of ${items.length}'
                    : 'Add ${photos(items.length)} in Google Photos',
                busy: _busy,
                onTap: () => _open(items),
              ),
              PlainButton('Mark as added', onTap: _busy ? null : () => _confirm(items)),
            ],
          ),
      ],
    );
  }
}
