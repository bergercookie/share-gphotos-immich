import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../data/app_state.dart';
import '../../data/failure.dart';
import '../../data/immich.dart';
import '../../data/releases.dart';
import '../../theme/theme.dart';
import '../../ui/controls.dart';
import '../../ui/icons.dart';
import '../../ui/page.dart';

Future<void> openLink(String url) => launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);

/// Connects Immich, with the owner's login or an API key.
class ImmichForm extends StatefulWidget {
  const ImmichForm({super.key, required this.onDone});

  final VoidCallback onDone;

  @override
  State<ImmichForm> createState() => _ImmichFormState();
}

class _ImmichFormState extends State<ImmichForm> {
  late final _address = TextEditingController(text: AppScope.read(context).immichAddress);
  final _email = TextEditingController(), _password = TextEditingController(), _key = TextEditingController();
  bool _byKey = false, _busy = false;
  String _error = '';

  @override
  void dispose() {
    for (final c in [_address, _email, _password, _key]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _connect() async {
    final complete = _byKey ? _key.text.trim().isNotEmpty : _email.text.trim().isNotEmpty && _password.text.isNotEmpty;
    if (!complete) {
      setState(() => _error = _byKey ? 'Enter the API key' : 'Enter your email and password');
      return;
    }
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      final app = AppScope.read(context);
      if (_byKey) {
        await app.connectImmich(_address.text, key: _key.text);
      } else {
        await app.connectImmich(_address.text, email: _email.text, password: _password.text);
        TextInput.finishAutofillContext(); // offers to save the login
      }
      app.phone.allowNotifications().ignore();
      if (mounted) widget.onDone();
    } on Failure catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final open = _address.text.trim().startsWith('http://');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Field(
          label: 'Immich address',
          controller: _address,
          hint: 'https://photos.example.com',
          keyboard: TextInputType.url,
          action: TextInputAction.next,
          onChanged: (_) => setState(() {}),
          help: open ? 'Without https, others on the same network could read your login and photos.' : null,
        ),
        const SizedBox(height: Space.l),
        // Password managers only fill both fields when they are in one group.
        if (!_byKey)
          AutofillGroup(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Field(
                  label: 'Email',
                  controller: _email,
                  keyboard: TextInputType.emailAddress,
                  autofill: const [AutofillHints.username, AutofillHints.email],
                  action: TextInputAction.next,
                ),
                const SizedBox(height: Space.l),
                Field(
                  label: 'Password',
                  controller: _password,
                  secret: true,
                  autofill: const [AutofillHints.password],
                  action: TextInputAction.done,
                  onSubmitted: (_) => _connect(),
                ),
              ],
            ),
          )
        else
          Field(
            label: 'API key',
            controller: _key,
            secret: true,
            action: TextInputAction.done,
            onSubmitted: (_) => _connect(),
          ),
        const SizedBox(height: Space.m),
        if (_byKey) ...[
          Text('In Immich, open Account settings, then API keys. Allow these permissions:', style: context.type.small),
          const SizedBox(height: Space.xs),
          SelectableText(immichPermissions.join(', '), style: context.type.smallStrong),
        ] else
          Text(
            'Used once, to create an API key that can only read and add photos. The app does not keep your password.',
            style: context.type.small,
          ),
        if (_error.isNotEmpty) ...[const SizedBox(height: Space.l), Note(_error, kind: NoteKind.error)],
        const SizedBox(height: Space.xl),
        Wrap(
          spacing: Space.xl,
          runSpacing: Space.s,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            FoldButton('Connect Immich', busy: _busy, onTap: _connect),
            TextLink(
              _byKey ? 'Use email and password' : 'Use an API key',
              onTap: _busy
                  ? null
                  : () => setState(() {
                      _byKey = !_byKey;
                      _error = '';
                    }),
            ),
          ],
        ),
      ],
    );
  }
}

/// Connects Google Photos through Google's own screen on this phone.
class GoogleForm extends StatefulWidget {
  const GoogleForm({super.key, required this.onDone});

  final VoidCallback onDone;

  @override
  State<GoogleForm> createState() => _GoogleFormState();
}

class _GoogleFormState extends State<GoogleForm> {
  late final Future<String> _fingerprint = AppScope.read(context).phone.fingerprint();
  bool _busy = false;
  String _error = '';

  Future<void> _connect() async {
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      await AppScope.read(context).connectGoogle();
      if (mounted) widget.onDone();
    } on Failure catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final type = context.type;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Google only lets apps from your own Google Cloud project upload for you. Setting one up is free, and you do it once. Register these two values:',
          style: type.body,
        ),
        const SizedBox(height: Space.l),
        Text('Package name', style: type.smallStrong),
        const SizedBox(height: Space.xs + 2),
        const CopyBox('io.github.bergercookie.share_gphotos_immich'),
        const SizedBox(height: Space.l),
        Text('SHA-1 certificate fingerprint', style: type.smallStrong),
        const SizedBox(height: Space.xs + 2),
        FutureBuilder(
          future: _fingerprint,
          builder: (_, s) => CopyBox(s.data ?? '…', key: ValueKey(s.data)),
        ),
        TextLink('Step-by-step guide', glyph: Glyph.external, onTap: () => openLink(_guide)),
        if (_error.isNotEmpty) ...[const SizedBox(height: Space.s), Note(_error, kind: NoteKind.error)],
        const SizedBox(height: Space.l),
        FoldButton('Connect Google Photos', busy: _busy, onTap: _connect),
      ],
    );
  }
}

const _guide = '$repositoryUrl/blob/master/docs/google-photos.md';
