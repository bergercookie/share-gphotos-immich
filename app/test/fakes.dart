import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:share_gphotos_immich/data/app_state.dart';
import 'package:share_gphotos_immich/data/failure.dart';
import 'package:share_gphotos_immich/data/models.dart';
import 'package:share_gphotos_immich/platform/phone.dart';

class FakeAsset {
  FakeAsset(this.id, this.name, this.sha1, this.bytes);
  final String id, name, sha1;
  final List<int> bytes;
}

class FakeAlbum {
  FakeAlbum(this.id, this.name);
  final String id, name;
  final List<FakeAsset> assets = [];
}

/// Imitates Immich and Google Photos, as far as this app uses them.
class FakeCloud {
  FakeCloud({this.immichMajor = 3});

  int immichMajor;
  String key = 'good-key', userId = 'user-1';
  List<String> permissions = ['all'];
  final immichAlbums = <String, FakeAlbum>{};
  final assets = <String, FakeAsset>{};
  int uploads = 0;

  String googleToken = 'token-1';
  final googleAlbums = <String, FakeAlbum>{};
  final _sent = <String, List<int>>{};
  List<int>? _session;
  int pieceErrors = 0;

  final requests = <http.BaseRequest>[];

  /// What thumbnails look like. Each photo gets one of these.
  List<List<int>> pictures = const [];

  /// Answers that come first, by "METHOD path-ending".
  final Map<String, List<http.Response>> trouble = {};
  bool offline = false;
  int _n = 0;

  FakeAlbum immichAlbum(String name, [List<String> photos = const []]) {
    final a = FakeAlbum('immich-${++_n}', name);
    for (final p in photos) {
      a.assets.add(asset(p, 'bytes of $p'.codeUnits));
    }
    return immichAlbums[a.id] = a;
  }

  FakeAsset asset(String name, List<int> bytes, [String? sha1]) {
    final a = FakeAsset('asset-${++_n}', name, sha1 ?? sha(name), bytes);
    return assets[a.id] = a;
  }

  /// A made-up checksum with the right shape.
  static String sha(String text) => text.codeUnits
      .fold<BigInt>(BigInt.one, (h, c) => (h * BigInt.from(1000003) + BigInt.from(c)) % (BigInt.one << 160))
      .toRadixString(16)
      .padLeft(40, '0');

  static List<int> _unhex(String s) => [
    for (var i = 0; i < s.length; i += 2) int.parse(s.substring(i, i + 2), radix: 16),
  ];

  static http.Response json(Object? body, [int status = 200]) =>
      http.Response.bytes(utf8.encode(jsonEncode(body)), status);
  static http.Response error(int status, [String message = 'no']) => json({'message': message}, status);

  late final http.Client client = MockClient.streaming((request, body) async {
    final bytes = await body.toBytes();
    requests.add(request);
    if (offline) throw const SocketException('no network');
    final call = '${request.method} ${request.url.path}';
    for (final t in trouble.entries) {
      if (t.value.isNotEmpty && call.startsWith(t.key.split(' ').first) && call.endsWith(t.key.split(' ').last)) {
        return _stream(t.value.removeAt(0));
      }
    }
    final google = request.url.host.endsWith('googleapis.com');
    return _stream(google ? _google(request, bytes) : _immich(request, bytes));
  });

  static http.StreamedResponse _stream(http.Response r) => http.StreamedResponse(
    Stream.value(r.bodyBytes),
    r.statusCode,
    contentLength: r.bodyBytes.length,
    headers: r.headers,
  );

  http.Response _immich(http.BaseRequest r, List<int> bytes) {
    final path = r.url.path.replaceFirst('/api', ''), parts = path.split('/').skip(1).toList();
    Json body() => jsonDecode(utf8.decode(bytes)) as Json;
    if (path == '/auth/login') {
      final b = body();
      return b['email'] == 'me@example.com' && b['password'] == 'secret words'
          ? json({'accessToken': 'session', 'userId': userId}, 201)
          : error(401, 'Incorrect email or password');
    }
    if (r.headers['Authorization'] == 'Bearer session') {
      if (path == '/api-keys') {
        permissions = (body()['permissions'] as List).cast<String>();
        return json({'secret': key, 'apiKey': <String, Object>{}}, 201);
      }
      return json({'successful': true});
    }
    if (path == '/server/version') return json({'major': immichMajor, 'minor': 1, 'patch': 0});
    if (r.headers['x-api-key'] != key) return error(401, 'Invalid API key');
    Json albumJson(FakeAlbum a) => {
      'id': a.id,
      'albumName': a.name,
      'assetCount': a.assets.length,
      'albumThumbnailAssetId': a.assets.firstOrNull?.id,
    };
    switch (parts) {
      case ['users', 'me']:
        return json({'id': userId, 'name': 'Nikos', 'email': 'me@example.com'});
      case ['api-keys', 'me']:
        return json({'permissions': permissions});
      case ['albums'] when r.method == 'POST':
        return json(albumJson(immichAlbum(body()['albumName'] as String)), 201);
      case ['albums']:
        return json([for (final a in immichAlbums.values) albumJson(a)]);
      case ['albums', final id]:
        return immichAlbums[id] == null
            ? error(400, 'Not found or no album.read access')
            : json(albumJson(immichAlbums[id]!));
      case ['albums', final id, 'assets']:
        final album = immichAlbums[id]!, asset = assets[(body()['ids'] as List).single];
        if (asset == null) {
          return json([
            {'success': false, 'error': 'not_found'},
          ]);
        }
        final there = album.assets.contains(asset);
        if (!there) album.assets.add(asset);
        return json([
          {'success': !there, if (there) 'error': 'duplicate'},
        ]);
      case ['search', 'metadata']:
        final b = body();
        final modern = immichMajor >= 4;
        final id = modern
            ? (((b['filter'] as Json)['albumIds'] as Json)['any'] as List).single
            : (b['albumIds'] as List).single;
        // Two to a page, so that paging is always exercised.
        final page = int.parse('${(modern ? b['cursor'] : b['page']) ?? 1}');
        final all = immichAlbums[id]!.assets, from = (page - 1) * 2;
        final more = all.length > from + 2 ? '${page + 1}' : null;
        return json({
          'assets': {
            'items': [
              for (final a in all.skip(from).take(2))
                {
                  'id': a.id,
                  'type': 'IMAGE',
                  'checksum': base64.encode(_unhex(a.sha1)),
                  'originalFileName': a.name,
                  'fileCreatedAt': '2026-01-02T03:04:05.000Z',
                  'isTrashed': false,
                },
            ],
            modern ? 'nextCursor' : 'nextPage': more,
          },
        });
      case ['assets']:
        uploads++;
        final sha1 = r.headers['x-immich-checksum']!;
        final known = assets.values.where((a) => a.sha1 == sha1).firstOrNull;
        if (known != null) return json({'id': known.id, 'status': 'duplicate'});
        final text = latin1.decode(bytes);
        final name = RegExp('name="filename"\r\n\r\n(.*?)\r\n', dotAll: true).firstMatch(text)![1]!;
        final file = RegExp('name="assetData".*?\r\n\r\n(.*?)\r\n--', dotAll: true).firstMatch(text)![1]!;
        return json({'id': asset(name, latin1.encode(file), sha1).id, 'status': 'created'}, 201);
      case ['assets', final id, 'original']:
        return assets[id] == null ? error(404) : http.Response.bytes(assets[id]!.bytes, 200);
      case ['assets', final id, 'thumbnail']:
        return pictures.isEmpty
            ? error(404)
            : http.Response.bytes(pictures[int.parse(id.split('-').last) % pictures.length], 200);
    }
    return error(404, 'no such path $path');
  }

  http.Response _google(http.BaseRequest r, List<int> bytes) {
    if (r.headers['Authorization'] != 'Bearer $googleToken') {
      return json({
        'error': {'code': 401, 'message': 'Invalid Credentials'},
      }, 401);
    }
    Json albumJson(FakeAlbum a) => {
      'id': a.id,
      'title': a.name,
      'productUrl': 'https://photos.google.com/lr/album/${a.id}',
    };
    http.Response token(List<int> file) {
      final t = 'upload-${++_n}';
      _sent[t] = file;
      return http.Response(t, 200);
    }

    switch ((r.method, r.url.path)) {
      case ('GET', '/v1/albums'):
        return json({
          'albums': [for (final a in googleAlbums.values) albumJson(a)],
        });
      case ('POST', '/v1/albums'):
        final a = FakeAlbum(
          'google-${++_n}',
          ((jsonDecode(utf8.decode(bytes)) as Json)['album'] as Json)['title'] as String,
        );
        googleAlbums[a.id] = a;
        return json(albumJson(a));
      case ('POST', '/v1/uploads') when r.headers['X-Goog-Upload-Command'] == 'start':
        _session = [];
        return http.Response(
          '',
          200,
          headers: {
            'x-goog-upload-url': 'https://photoslibrary.googleapis.com/session',
            'x-goog-upload-chunk-granularity': '262144',
          },
        );
      case ('POST', '/v1/uploads'):
        return token(bytes);
      case ('POST', '/session') when r.headers['X-Goog-Upload-Command'] == 'query':
        return http.Response(
          '',
          200,
          headers: {'x-goog-upload-status': 'active', 'x-goog-upload-size-received': '${_session!.length}'},
        );
      case ('POST', '/session'):
        if (int.parse(r.headers['X-Goog-Upload-Offset']!) != _session!.length) return http.Response('', 400);
        if (_session!.isNotEmpty && pieceErrors > 0) {
          pieceErrors--;
          _session!.addAll(bytes.take(1000)); // a part arrived before the failure
          return http.Response('', 503);
        }
        _session!.addAll(bytes);
        return r.headers['X-Goog-Upload-Command']!.contains('finalize') ? token(_session!) : http.Response('', 200);
      case ('POST', '/v1/mediaItems:batchCreate'):
        final b = jsonDecode(utf8.decode(bytes)) as Json;
        final item = ((b['newMediaItems'] as List).single as Json)['simpleMediaItem'] as Json;
        final file = _sent[item['uploadToken']]!, name = item['fileName'] as String;
        googleAlbums[b['albumId']]!.assets.add(FakeAsset('media-${++_n}', name, '', file));
        return json({
          'newMediaItemResults': [
            {
              'status': {'message': 'Success'},
              'mediaItem': {'id': 'media'},
            },
          ],
        });
    }
    return error(404);
  }
}

class FakePhone implements Phone {
  FakePhone(this.folder, this.cloud);

  final Directory folder;
  final FakeCloud cloud;
  final shared = StreamController<List<LocalPhoto>>.broadcast();
  final List<List<String>> handedOff = [];
  final List<int> working = [];
  bool googleAccess = true, googleInstalled = true;
  List<LocalPhoto> picks = [];
  int _n = 0;

  LocalPhoto photo(String name, [List<int>? bytes]) {
    final file = File('${folder.path}/photos/p${_n++}/$name')..createSync(recursive: true);
    file.writeAsBytesSync(bytes ?? 'bytes of $name'.codeUnits);
    return LocalPhoto(path: file.path, name: name, size: file.lengthSync(), sha1: FakeCloud.sha(name));
  }

  int get files => Directory('${folder.path}/photos').existsSync()
      ? Directory('${folder.path}/photos').listSync(recursive: true).whereType<File>().length
      : 0;

  @override
  Stream<List<LocalPhoto>> get incoming => shared.stream;
  @override
  Future<List<LocalPhoto>> pick() async => picks;
  @override
  Future<String> newFolder() async => (Directory('${folder.path}/photos/p${_n++}')..createSync(recursive: true)).path;
  @override
  Future<bool> handOff(List<String> paths) async {
    if (googleInstalled) handedOff.add(paths);
    return googleInstalled;
  }

  int opened = 0;
  @override
  Future<bool> openGooglePhotos() async {
    if (googleInstalled) opened++;
    return googleInstalled;
  }

  @override
  Future<void> connectGoogle() async {
    if (!googleAccess) throw const Failure('Google Photos was not connected');
  }

  @override
  Future<String> googleToken() async {
    if (!googleAccess) throw const Failure('Google Photos access has ended. Connect again', kind: FailureKind.auth);
    return _stale ?? cloud.googleToken;
  }

  /// A token that Google no longer accepts, until it is forgotten.
  set stale(String t) => _stale = t;
  String? _stale;

  @override
  Future<void> forgetGoogleToken(String token) async => _stale = null;
  @override
  Future<String> fingerprint() async => List.filled(20, 'AB').join(':');
  @override
  Future<void> allowNotifications() async {}
  @override
  Future<void> setWorking(int photos) async => working.add(photos);
}

class FakeSecrets implements Secrets {
  final Map<String, String> values = {};
  @override
  Future<String?> read(String name) async => values[name];
  @override
  Future<void> write(String name, String? value) async => value == null ? values.remove(name) : values[name] = value;
}
