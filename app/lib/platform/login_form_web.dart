import 'dart:js_interop';

import 'package:material_ui/material_ui.dart';
import 'package:web/web.dart' as web;

import '../theme/theme.dart';
import 'login_form.dart';

/// A real HTML form inside the Flutter page. See [loginForm] for why.
class LoginForm extends StatefulWidget {
  const LoginForm({super.key, required this.busy, required this.onSubmit});

  final bool busy;
  final LoginSubmit onSubmit;

  @override
  State<LoginForm> createState() => _LoginFormState();
}

class _LoginFormState extends State<LoginForm> {
  final _form = web.HTMLFormElement();
  final _style = web.HTMLStyleElement();
  late final _username = _input('username', 'text');
  late final _password = _input('current-password', 'password');
  final _button = web.HTMLButtonElement();

  web.HTMLInputElement _input(String autocomplete, String type) => web.HTMLInputElement()
    ..id = type == 'password' ? 'password' : 'username'
    ..name = type == 'password' ? 'password' : 'username'
    ..type = type
    ..required = true
    ..autocomplete = autocomplete
    ..setAttribute('autocapitalize', 'none')
    ..setAttribute('spellcheck', 'false');

  web.HTMLElement _label(String text, web.HTMLInputElement input) => web.HTMLLabelElement()
    ..htmlFor = input.id
    ..append(web.HTMLSpanElement()..textContent = text)
    ..append(input);

  @override
  void initState() {
    super.initState();
    _button
      ..type = 'submit'
      ..append(web.HTMLSpanElement());
    _form
      ..id = 'login'
      // Never used, because submitting is handled below, but it tells password
      // managers that this form logs in here.
      ..action = '/api/v1/auth/login'
      ..method = 'post'
      ..append(_style)
      ..append(_label('Username', _username))
      ..append(_label('Password', _password))
      ..append(_button);
    void submit(web.Event e) {
      e.preventDefault();
      if (!widget.busy) widget.onSubmit(_username.value, _password.value);
    }

    _form.addEventListener('submit', submit.toJS);
  }

  @override
  void didUpdateWidget(LoginForm old) {
    super.didUpdateWidget(old);
    _button.disabled = widget.busy;
    _button.firstElementChild!.textContent = widget.busy ? 'Logging in…' : 'Log in';
  }

  static String _css(Color c) => 'rgb(${(c.r * 255).round()} ${(c.g * 255).round()} ${(c.b * 255).round()} / ${c.a})';

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final p = context.palette;
    final type = context.type;
    final body = type.body.fontSize, small = type.smallStrong.fontSize;
    const depth = Shape.creaseSmall, pressed = Shape.creasePressed;
    String fold(double d) => 'polygon(0 0,50% ${d}px,100% 0,100% calc(100% - ${d}px),50% 100%,0 calc(100% - ${d}px))';
    _button.firstElementChild!.textContent = widget.busy ? 'Logging in…' : 'Log in';
    _style.textContent =
        '''
@font-face{font-family:TwofoldText;font-weight:400;src:url(assets/assets/fonts/Commissioner-Regular.ttf)}
@font-face{font-family:TwofoldText;font-weight:600;src:url(assets/assets/fonts/Commissioner-SemiBold.ttf)}
#login{display:flex;flex-direction:column;gap:${Space.l}px;margin:0;padding:3px 0;color-scheme:${p.brightness.name};font:400 ${body}px/1.5 TwofoldText,sans-serif;color:${_css(p.ink)}}
#login *{box-sizing:border-box;font-family:inherit}
#login label{display:grid;gap:6px;font-size:${small}px;font-weight:600;line-height:1.4}
#login input{width:100%;height:${Shape.control}px;padding:0 ${Space.l}px;margin:0;font-size:${body}px;font-weight:400;color:${_css(p.ink)};background:${_css(p.sheet)};border:${Shape.stroke}px solid ${_css(p.inkSoft)};border-radius:2px;outline:none}
#login input:focus{border-color:${_css(p.blue)};box-shadow:0 0 0 1px ${_css(p.blue)}}
#login input:-webkit-autofill{-webkit-text-fill-color:${_css(p.ink)};box-shadow:0 0 0 99px ${_css(p.sheet)} inset;caret-color:${_css(p.ink)}}
#login button{height:${Shape.control + depth}px;margin-top:${Space.s}px;padding:0;border:0;background:none;cursor:pointer;outline:none}
#login button span{display:grid;place-items:center;height:100%;font-size:${body}px;font-weight:600;color:${_css(p.onBlue)};background:linear-gradient(90deg,${_css(p.blue)} 50%,${_css(Color.lerp(p.blue, p.sheet, 0.13)!)} 50%);clip-path:${fold(depth)};transition:clip-path ${Motion.quick(context).inMilliseconds}ms}
#login button:active span{clip-path:${fold(pressed)}}
#login button:hover span{background:linear-gradient(90deg,${_css(p.blueLit)} 50%,${_css(Color.lerp(p.blueLit, p.sheet, 0.13)!)} 50%)}
#login button:focus-visible{box-shadow:0 0 0 2.5px ${_css(p.ink)}}
''';
  }

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 262,
    child: HtmlElementView.fromTagName(
      tagName: 'div',
      onElementCreated: (host) => (host as web.HTMLElement).append(_form),
    ),
  );
}
