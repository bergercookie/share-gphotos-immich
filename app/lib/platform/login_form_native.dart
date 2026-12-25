import 'package:material_ui/material_ui.dart';

import '../theme/theme.dart';
import '../ui/controls.dart';
import 'login_form.dart';

class LoginForm extends StatefulWidget {
  const LoginForm({super.key, required this.busy, required this.onSubmit});

  final bool busy;
  final LoginSubmit onSubmit;

  @override
  State<LoginForm> createState() => _LoginFormState();
}

class _LoginFormState extends State<LoginForm> {
  final _username = TextEditingController(), _password = TextEditingController();

  @override
  void dispose() {
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  void _submit() => widget.onSubmit(_username.text, _password.text);

  @override
  Widget build(BuildContext context) => AutofillGroup(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Field(
          label: 'Username',
          controller: _username,
          autofill: const [AutofillHints.username],
          action: TextInputAction.next,
        ),
        const SizedBox(height: Space.l),
        Field(
          label: 'Password',
          controller: _password,
          secret: true,
          autofill: const [AutofillHints.password],
          action: TextInputAction.done,
          onSubmitted: (_) => _submit(),
        ),
        const SizedBox(height: Space.xl),
        FoldButton('Log in', expand: true, busy: widget.busy, onTap: _submit),
      ],
    ),
  );
}
