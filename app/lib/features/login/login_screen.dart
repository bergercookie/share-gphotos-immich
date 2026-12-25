import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/api.dart';
import '../../data/app_state.dart';
import '../../data/version.dart';
import '../../platform/login_form.dart';
import '../../theme/theme.dart';
import '../../ui/controls.dart';
import '../../ui/crease.dart';
import '../../ui/page.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  late final _server = TextEditingController(text: AppScope.read(context).savedServer);
  bool _busy = false;
  String _error = '';

  @override
  void dispose() {
    _server.dispose();
    super.dispose();
  }

  Future<void> _login(String username, String password) async {
    if (username.trim().isEmpty || password.isEmpty) {
      setState(() => _error = 'Enter your username and password');
      return;
    }
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      await AppScope.read(context).login(_server.text, username, password);
      TextInput.finishAutofillContext(); // offers to save the login
    } on ApiException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final type = context.type;
    final wide = MediaQuery.sizeOf(context).width >= Shape.sideNavigation;
    final form = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('Log in', style: type.title),
        const SizedBox(height: Space.xl),
        if (_error.isNotEmpty) ...[Note(_error, kind: NoteKind.error), const SizedBox(height: Space.l)],
        if (!kIsWeb) ...[
          Field(
            label: 'Server address',
            controller: _server,
            hint: 'photos-sync.example.com',
            keyboard: TextInputType.url,
            action: TextInputAction.next,
          ),
          const SizedBox(height: Space.l),
        ],
        loginForm(busy: _busy, onSubmit: _login),
        const SizedBox(height: Space.xl),
        Text('Version $appVersion', style: type.small),
      ],
    );
    final card = ConstrainedBox(constraints: const BoxConstraints(maxWidth: 400), child: form);

    if (!wide) {
      return SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(Space.xl, Space.xxl, Space.xl, Space.xl),
            child: Column(
              children: [
                const Align(alignment: Alignment.centerLeft, child: Wordmark()),
                const SizedBox(height: Space.huge),
                card,
              ],
            ),
          ),
        ),
      );
    }
    // On a wide window the page itself is the folded card.
    return Row(
      children: [
        Expanded(
          child: ClipPath(
            clipper: const _LeftLeaf(),
            child: ColoredBox(
              color: p.rail,
              child: Padding(
                padding: const EdgeInsets.all(Space.huge),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wordmark(color: p.onRail),
                    const Spacer(),
                    Text(
                      'One photo,\ntwo albums.',
                      style: type.cover.copyWith(color: p.onRail),
                    ),
                    const SizedBox(height: Space.l),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 380),
                      child: Text(
                        'Share once, and your pictures land in both Immich and Google Photos.',
                        style: type.body.copyWith(color: p.onRailSoft),
                      ),
                    ),
                    const SizedBox(height: Space.xxl),
                  ],
                ),
              ),
            ),
          ),
        ),
        Expanded(
          child: Center(
            child: SingleChildScrollView(padding: const EdgeInsets.all(Space.huge), child: card),
          ),
        ),
      ],
    );
  }
}

class _LeftLeaf extends CustomClipper<Path> {
  const _LeftLeaf();

  @override
  Path getClip(Size size) => Path()
    ..lineTo(size.width, 28)
    ..lineTo(size.width, size.height)
    ..lineTo(0, size.height - 28);

  @override
  bool shouldReclip(_LeftLeaf old) => false;
}
