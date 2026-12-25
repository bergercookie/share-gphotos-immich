import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../data/api.dart';
import '../../data/app_state.dart';
import '../../theme/theme.dart';
import '../../ui/controls.dart';
import '../../ui/icons.dart';
import '../../ui/page.dart';

Future<void> openLink(String url) => launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);

/// Asks for the Immich address and API key.
class ImmichForm extends StatefulWidget {
  const ImmichForm({super.key, required this.onDone});

  final VoidCallback onDone;

  @override
  State<ImmichForm> createState() => _ImmichFormState();
}

class _ImmichFormState extends State<ImmichForm> {
  late final _url = TextEditingController(text: AppScope.read(context).status.immich.url);
  final _key = TextEditingController();
  bool _busy = false;
  String _error = '';

  @override
  void dispose() {
    _url.dispose();
    _key.dispose();
    super.dispose();
  }

  Future<void> _connect() async {
    final app = AppScope.read(context);
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      await app.api.call('PUT', '/immich', body: {'url': _url.text, 'api_key': _key.text});
      await app.refresh();
      widget.onDone();
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final permissions = AppScope.of(context).status.immich.permissions;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Field(
          label: 'Immich address',
          controller: _url,
          hint: 'https://photos.example.com',
          keyboard: TextInputType.url,
          action: TextInputAction.next,
          help: 'As the Twofold server reaches it, so an address inside your network works too.',
        ),
        const SizedBox(height: Space.l),
        Field(
          label: 'API key',
          controller: _key,
          secret: true,
          action: TextInputAction.done,
          onSubmitted: (_) => _connect(),
        ),
        const SizedBox(height: Space.m),
        Text('In Immich, open Account settings, then API keys. Allow these permissions:', style: context.type.small),
        const SizedBox(height: Space.xs),
        SelectableText(permissions.join(', '), style: context.type.smallStrong),
        if (_error.isNotEmpty) ...[const SizedBox(height: Space.l), Note(_error, kind: NoteKind.error)],
        const SizedBox(height: Space.xl),
        FoldButton('Connect Immich', busy: _busy, onTap: _connect),
      ],
    );
  }
}

/// Sets up the owner's Google client and signs in with it.
class GoogleForm extends StatefulWidget {
  const GoogleForm({super.key, required this.onDone});

  final VoidCallback onDone;

  @override
  State<GoogleForm> createState() => _GoogleFormState();
}

class _GoogleFormState extends State<GoogleForm> {
  final _id = TextEditingController(), _secret = TextEditingController();
  late bool _editClient = !AppScope.read(context).status.google.configured;
  bool _busy = false, _waiting = false;
  String _error = '';

  @override
  void dispose() {
    _id.dispose();
    _secret.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function(AppState app) work) async {
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      await work(AppScope.read(context));
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveClient() => _run((app) async {
    await app.api.call('PUT', '/google/client', body: {'client_id': _id.text, 'client_secret': _secret.text});
    await app.refresh();
    if (mounted) setState(() => _editClient = false);
  });

  Future<void> _signIn() => _run((app) async {
    final r = await app.api.call('POST', '/google/authorize') as Map<String, dynamic>;
    await openLink(r['url'] as String);
    if (mounted) setState(() => _waiting = true);
    // The sign-in finishes in another tab or app, so watch the server for it.
    for (var i = 0; i < 300 && mounted; i++) {
      await Future<void>.delayed(const Duration(seconds: 2));
      if (!mounted) return;
      await app.refresh();
      if (app.phase != Phase.signedIn) return;
      if (app.status.google.ready) return widget.onDone();
    }
    if (mounted) setState(() => _waiting = false);
  });

  @override
  Widget build(BuildContext context) {
    final google = AppScope.of(context).status.google;
    final type = context.type;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (_editClient) ...[
          Text(
            'Google only lets your own Google Cloud client upload for you. Creating one is free and takes about ten minutes.',
            style: type.body,
          ),
          TextLink('Step-by-step guide', glyph: Glyph.external, onTap: () => openLink(googleGuideUrl)),
          Text('Redirect address to register', style: type.smallStrong),
          const SizedBox(height: Space.xs + 2),
          CopyBox(google.redirectUri),
          const SizedBox(height: Space.l),
          Field(
            label: 'Client ID',
            controller: _id,
            hint: '….apps.googleusercontent.com',
            action: TextInputAction.next,
          ),
          const SizedBox(height: Space.l),
          Field(
            label: 'Client secret',
            controller: _secret,
            secret: true,
            action: TextInputAction.done,
            onSubmitted: (_) => _saveClient(),
          ),
        ] else ...[
          Text(
            'Your Google client is saved. Sign in with the account whose albums you want to fill, and allow both Google Photos items.',
            style: type.body,
          ),
          TextLink('Use another client', onTap: _busy ? null : () => setState(() => _editClient = true)),
        ],
        if (_error.isNotEmpty) ...[const SizedBox(height: Space.l), Note(_error, kind: NoteKind.error)],
        const SizedBox(height: Space.xl),
        if (_editClient)
          FoldButton('Save client', busy: _busy, onTap: _saveClient)
        else
          FoldButton(_waiting && _busy ? 'Waiting for Google' : 'Sign in with Google', busy: _busy, onTap: _signIn),
      ],
    );
  }
}

const googleGuideUrl = 'https://github.com/bergercookie/share-gphotos-immich/blob/master/docs/google-photos.md';
