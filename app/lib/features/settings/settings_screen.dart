import 'package:material_ui/material_ui.dart';

import '../../data/api.dart';
import '../../data/app_state.dart';
import '../../data/models.dart';
import '../../data/version.dart';
import '../../theme/theme.dart';
import '../../ui/controls.dart';
import '../../ui/icons.dart';
import '../../ui/page.dart';
import '../onboarding/connect_forms.dart';

const _intervals = {5: '5 minutes', 15: '15 minutes', 60: 'Hour', 360: '6 hours', 1440: 'Day'};

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  String _error = '';
  String? _editing;

  Future<void> _run(Future<void> Function(AppState app) work) async {
    final app = AppScope.read(context);
    setState(() => _error = '');
    try {
      await work(app);
      await app.refresh();
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final s = app.status;
    return PageBody(
      title: 'Settings',
      maxWidth: Shape.reading,
      children: [
        if (_error.isNotEmpty) ...[Note(_error, kind: NoteKind.error), const SizedBox(height: Space.l)],
        _section('Connections', [
          _connection(
            side: 'immich',
            name: 'Immich',
            detail: s.immich.connected ? '${s.immich.user} at ${s.immich.url}' : 'Not connected',
            problem: s.immich.problem,
            connected: s.immich.connected,
            form: ImmichForm(onDone: () => setState(() => _editing = null)),
          ),
          const Padding(
            padding: EdgeInsets.symmetric(vertical: Space.m),
            child: Rule(),
          ),
          _connection(
            side: 'google',
            name: 'Google Photos',
            detail: s.google.connected ? s.google.email : 'Only needed for albums that should fill themselves',
            problem: s.google.problem,
            connected: s.google.connected,
            form: GoogleForm(onDone: () => setState(() => _editing = null)),
          ),
        ]),
        _section('Compare albums every', [
          _Options(
            options: _intervals,
            value: s.syncMinutes,
            onChanged: (v) => _run((app) => app.api.call('PUT', '/settings', body: {'sync_minutes': v})),
          ),
        ]),
        _section('Appearance', [
          _Options(
            options: const {ThemeMode.system: 'Like the device', ThemeMode.light: 'Light', ThemeMode.dark: 'Dark'},
            value: app.themeMode,
            onChanged: app.setThemeMode,
          ),
        ]),
        _section('Account', [
          Text(
            'Logged in as ${s.username}. The username and password are set on the server.',
            style: context.type.body,
          ),
          const SizedBox(height: Space.l),
          Wrap(
            spacing: Space.m,
            runSpacing: Space.m,
            children: [
              PlainButton('Log out', glyph: Glyph.logout, onTap: () => _run((app) => app.logout())),
              PlainButton('Log out on all devices', onTap: () => _run((app) => app.logout(everywhere: true))),
            ],
          ),
        ]),
        _section('About', [_About(serverVersion: s.version)]),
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
    required String side,
    required String name,
    required String detail,
    required String problem,
    required bool connected,
    required Widget form,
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
            onAction: () => _run((app) => app.api.call('POST', '/connections/$side/resume')),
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
                  final yes = await confirm(
                    context,
                    title: 'Disconnect $name?',
                    text: 'Twofold deletes its saved access. Your photos and pairs stay, and syncing continues once you connect again.',
                    action: 'Disconnect',
                  );
                  if (yes) await _run((app) => app.api.call('DELETE', '/connections/$side'));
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

/// Decides what to say after comparing this build with the published ones.
({String text, String? url}) updateMessage(String current, {Release? stable, Release? nightly}) {
  final mine = Version.parse(current);
  if (!mine.isRelease) return (text: 'This is a development build, so it cannot be compared.', url: null);
  // Nightly builds follow the nightlies until a newer release appears.
  final newest = [
    ?stable,
    if (mine.isNightly) ?nightly,
  ].fold<Release?>(null, (best, r) => best == null || r.version.compareTo(best.version) > 0 ? r : best);
  if (newest == null) return (text: 'No version has been published yet.', url: null);
  if (newest.version.compareTo(mine) > 0) {
    return (text: 'Version ${newest.version} is available. You have $mine.', url: newest.url);
  }
  return (text: 'You have the latest version.', url: null);
}

class _About extends StatefulWidget {
  const _About({required this.serverVersion});

  final String serverVersion;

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
      final r = await AppScope.read(context).api.updates();
      if (mounted) setState(() => _result = updateMessage(appVersion, stable: r.stable, nightly: r.nightly));
    } on ApiException catch (e) {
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
        row('App', Text('Version $appVersion', style: type.strong)),
        const Rule(),
        row('Server', Text('Version ${widget.serverVersion}', style: type.strong)),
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
                  applicationName: 'Twofold',
                  applicationVersion: appVersion,
                  applicationLegalese: 'MIT License. Copyright Nikos Koukis',
                ),
              ),
            ],
          ),
        ),
        const Rule(),
        row('Source', _InlineLink('bergercookie/share-gphotos-immich', onTap: () => openLink(repositoryUrl))),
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
