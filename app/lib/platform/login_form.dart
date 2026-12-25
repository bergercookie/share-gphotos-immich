import 'package:material_ui/material_ui.dart';

import 'login_form_native.dart' if (dart.library.js_interop) 'login_form_web.dart' as impl;

typedef LoginSubmit = void Function(String username, String password);

/// The username and password fields with their button.
///
/// Password managers must be able to fill this in, always:
/// - In browsers it is a real HTML form, present as soon as the page is. The
///   inputs Flutter makes itself exist only while a field has focus, so
///   Bitwarden and others would not find them.
/// - On Android it is an autofill group with the right hints.
Widget loginForm({required bool busy, required LoginSubmit onSubmit}) =>
    impl.LoginForm(key: const ValueKey('login-form'), busy: busy, onSubmit: onSubmit);
