import 'package:material_ui/material_ui.dart';

import '../../data/api.dart';
import '../../data/app_state.dart';
import '../../data/models.dart';
import '../../theme/theme.dart';
import '../../ui/controls.dart';
import '../../ui/icons.dart';
import '../../ui/page.dart';
import '../onboarding/connect_forms.dart';

enum _Google { existing, create, reuse }

/// Chooses the two albums of a new pair.
class PairForm extends StatefulWidget {
  const PairForm({super.key, required this.onDone});

  final ValueChanged<Pair> onDone;

  @override
  State<PairForm> createState() => _PairFormState();
}

class _PairFormState extends State<PairForm> {
  final _search = TextEditingController();
  final _newImmich = TextEditingController();
  final _googleName = TextEditingController();
  final _googleUrl = TextEditingController();
  late Future<List<Album>> _immichAlbums = _load('immich');
  Future<List<Album>>? _googleAlbums;

  Album? _immich, _reuse;
  bool _createImmich = false, _nameTouched = false, _busy = false;
  bool? _backfill;
  _Google _google = _Google.existing;
  String _error = '';

  Future<List<Album>> _load(String side) async =>
      (await AppScope.read(context).api.albums(side))
        ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

  @override
  void dispose() {
    for (final c in [_search, _newImmich, _googleName, _googleUrl]) {
      c.dispose();
    }
    super.dispose();
  }

  // Both albums usually share a name, so suggest it until the owner types one.
  void _suggest(String name) {
    if (!_nameTouched) _googleName.text = name;
  }

  bool get _auto => _google != _Google.existing;
  int get _existingPhotos => _createImmich ? 0 : (_immich?.count ?? 0);
  bool get _sendExisting => _existingPhotos > 0 && (_backfill ?? _auto);

  bool get _complete {
    final immich = _createImmich ? _newImmich.text.trim().isNotEmpty : _immich != null;
    final google = _google == _Google.reuse ? _reuse != null : _googleName.text.trim().isNotEmpty;
    return immich && google && (!_auto || AppScope.read(context).status.google.ready);
  }

  Future<void> _save() async {
    final app = AppScope.read(context);
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      final json = await app.api.call(
        'POST',
        '/links',
        body: {
          'immich': _createImmich ? {'create': _newImmich.text} : {'id': _immich!.id},
          'google': switch (_google) {
            _Google.existing => {'existing': _googleName.text, 'url': _googleUrl.text},
            _Google.create => {'create': _googleName.text},
            _Google.reuse => {'id': _reuse!.id},
          },
          'backfill': _sendExisting,
        },
      );
      await app.refresh();
      widget.onDone(Pair(json as Json));
    } on ApiException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        if (_auto) _googleAlbums = _load('google'); // one may have been created
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final type = context.type;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('In Immich', style: type.heading),
        const SizedBox(height: Space.m),
        FutureBuilder(
          future: _immichAlbums,
          builder: (context, snapshot) => Loaded(
            snapshot: snapshot,
            onRetry: () => setState(() => _immichAlbums = _load('immich')),
            builder: _immichChoice,
          ),
        ),
        const SizedBox(height: Space.xxl),
        Text('In Google Photos', style: type.heading),
        const SizedBox(height: Space.m),
        ..._googleChoice(),
        if (_existingPhotos > 0) ...[
          const SizedBox(height: Space.xl),
          FoldSwitch(
            label: _existingPhotos == 1
                ? 'Include the photo already in Immich'
                : 'Include the $_existingPhotos photos already in Immich',
            detail: _auto
                ? 'They count towards your Google storage.'
                : 'They wait in Twofold until you add them in Google Photos.',
            value: _sendExisting,
            onChanged: (v) => setState(() => _backfill = v),
          ),
        ],
        if (_error.isNotEmpty) ...[const SizedBox(height: Space.l), Note(_error, kind: NoteKind.error)],
        const SizedBox(height: Space.xl),
        Align(
          alignment: Alignment.centerLeft,
          child: FoldButton('Pair these albums', busy: _busy, onTap: _complete ? _save : null),
        ),
      ],
    );
  }

  Widget _immichChoice(List<Album> albums) {
    final query = _search.text.trim().toLowerCase();
    final shown = [
      for (final a in albums)
        if (a.name.toLowerCase().contains(query)) a,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (albums.length > 6) ...[
          Field(label: 'Find an album', controller: _search, onChanged: (_) => setState(() {})),
          const SizedBox(height: Space.m),
        ],
        if (albums.isNotEmpty)
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 332),
            child: ListView.separated(
              shrinkWrap: true,
              padding: EdgeInsets.zero,
              itemCount: shown.length,
              separatorBuilder: (_, _) => const SizedBox(height: Space.s),
              itemBuilder: (context, i) => ChoiceRow(
                title: shown[i].name,
                detail: shown[i].count == 1 ? '1 photo' : '${shown[i].count} photos',
                selected: !_createImmich && _immich?.id == shown[i].id,
                onTap: () => setState(() {
                  _createImmich = false;
                  _immich = shown[i];
                  _suggest(shown[i].name);
                }),
              ),
            ),
          ),
        if (query.isNotEmpty && shown.isEmpty) Text('No album has that name.', style: context.type.soft),
        const SizedBox(height: Space.s),
        ChoiceRow(
          title: 'A new album',
          selected: _createImmich,
          onTap: () => setState(() {
            _createImmich = true;
            _suggest(_newImmich.text);
          }),
        ),
        if (_createImmich) ...[
          const SizedBox(height: Space.m),
          Field(
            label: 'Name of the new Immich album',
            controller: _newImmich,
            autofocus: true,
            onChanged: (v) => setState(() => _suggest(v)),
          ),
        ],
      ],
    );
  }

  List<Widget> _googleChoice() {
    final google = AppScope.of(context).status.google;
    if (google.ready) _googleAlbums ??= _load('google');
    void choose(_Google g) => setState(() => _google = g);
    final name = Field(
      label: _google == _Google.create ? 'Name of the new Google Photos album' : 'Name of the album',
      controller: _googleName,
      onChanged: (_) => setState(() => _nameTouched = true),
    );
    return [
      ChoiceRow(
        title: 'An album I already have',
        detail: 'Google lets no app add to it. So after you share, Google Photos opens on your phone and you pick the album.',
        selected: _google == _Google.existing,
        onTap: () => choose(_Google.existing),
      ),
      if (_google == _Google.existing) ...[
        const SizedBox(height: Space.m),
        name,
        const SizedBox(height: Space.m),
        Field(
          label: 'Link to the album (optional)',
          controller: _googleUrl,
          hint: 'https://photos.app.goo.gl/…',
          keyboard: TextInputType.url,
          help: 'Lets you open the album from Twofold.',
        ),
        const SizedBox(height: Space.m),
      ],
      const SizedBox(height: Space.s),
      ChoiceRow(
        title: 'A new album that fills itself',
        detail: 'Twofold creates it and adds every photo for you.',
        selected: _google == _Google.create,
        onTap: () => choose(_Google.create),
      ),
      if (_google == _Google.create && google.ready) ...[const SizedBox(height: Space.m), name],
      if (google.ready)
        FutureBuilder(
          future: _googleAlbums,
          builder: (context, snapshot) {
            final albums = snapshot.data ?? const <Album>[];
            if (albums.isEmpty) return const SizedBox.shrink();
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const SizedBox(height: Space.s),
                ChoiceRow(
                  title: 'An album Twofold created before',
                  selected: _google == _Google.reuse,
                  onTap: () => choose(_Google.reuse),
                ),
                if (_google == _Google.reuse)
                  for (final a in albums)
                    Padding(
                      padding: const EdgeInsets.only(left: Space.xl, top: Space.s),
                      child: ChoiceRow(
                        title: a.name,
                        selected: _reuse?.id == a.id,
                        leading: const GlyphIcon(Glyph.photo),
                        onTap: () => setState(() => _reuse = a),
                      ),
                    ),
              ],
            );
          },
        ),
      if (_auto && !google.ready) ...[
        const SizedBox(height: Space.m),
        Sheet(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('First connect Google Photos', style: context.type.name),
              const SizedBox(height: Space.m),
              GoogleForm(onDone: () => setState(() => _googleAlbums = _load('google'))),
            ],
          ),
        ),
      ],
    ];
  }
}
