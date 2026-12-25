import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../platform/photos.dart';
import 'api.dart';
import 'models.dart';
import 'share_draft.dart';

/// Keeps the phone's session token in the Android Keystore's protection.
class SessionStore {
  const SessionStore();

  static const _storage = FlutterSecureStorage();

  Future<String?> read() async {
    try {
      return await _storage.read(key: 'session');
    } on Exception {
      return null; // e.g. restored to another phone: log in again
    }
  }

  Future<void> write(String? token) =>
      token == null ? _storage.delete(key: 'session') : _storage.write(key: 'session', value: token);
}

enum Phase { starting, signedOut, signedIn, unreachable }

/// What the whole app knows: the session, the server's state and settings.
class AppState extends ChangeNotifier with WidgetsBindingObserver {
  AppState({required this.prefs, required this.photos, this.sessions = const SessionStore(), this.connect = Api.new}) {
    themeMode = ThemeMode.values.asNameMap()[prefs.getString('theme')] ?? ThemeMode.system;
    draft = ShareDraft(this);
    WidgetsBinding.instance.addObserver(this);
  }

  final SharedPreferences prefs;
  final PhotoPlatform photos;
  final SessionStore sessions;
  final Api Function(Uri base, {String? token}) connect;

  late final ShareDraft draft;
  late ThemeMode themeMode;
  Phase phase = Phase.starting;
  String problem = '';
  Api? _api;
  ServerStatus? _status;
  Timer? _poll;

  Api get api => _api!;
  ServerStatus get status => _status!;
  String get savedServer => prefs.getString('server') ?? '';

  Future<void> start() async {
    phase = Phase.starting;
    notifyListeners();
    String? token;
    Uri? base = Uri.base;
    if (!kIsWeb) {
      token = await sessions.read();
      base = token == null ? null : Uri.tryParse(savedServer);
    }
    if (base == null) return _set(Phase.signedOut);
    _use(connect(Uri.parse(base.origin), token: token));
    try {
      _status = await api.status();
      _set(Phase.signedIn);
      await draft.resume();
    } on ApiException catch (e) {
      problem = e.message;
      _set(e.status == 401 ? Phase.signedOut : Phase.unreachable);
    }
  }

  void _use(Api api) {
    _api = api..onSignedOut = _signedOut;
  }

  void _set(Phase p) {
    phase = p;
    _schedule();
    notifyListeners();
  }

  Future<void> login(String server, String username, String password) async {
    final base = kIsWeb ? Uri.parse(Uri.base.origin) : parseServerAddress(server);
    final token = await connect(base).login(username.trim(), password);
    if (!kIsWeb) {
      await sessions.write(token);
      await prefs.setString('server', base.toString());
    }
    _use(connect(base, token: token));
    _status = await api.status();
    _set(Phase.signedIn);
    unawaited(draft.resume());
  }

  Future<void> logout({bool everywhere = false}) async {
    try {
      await api.call('POST', everywhere ? '/auth/logout-all' : '/auth/logout');
    } on ApiException catch (e) {
      // Without the server, the phone can still forget its token. A browser
      // cannot drop the cookie itself, so there the failure must be shown.
      if (e.status != 401 && (kIsWeb || everywhere)) rethrow;
    }
    _signedOut();
  }

  void _signedOut() {
    if (phase != Phase.signedIn) return;
    if (!kIsWeb) unawaited(sessions.write(null));
    _set(Phase.signedOut);
  }

  /// Fetches the server's state. Failures keep the last known state.
  Future<void> refresh() async {
    try {
      _status = await api.status();
      problem = '';
    } on ApiException catch (e) {
      problem = e.message;
    }
    if (phase == Phase.signedIn) {
      _schedule();
      notifyListeners();
    }
  }

  void _schedule() {
    _poll?.cancel();
    if (phase != Phase.signedIn) return;
    final busy = status.pending > 0 || status.pairs.any((p) => p.syncing);
    _poll = Timer(Duration(seconds: busy ? 3 : 30), refresh);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (phase != Phase.signedIn) return;
    if (state == AppLifecycleState.resumed) unawaited(refresh());
    if (state == AppLifecycleState.paused) _poll?.cancel();
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    themeMode = mode;
    notifyListeners();
    await prefs.setString('theme', mode.name);
  }

  /// A protected picture from the server.
  ImageProvider? picture(String path, {String version = ''}) => NetworkImage(
    api.url(path, version.isEmpty ? null : {'v': version}).toString(),
    headers: kIsWeb ? null : api.headers,
  );

  List<int> get lastPairs => (jsonDecode(prefs.getString('last-pairs') ?? '[]') as List).cast<int>();

  @override
  void dispose() {
    _poll?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}

/// Gives widgets access to the [AppState].
class AppScope extends InheritedNotifier<AppState> {
  const AppScope({super.key, required AppState state, required super.child}) : super(notifier: state);

  static AppState of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<AppScope>()!.notifier!;
  static AppState read(BuildContext context) => context.getInheritedWidgetOfExactType<AppScope>()!.notifier!;
}
