import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show ImmutableBuffer;

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../platform/phone.dart';
import 'engine.dart';
import 'failure.dart';
import 'google.dart';
import 'immich.dart';
import 'library.dart';
import 'models.dart';
import 'share_draft.dart';

/// Keeps the Immich key, encrypted with a key from the Android Keystore.
class Secrets {
  const Secrets();

  static const _storage = FlutterSecureStorage();

  Future<String?> read(String name) async {
    try {
      return await _storage.read(key: name);
    } on Exception {
      return null; // unreadable, for example after a restore: connect again
    }
  }

  Future<void> write(String name, String? value) =>
      value == null ? _storage.delete(key: name) : _storage.write(key: name, value: value);
}

/// What the whole app knows: connections, pairs, photos and settings.
class AppState extends ChangeNotifier with WidgetsBindingObserver {
  AppState({
    required this.prefs,
    required this.phone,
    required this.client,
    required this.folder,
    this.secrets = const Secrets(),
    Duration retry = const Duration(seconds: 5),
  }) {
    themeMode = ThemeMode.values.asNameMap()[prefs.getString('theme')] ?? ThemeMode.system;
    library = Library(File('${folder.path}/library.json'));
    engine = Engine(
      library: library,
      phone: phone,
      immich: () => immichProblem.isEmpty ? _immich : null,
      google: () => googleReady ? google : null,
      onChanged: notifyListeners,
      onAccessLost: _accessLost,
      retry: retry,
    );
    WidgetsBinding.instance.addObserver(this);
  }

  final SharedPreferences prefs;
  final Phone phone;
  final http.Client client;
  final Directory folder;
  final Secrets secrets;

  late final Library library;
  late final Engine engine;
  late final ShareDraft draft = ShareDraft(_suggestPairs);
  late final GooglePhotos google = GooglePhotos(client, phone);
  late ThemeMode themeMode;

  bool started = false;
  Immich? _immich;
  String immichProblem = '';

  /// Something that went wrong outside any screen, such as an unreadable share.
  String problem = '';

  List<Pair> get pairs => library.pairs;
  Immich? get immich => _immich;
  String get immichUser => prefs.getString('immich-user') ?? '';
  String get immichAddress => prefs.getString('immich-address') ?? '';
  bool get googleConnected => prefs.getBool('google') ?? false;
  String get googleProblem => prefs.getString('google-problem') ?? '';
  bool get googleReady => googleConnected && googleProblem.isEmpty;

  Future<void> start() async {
    await library.load();
    final key = await secrets.read('immich-key');
    if (key != null && immichAddress.isNotEmpty) {
      _immich = Immich(client, Uri.parse(immichAddress), key, major: prefs.getInt('immich-major') ?? 0);
      immichProblem = prefs.getString('immich-problem') ?? '';
    }
    started = true;
    notifyListeners();
    unawaited(engine.sweep(Directory('${folder.path}/photos')));
    engine.wake();
    unawaited(compareAll());
  }

  /// Compares the watched pairs, unless that was done a moment ago.
  Future<void> compareAll({bool force = false}) async {
    for (final p in pairs.toList()) {
      final at = p.comparedAt;
      final fresh = at != null && DateTime.now().difference(at) < const Duration(minutes: 5);
      if (force || (p.watch && !fresh)) await engine.compare(p);
    }
  }

  /// Connects with a new key, made with the login or typed in. Nothing is
  /// saved unless all of it works.
  Future<void> connectImmich(String address, {String email = '', String password = '', String key = ''}) async {
    final base = parseImmichAddress(address);
    final k = key.trim().isEmpty ? await Immich.createKey(client, base, email.trim(), password) : key.trim();
    final c = Immich(client, base, k);
    await c.readVersion();
    final ({String id, String name}) user;
    try {
      user = await c.me();
    } on Failure catch (e) {
      if (e.kind == FailureKind.auth) throw const Failure('Immich does not accept this API key');
      rethrow;
    }
    if (pairs.isNotEmpty && user.id != prefs.getString('immich-user-id')) {
      throw const Failure('Your pairs belong to another Immich account. Remove them first, or use that account');
    }
    final missing = await c.missingPermissions();
    if (missing.isNotEmpty) throw Failure('The API key lacks these permissions: ${missing.join(', ')}');
    await secrets.write('immich-key', k);
    await prefs.setString('immich-address', base.toString());
    await prefs.setString('immich-user', user.name);
    await prefs.setString('immich-user-id', user.id);
    await prefs.setInt('immich-major', c.major);
    await prefs.remove('immich-problem');
    _immich = c;
    immichProblem = '';
    notifyListeners();
    engine.wake();
    unawaited(compareAll());
  }

  Future<void> disconnectImmich() async {
    await secrets.write('immich-key', null);
    _immich = null;
    immichProblem = '';
    notifyListeners();
  }

  Future<void> connectGoogle() async {
    await phone.connectGoogle();
    await prefs.setBool('google', true);
    await prefs.remove('google-problem');
    notifyListeners();
    engine.wake();
  }

  Future<void> disconnectGoogle() async {
    await prefs.setBool('google', false);
    await prefs.remove('google-problem');
    notifyListeners();
  }

  void _accessLost(Side side, String message) {
    if (side == Side.immich) immichProblem = message;
    unawaited(prefs.setString('${side.name}-problem', message));
    notifyListeners();
  }

  /// Tries again after the owner dealt with a problem.
  Future<void> checkAgain(Side side) async {
    if (side == Side.immich) immichProblem = '';
    await prefs.remove('${side.name}-problem');
    notifyListeners();
    engine.wake();
    if (side == Side.immich) await compareAll(force: true);
  }

  Future<Pair> addPair({
    required ImmichAlbum immich,
    GoogleAlbum? auto,
    String name = '',
    String url = '',
    bool backfill = false,
  }) async {
    final link = url.trim();
    final uri = Uri.tryParse(link);
    if (link.isNotEmpty &&
        (uri == null ||
            !uri.isScheme('https') ||
            !const {'photos.app.goo.gl', 'photos.google.com'}.contains(uri.host))) {
      throw const Failure('The link should start with https://photos.app.goo.gl/ or https://photos.google.com/');
    }
    final same = pairs.any(
      (p) =>
          p.immichId == immich.id && (auto == null ? p.handoff && p.googleName == name.trim() : p.googleId == auto.id),
    );
    if (same) throw const Failure('These two albums are already paired');
    final pair = Pair(
      id: library.newId(),
      immichId: immich.id,
      immichName: immich.name,
      googleId: auto?.id,
      googleName: auto?.name ?? name.trim(),
      googleUrl: auto?.url ?? link,
      cover: immich.cover,
      backfill: backfill,
    );
    pairs.add(pair);
    await library.save();
    notifyListeners();
    unawaited(engine.compare(pair));
    return pair;
  }

  void setWatch(Pair pair, bool value) {
    pair.watch = value;
    library.changed();
    notifyListeners();
  }

  Set<int> _suggestPairs() {
    final known = {for (final p in pairs) p.id};
    if (known.length == 1) return known;
    final last = (jsonDecode(prefs.getString('last-pairs') ?? '[]') as List).cast<int>();
    return known.intersection(last.toSet());
  }

  /// Queues the draft and returns the pairs it goes to.
  Future<List<Pair>> share() async {
    final chosen = [for (final id in draft.pairs) ?library.pair(id)];
    await prefs.setString('last-pairs', jsonEncode([for (final p in chosen) p.id]));
    await engine.queue(draft.photos.toList(), {for (final p in chosen) p.id});
    draft.sent();
    return chosen;
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    themeMode = mode;
    notifyListeners();
    await prefs.setString('theme', mode.name);
  }

  void setProblem(String text) {
    problem = text;
    notifyListeners();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!started) return;
    if (state == AppLifecycleState.resumed) {
      engine.wake();
      unawaited(compareAll());
    }
    if (state == AppLifecycleState.paused) unawaited(library.close());
  }

  ImageProvider? cover(Pair p) =>
      p.cover.isEmpty || _immich == null ? null : ImmichPicture(_immich!, p.cover, large: true);

  ImageProvider? picture(Item i) {
    if (i.path != null && !i.isVideo) return ResizeImage(FileImage(File(i.path!)), width: 300);
    return i.assetId == null || _immich == null ? null : ImmichPicture(_immich!, i.assetId!);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(engine.close());
    super.dispose();
  }
}

/// A picture from Immich, fetched with our key.
@immutable
class ImmichPicture extends ImageProvider<ImmichPicture> {
  const ImmichPicture(this.immich, this.assetId, {this.large = false});

  final Immich immich;
  final String assetId;
  final bool large;

  @override
  Future<ImmichPicture> obtainKey(ImageConfiguration configuration) => SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(ImmichPicture key, ImageDecoderCallback decode) =>
      OneFrameImageStreamCompleter(_load(decode));

  Future<ImageInfo> _load(ImageDecoderCallback decode) async {
    final bytes = Uint8List.fromList(await immich.thumbnail(assetId, large: large));
    final codec = await decode(await ImmutableBuffer.fromUint8List(bytes));
    return ImageInfo(image: (await codec.getNextFrame()).image);
  }

  @override
  bool operator ==(Object other) =>
      other is ImmichPicture && other.assetId == assetId && other.large == large && other.immich == immich;

  @override
  int get hashCode => Object.hash(assetId, large, immich);
}

/// Gives widgets access to the [AppState].
class AppScope extends InheritedNotifier<AppState> {
  const AppScope({super.key, required AppState state, required super.child}) : super(notifier: state);

  static AppState of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<AppScope>()!.notifier!;
  static AppState read(BuildContext context) => context.getInheritedWidgetOfExactType<AppScope>()!.notifier!;
}
