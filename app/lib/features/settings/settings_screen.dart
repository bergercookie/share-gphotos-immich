import 'package:material_ui/material_ui.dart';

import '../../data/app_state.dart';
import '../../data/failure.dart';
import '../../data/models.dart';
import '../../data/releases.dart';
import '../../data/version.dart';
import '../../theme/theme.dart';
import '../../ui/controls.dart';
import '../../ui/icons.dart';
import '../../ui/page.dart';
import '../onboarding/connect_forms.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  Side? _editing;

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    return PageBody(
      title: 'Settings',
      maxWidth: Shape.reading,
      children: [
        _section('Connections', [
          _connection(
            side: Side.immich,
            name: 'Immich',
            detail: '${app.immichUser} at ${app.immichAddress}',
            problem: app.immichProblem,
            connected: true,
            form: ImmichForm(onDone: () => setState(() => _editing = null)),
            forget: app.disconnectImmich,
            warning: 'The app forgets its key. To make the key useless everywhere, also delete “share-gphotos-immich” under API keys in Immich. Your photos and pairs stay.',
          ),
          const Padding(
            padding: EdgeInsets.symmetric(vertical: Space.m),
            child: Rule(),
          ),
          _connection(
            side: Side.google,
            name: 'Google Photos',
            detail: app.googleConnected ? 'Connected' : 'Only needed for albums that should fill themselves',
            problem: app.googleProblem,
            connected: app.googleConnected,
            form: GoogleForm(onDone: () => setState(() => _editing = null)),
            forget: app.disconnectGoogle,
            warning: 'The app stops using your Google account. To withdraw its access as well, remove it at myaccount.google.com/connections. Your photos and pairs stay.',
          ),
        ]),
        _section('Appearance', [
          _Options(
            options: const {ThemeMode.system: 'Like the phone', ThemeMode.light: 'Light', ThemeMode.dark: 'Dark'},
            value: app.themeMode,
            onChanged: app.setThemeMode,
          ),
        ]),
        _section('About', [const _About()]),
      ],
    );
  }

  Widget _section(String title, List<Widget> children) => Padding(
    padding: const EdgeInsets.only(bottom: Space.xxl),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(header: true, child: Text(title, style: context.type.heading)),
        const SizedBox(height: Space.m),
        Sheet(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
        ),
      ],
    ),
  );

  Widget _connection({
    required Side side,
    required String name,
    required String detail,
    required String problem,
    required bool connected,
    required Widget form,
    required Future<void> Function() forget,
    required String warning,
  }) {
    final open = _editing == side;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(name, style: context.type.name),
        Text(detail, style: context.type.soft),
        if (problem.isNotEmpty) ...[
          const SizedBox(height: Space.m),
          Note(
            problem,
            kind: NoteKind.error,
            action: 'Check again',
            onAction: () => AppScope.read(context).checkAgain(side),
          ),
        ],
        Wrap(
          spacing: Space.xl,
          children: [
            TextLink(
              open ? 'Cancel' : (connected ? 'Connect again' : 'Connect'),
              onTap: () => setState(() => _editing = open ? null : side),
            ),
            if (connected && !open)
              TextLink(
                'Disconnect',
                onTap: () async {
                  final yes = await confirm(context, title: 'Disconnect $name?', text: warning, action: 'Disconnect');
                  if (yes) await forget();
                },
              ),
          ],
        ),
        if (open) ...[const SizedBox(height: Space.m), form],
      ],
    );
  }
}

/// A row of choices of which one is active.
class _Options<T> extends StatelessWidget {
  const _Options({required this.options, required this.value, required this.onChanged});

  final Map<T, String> options;
  final T value;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Wrap(
      spacing: Space.s,
      runSpacing: Space.s,
      children: [
        for (final MapEntry(key: v, value: label) in options.entries)
          Tappable(
            label: label,
            selected: v == value,
            onTap: () => onChanged(v),
            builder: (context, hovered, _) => Container(
              padding: const EdgeInsets.symmetric(horizontal: Space.l, vertical: 11),
              decoration: BoxDecoration(
                color: v == value ? p.blue : (hovered ? p.board : p.sheet),
                borderRadius: Shape.corner,
                border: Border.all(color: v == value ? p.blue : p.inkSoft, width: Shape.stroke),
              ),
              child: Text(label, style: context.type.strong.copyWith(color: v == value ? p.onBlue : p.ink)),
            ),
          ),
      ],
    );
  }
}

class _About extends StatefulWidget {
  const _About();

  @override
  State<_About> createState() => _AboutState();
}

class _AboutState extends State<_About> {
  bool _busy = false, _failed = false;
  ({String text, String? url})? _result;

  Future<void> _check() async {
    setState(() {
      _busy = true;
      _failed = false;
      _result = null;
    });
    try {
      final latest = await fetchLatest(AppScope.read(context).client);
      if (mounted) setState(() => _result = updateMessage(appVersion, latest));
    } on Failure catch (e) {
      if (mounted) {
        setState(() {
          _failed = true;
          _result = (text: e.message, url: null);
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final type = context.type;
    Widget row(String label, Widget value) => Padding(
      padding: const EdgeInsets.symmetric(vertical: Space.m),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 120, child: Text(label, style: type.soft)),
          Expanded(child: value),
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        row('Version', Text(appVersion, style: type.strong)),
        const Rule(),
        row('Made by', Text('Nikos Koukis', style: type.strong)),
        const Rule(),
        row(
          'License',
          Wrap(
            spacing: Space.l,
            children: [
              Text('MIT', style: type.strong),
              _InlineLink(
                'Licenses of included software',
                onTap: () => showLicensePage(
                  context: context,
                  applicationName: 'share-gphotos-immich',
                  applicationVersion: appVersion,
                  applicationLegalese: 'MIT License. Copyright Nikos Koukis',
                ),
              ),
            ],
          ),
        ),
        const Rule(),
        row('Source', _InlineLink(repository, onTap: () => openLink(repositoryUrl))),
        const SizedBox(height: Space.l),
        if (_result case final r?) ...[
          Note(
            r.text,
            kind: _failed ? NoteKind.error : NoteKind.info,
            action: r.url == null ? null : 'Get it',
            onAction: r.url == null ? null : () => openLink(r.url!),
          ),
          const SizedBox(height: Space.l),
        ],
        Align(
          alignment: Alignment.centerLeft,
          child: PlainButton('Check latest version', glyph: Glyph.refresh, busy: _busy, onTap: _check),
        ),
      ],
    );
  }
}

class _InlineLink extends StatelessWidget {
  const _InlineLink(this.text, {required this.onTap});

  final String text;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Transform.translate(
    offset: const Offset(0, -Space.m),
    child: TextLink(text, onTap: onTap),
  );
}
