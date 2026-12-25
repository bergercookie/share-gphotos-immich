import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';

import 'failure.dart';
import 'media.dart';

const _service = 'Immich';

/// All that this app's key may do.
const immichPermissions = [
  'user.read',
  'album.read',
  'album.create',
  'albumAsset.create',
  'asset.read',
  'asset.view',
  'asset.upload',
  'asset.download',
];

/// Whether an address can only belong to a private network.
bool isPrivateHost(String host) {
  final ip = InternetAddress.tryParse(host);
  if (ip == null) {
    return !host.contains('.') || RegExp(r'\.(local|lan|home|internal|home\.arpa)$').hasMatch(host.toLowerCase());
  }
  if (ip.isLoopback || ip.isLinkLocal) return true;
  final b = ip.rawAddress;
  if (ip.type == InternetAddressType.IPv6) return b[0] & 0xfe == 0xfc;
  // The last range is what Tailscale and carriers use.
  return b[0] == 10 ||
      (b[0] == 172 && b[1] >= 16 && b[1] < 32) ||
      (b[0] == 192 && b[1] == 168) ||
      (b[0] == 100 && b[1] >= 64 && b[1] < 128);
}

/// Reads an address typed by a person. Unprotected http is only accepted
/// inside a private network.
Uri parseImmichAddress(String text) {
  var t = text.trim();
  if (!t.contains('://')) t = 'https://$t';
  final uri = Uri.tryParse(t);
  if (uri == null || uri.host.isEmpty || uri.userInfo.isNotEmpty || !(uri.isScheme('https') || uri.isScheme('http'))) {
    throw const Failure('Enter an address like https://photos.example.com');
  }
  if (uri.isScheme('http') && !isPrivateHost(uri.host)) {
    throw const Failure('Use an https address. Without it, anyone on the way could read your login and photos');
  }
  final path = uri.path.replaceFirst(RegExp(r'/+$'), '').replaceFirst(RegExp(r'/api$'), '');
  return Uri(scheme: uri.scheme, host: uri.host, port: uri.hasPort ? uri.port : null, path: path);
}

class ImmichAlbum {
  ImmichAlbum(Map<String, dynamic> j)
    : id = j['id'] as String,
      name = j['albumName'] as String,
      count = j['assetCount'] as int? ?? 0,
      cover = j['albumThumbnailAssetId'] as String? ?? '';

  final String id, name, cover;
  final int count;
}

class ImmichAsset {
  ImmichAsset(Map<String, dynamic> j)
    : id = j['id'] as String,
      name = j['originalFileName'] as String? ?? '',
      sha1 = _hex(j['checksum'] as String? ?? ''),
      taken = DateTime.tryParse(j['fileCreatedAt'] as String? ?? ''),
      usable = !(j['isTrashed'] as bool? ?? false) && (j['type'] == 'IMAGE' || j['type'] == 'VIDEO');

  final String id, name, sha1;
  final DateTime? taken;
  final bool usable;

  static String _hex(String base64Text) {
    try {
      final b = base64.decode(base64Text);
      return b.length == 20 ? [for (final v in b) v.toRadixString(16).padLeft(2, '0')].join() : '';
    } on FormatException {
      return '';
    }
  }
}

/// Talks to an Immich server.
class Immich {
  Immich(this._client, this.base, this._key, {this.major = 0});

  final http.Client _client;
  final Uri base;
  final String _key;

  /// The server's main version, which decides how some requests look.
  int major;

  Uri _url(String path, [Map<String, String>? query]) =>
      base.replace(path: '${base.path}/api$path', queryParameters: query);

  Future<T> _call<T>(String method, String path, [Object? body]) async {
    final request = http.Request(method, _url(path))..headers.addAll({'x-api-key': _key, 'Accept': 'application/json'});
    if (body != null) {
      request
        ..headers['Content-Type'] = 'application/json'
        ..body = jsonEncode(body);
    }
    return readJson(await send(_client, _service, request), _service);
  }

  /// Logs in once, creates a key with only [immichPermissions], and logs out
  /// again. The password is not kept.
  static Future<String> createKey(http.Client client, Uri base, String email, String password) async {
    Future<http.StreamedResponse> post(String path, Object body, [String? token]) {
      final request = http.Request('POST', base.replace(path: '${base.path}/api$path'))
        ..headers.addAll({'Content-Type': 'application/json', if (token != null) 'Authorization': 'Bearer $token'})
        ..body = jsonEncode(body);
      return send(client, _service, request);
    }

    final String token;
    try {
      final r = await readJson<Map<String, dynamic>>(
        await post('/auth/login', {'email': email, 'password': password}),
        _service,
      );
      token = r['accessToken'] as String;
    } on Failure catch (e) {
      if (e.kind == FailureKind.auth) throw const Failure('Immich does not accept this email and password');
      rethrow;
    }
    try {
      final r = await readJson<Map<String, dynamic>>(
        await post('/api-keys', {'name': 'share-gphotos-immich', 'permissions': immichPermissions}, token),
        _service,
      );
      return r['secret'] as String;
    } finally {
      try {
        await post('/auth/logout', const <String, Object>{}, token);
      } on Failure {
        // The session then ends by itself.
      }
    }
  }

  Future<void> readVersion() async {
    final v = await _call<Map<String, dynamic>>('GET', '/server/version');
    if (v['major'] is! int) throw const Failure('This address did not answer like Immich');
    major = v['major'] as int;
  }

  Future<({String id, String name})> me() async {
    final u = await _call<Map<String, dynamic>>('GET', '/users/me');
    return (id: u['id'] as String, name: u['name'] as String? ?? u['email'] as String? ?? '');
  }

  Future<List<String>> missingPermissions() async {
    try {
      final k = await _call<Map<String, dynamic>>('GET', '/api-keys/me');
      final have = (k['permissions'] as List).toSet();
      return have.contains('all') ? const [] : immichPermissions.where((p) => !have.contains(p)).toList();
    } on Failure catch (e) {
      // Older servers cannot tell. A missing right then shows up on use.
      if (e.kind == FailureKind.missing || e.kind == FailureKind.permanent) return const [];
      rethrow;
    }
  }

  Future<List<ImmichAlbum>> albums() async => [
    for (final a in await _call<List<dynamic>>('GET', '/albums')) ImmichAlbum(a as Map<String, dynamic>),
  ];

  Future<ImmichAlbum> album(String id) async => ImmichAlbum(await _call('GET', '/albums/$id'));

  Future<ImmichAlbum> createAlbum(String name) async =>
      ImmichAlbum(await _call('POST', '/albums', {'albumName': name}));

  /// All photos of an album. The search is used because newer servers no
  /// longer list photos with the album.
  Stream<List<ImmichAsset>> albumAssets(String albumId) async* {
    final modern = major >= 4;
    String? cursor;
    for (var page = 1; ; page++) {
      final r = await _call<Map<String, dynamic>>('POST', '/search/metadata', {
        'size': 500,
        if (modern) ...{
          'filter': {
            'albumIds': {
              'any': [albumId],
            },
          },
          'cursor': ?cursor,
        } else ...{
          'albumIds': [albumId],
          'page': page,
        },
      });
      final assets = r['assets'] as Map<String, dynamic>;
      final items = assets['items'] as List;
      yield [for (final a in items) ImmichAsset(a as Map<String, dynamic>)];
      final next = assets[modern ? 'nextCursor' : 'nextPage'] as String?;
      if (next == null || next.isEmpty || next == cursor || items.isEmpty) return;
      cursor = next;
    }
  }

  /// Uploads a file and returns its asset. Immich recognises files it already
  /// has and returns the existing asset for them.
  Future<String> upload(
    File file, {
    required String name,
    required String sha1,
    required DateTime taken,
    void Function(double progress)? onProgress,
  }) async {
    final size = await file.length();
    final when = taken.toUtc().toIso8601String();
    final watch = Stall();
    final request = http.MultipartRequest('POST', _url('/assets'))
      ..headers.addAll({'x-api-key': _key, 'Accept': 'application/json', 'x-immich-checksum': sha1})
      ..fields.addAll({
        'fileCreatedAt': when,
        'fileModifiedAt': when,
        'filename': name,
        if (major < 3) ...{
          'deviceAssetId': 'share-gphotos-immich-$sha1',
          'deviceId': 'share-gphotos-immich',
          'metadata': '[]',
        },
      })
      ..files.add(
        http.MultipartFile(
          'assetData',
          watch.stream(file.openRead(), size, onProgress),
          size,
          filename: name,
          contentType: MediaType.parse(mimeType(name)),
        ),
      );
    final r = await readJson<Map<String, dynamic>>(
      await watch.guard(send(_client, _service, request, timeout: const Duration(hours: 12)), _service),
      _service,
    );
    return r['id'] as String;
  }

  Future<void> addToAlbum(String albumId, String assetId) async {
    final r = await _call<List<dynamic>>('PUT', '/albums/$albumId/assets', {
      'ids': [assetId],
    });
    final result = r.single as Map<String, dynamic>;
    if (result['success'] == true || result['error'] == 'duplicate') return;
    throw Failure('Immich could not add the photo to the album (${result['error']})');
  }

  Future<void> download(String assetId, File to) async {
    final request = http.Request('GET', _url('/assets/$assetId/original'))..headers['x-api-key'] = _key;
    final response = await send(_client, _service, request);
    try {
      final sink = to.openWrite();
      await sink.addStream(response.stream.timeout(const Duration(minutes: 2)));
      await sink.close();
    } on Exception {
      throw const Failure('The photo could not be fetched from Immich', kind: FailureKind.offline);
    }
    if (response.contentLength case final n? when n != await to.length()) {
      throw const Failure('The photo arrived incomplete from Immich', kind: FailureKind.offline);
    }
  }

  Future<List<int>> thumbnail(String assetId, {bool large = false}) async {
    final request = http.Request('GET', _url('/assets/$assetId/thumbnail', {'size': large ? 'preview' : 'thumbnail'}))
      ..headers['x-api-key'] = _key;
    final response = await send(_client, _service, request);
    return response.stream.toBytes();
  }
}
