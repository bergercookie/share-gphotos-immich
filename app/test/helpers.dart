import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:twofold/app.dart';
import 'package:twofold/data/api.dart';
import 'package:twofold/data/app_state.dart';
import 'package:twofold/data/models.dart';
import 'package:twofold/platform/photos.dart';

Json pairJson(int id, String name, {bool handoff = false, int waiting = 0, int failed = 0}) => {
  'id': id,
  'immich_name': name,
  'google_name': name,
  'google_url': '',
  'google_mode': handoff ? 'handoff' : 'auto',
  'cover': '',
  'auto_sync': true,
  'syncing': false,
  'synced_at': null,
  'sync_error': '',
  'total': 3,
  'pending': 0,
  'failed': failed,
  'waiting': waiting,
};

Json itemJson(int id, int pairId, {String google = 'done', String error = ''}) => {
  'id': id,
  'link_id': pairId,
  'name': 'IMG_$id.jpg',
  'mime': 'image/jpeg',
  'source': 'share',
  'thumb': false,
  'created_at': '2026-01-02T03:04:05Z',
  'immich': {'state': 'done', 'error': '', 'retry_at': null},
  'google': {'state': google, 'error': error, 'retry_at': null},
};

/// Imitates the server's answers and records the requests.
class FakeServer {
  bool signedIn = true, immich = true;
  List<Json> pairs = [];
  List<Json> items = [];
  final List<http.Request> requests = [];
  final Map<String, http.Response Function(http.Request)> on = {};

  static http.Response json(Object? body, [int status = 200]) =>
      http.Response.bytes(utf8.encode(jsonEncode(body)), status);

  Json get _status => {
    'username': 'nikos',
    'version': '0.1.0',
    'connections': {
      'immich': {
        'connected': immich,
        'url': immich ? 'https://immich.example.com' : '',
        'user': immich ? 'Nikos' : '',
        'problem': '',
        'permissions': <String>[],
      },
      'google': {
        'configured': false,
        'connected': false,
        'client_id': '',
        'email': '',
        'problem': '',
        'redirect_uri': 'https://photos.example.com/api/v1/google/callback',
      },
    },
    'links': pairs,
    'queue': {'pending': 0, 'failed': 0, 'waiting': 0},
    'sync_minutes': 15,
  };

  Future<http.Response> _answer(http.Request r) async {
    requests.add(r);
    final path = r.url.path.replaceFirst('/api/v1', '');
    if (on['${r.method} $path'] case final f?) return f(r);
    if (path == '/auth/login') {
      signedIn = true;
      return json({'token': 'a-token'});
    }
    if (!signedIn) {
      return json({
        'error': {'code': 'signed_out', 'message': 'Log in first'},
      }, 401);
    }
    return switch (path) {
      '/status' => json(_status),
      '/items' => json(items),
      '/immich/albums' => json([
        {'id': 'a', 'name': 'Crete', 'count': 9},
      ]),
      _ => json(null),
    };
  }

  Api connect(Uri base, {String? token}) => Api(base, token: token, client: MockClient(_answer));
}

class FakePhoto extends LocalPhoto {
  FakePhoto(this.name, {this.fails = false});

  @override
  final String name;
  bool fails;
  bool discarded = false;
  List<int>? sentTo;

  @override
  int get size => 10;
  @override
  DateTime? get taken => null;
  @override
  ImageProvider? get preview => null;
  @override
  Json? toJson() => {'name': name};
  @override
  Future<void> discard() async => discarded = true;

  @override
  Future<List<Item>> upload(Api api, List<int> pairIds, void Function(double) onProgress) async {
    if (fails) throw const ApiException('The connection broke');
    onProgress(1);
    sentTo = pairIds;
    return [for (final p in pairIds) Item(itemJson(p * 100, p, google: 'manual'))];
  }
}

class FakePhotos implements PhotoPlatform {
  final shared = StreamController<List<LocalPhoto>>.broadcast();
  final List<LocalPhoto> handedOver = [];

  @override
  Stream<List<LocalPhoto>> get incoming => shared.stream;
  @override
  bool get canHandOff => true;
  @override
  Future<List<LocalPhoto>> pick() async => [FakePhoto('picked.jpg')];
  @override
  LocalPhoto? restore(Json saved) => FakePhoto(saved['name'] as String);
  @override
  Future<LocalPhoto> download(Api api, Item item) async => FakePhoto(item.name);
  @override
  Future<HandOff> handOff(List<LocalPhoto> photos) async {
    handedOver.addAll(photos);
    return HandOff.opened;
  }
}

class FakeSessions implements SessionStore {
  FakeSessions(this.token);
  String? token;
  @override
  Future<String?> read() async => token;
  @override
  Future<void> write(String? token) async => this.token = token;
}

class TestApp {
  TestApp(this.state, this.server, this.photos, this.sessions);
  final AppState state;
  final FakeServer server;
  final FakePhotos photos;
  final FakeSessions sessions;
}

/// Loads the bundled fonts, so that text has its real size.
Future<void> loadFonts() async {
  for (final (family, files) in const [
    ('Sofia Sans Extra Condensed', ['SofiaSansExtraCondensed-ExtraBold']),
    ('Commissioner', ['Commissioner-Regular', 'Commissioner-SemiBold']),
  ]) {
    final loader = FontLoader(family);
    for (final f in files) {
      loader.addFont(rootBundle.load('assets/fonts/$f.ttf'));
    }
    await loader.load();
  }
}

/// Runs the whole app against [server].
Future<TestApp> pumpApp(
  WidgetTester tester, {
  FakeServer? server,
  String? location,
  bool phone = true,
  bool signedIn = true,
  Map<String, Object> saved = const {},
}) async {
  server ??= FakeServer();
  server.signedIn = signedIn;
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = phone ? const Size(360, 740) : const Size(1280, 800);
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({'server': 'https://photos.example.com', ...saved});
  final photos = FakePhotos();
  final sessions = FakeSessions(signedIn ? 'a-token' : null);
  final state = AppState(
    prefs: await SharedPreferences.getInstance(),
    photos: photos,
    sessions: sessions,
    connect: server.connect,
  );
  await tester.pumpWidget(TwofoldApp(state: state, initialLocation: location));
  await state.start();
  await tester.pumpAndSettle();
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox());
    state.dispose();
  });
  return TestApp(state, server, photos, sessions);
}
