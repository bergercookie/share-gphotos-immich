import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:http/http.dart' as http;

import 'failure.dart';
import 'media.dart';

const _service = 'Google Photos';

class GoogleAlbum {
  GoogleAlbum(Map<String, dynamic> j)
    : id = j['id'] as String,
      name = j['title'] as String? ?? '',
      url = j['productUrl'] as String? ?? '';

  final String id, name, url;
}

/// Hands out access tokens. Android keeps the lasting access itself.
abstract class GoogleAccess {
  Future<String> googleToken();
  Future<void> forgetGoogleToken(String token);
}

/// A piece of a file as a request body.
class _FileRequest extends http.BaseRequest {
  _FileRequest(super.method, super.url, this.body, int length) {
    contentLength = length;
  }

  final Stream<List<int>> body;

  @override
  http.ByteStream finalize() {
    super.finalize();
    return http.ByteStream(body);
  }
}

/// Talks to Google Photos. Google shows an app only albums and photos which
/// that app created, so everything here works within that rule.
class GooglePhotos {
  GooglePhotos(this._client, this._access, {this.wait = const Duration(seconds: 1)});

  static Uri _url(String path, [Map<String, String>? query]) =>
      Uri.https('photoslibrary.googleapis.com', '/v1/$path', query);

  /// Files over this size go up in pieces, so that a lost connection does not
  /// restart the whole transfer.
  static const wholeUpTo = 32 << 20, pieceSize = 16 << 20;

  final http.Client _client;
  final GoogleAccess _access;
  final Duration wait;

  Future<http.StreamedResponse> _send(http.BaseRequest request, {Stall? watch}) async {
    final token = await _access.googleToken();
    request.headers['Authorization'] = 'Bearer $token';
    final answer = send(
      _client,
      _service,
      request,
      timeout: watch == null ? const Duration(minutes: 2) : const Duration(hours: 12),
    );
    try {
      return await (watch == null ? answer : watch.guard(answer, _service));
    } on Failure catch (e) {
      if (e.kind != FailureKind.auth) rethrow;
      // Tokens end after an hour. If access itself is gone, asking for the
      // next token says so.
      await _access.forgetGoogleToken(token);
      if (e.message.contains('no longer accepts')) {
        throw const Failure('Google Photos asked to sign in again', kind: FailureKind.transient);
      }
      rethrow;
    }
  }

  Future<Map<String, dynamic>> _call(String method, String path, {Map<String, String>? query, Object? body}) async {
    final request = http.Request(method, _url(path, query));
    if (body != null) {
      request
        ..headers['Content-Type'] = 'application/json'
        ..body = jsonEncode(body);
    }
    return readJson(await _send(request), _service);
  }

  /// The albums this app created.
  Future<List<GoogleAlbum>> albums() async {
    final all = <GoogleAlbum>[];
    String? page;
    do {
      final r = await _call(
        'GET',
        'albums',
        query: {'pageSize': '50', 'excludeNonAppCreatedData': 'true', 'pageToken': ?page},
      );
      all.addAll([for (final a in r['albums'] as List? ?? const []) GoogleAlbum(a as Map<String, dynamic>)]);
      final next = r['nextPageToken'] as String?;
      page = next == page ? null : next;
    } while (page != null && page.isNotEmpty);
    return all;
  }

  Future<GoogleAlbum> createAlbum(String title) async => GoogleAlbum(
    await _call(
      'POST',
      'albums',
      body: {
        'album': {'title': title},
      },
    ),
  );

  /// Uploads a file into an album. Google recognises a file it already got
  /// from this app and does not store it twice.
  Future<void> add(
    File file, {
    required String name,
    required String albumId,
    void Function(double)? onProgress,
  }) async {
    final size = await file.length();
    if (googleProblem(name, size) case final problem?) throw Failure(problem);
    final token = size > wholeUpTo
        ? await _pieces(file, name, size, onProgress)
        : await _whole(file, name, size, onProgress);
    final r = await _call(
      'POST',
      'mediaItems:batchCreate',
      body: {
        'albumId': albumId,
        'newMediaItems': [
          {
            'simpleMediaItem': {'uploadToken': token, 'fileName': name},
          },
        ],
      },
    );
    final result = (r['newMediaItemResults'] as List).single as Map<String, dynamic>;
    if (result['mediaItem'] != null) return;
    final status = result['status'] as Map<String, dynamic>? ?? const {};
    throw switch (status['code']) {
      // INVALID_ARGUMENT, FAILED_PRECONDITION, OUT_OF_RANGE
      3 || 9 || 11 => Failure('Google Photos rejected the file (${status['message']})'),
      // RESOURCE_EXHAUSTED
      8 => const Failure(
        'Google Photos is out of quota or storage',
        kind: FailureKind.throttled,
        retryAfter: Duration(minutes: 10),
      ),
      _ => const Failure('Google Photos could not save the photo', kind: FailureKind.transient),
    };
  }

  Future<String> _token(http.StreamedResponse response) async {
    final token = await readText(response, _service);
    if (token.isEmpty) throw const Failure('Google Photos did not confirm the upload', kind: FailureKind.transient);
    return token;
  }

  Future<String> _whole(File file, String name, int size, void Function(double)? onProgress) async {
    final watch = Stall();
    final request = _FileRequest('POST', _url('uploads'), watch.stream(file.openRead(), size, onProgress), size);
    request.headers.addAll({
      'Content-Type': 'application/octet-stream',
      'X-Goog-Upload-Content-Type': mimeType(name),
      'X-Goog-Upload-Protocol': 'raw',
    });
    return _token(await _send(request, watch: watch));
  }

  Future<String> _pieces(File file, String name, int size, void Function(double)? onProgress) async {
    final start = await _send(
      http.Request('POST', _url('uploads'))
        ..headers.addAll({
          'X-Goog-Upload-Command': 'start',
          'X-Goog-Upload-Content-Type': mimeType(name),
          'X-Goog-Upload-Protocol': 'resumable',
          'X-Goog-Upload-Raw-Size': '$size',
        }),
    );
    await start.stream.drain<void>();
    final session = Uri.tryParse(start.headers['x-goog-upload-url'] ?? '');
    // The address receives our token, so it has to be one of Google's.
    if (session == null || !session.isScheme('https') || !session.host.endsWith('.googleapis.com')) {
      throw const Failure('Google Photos did not start the upload', kind: FailureKind.transient);
    }
    var piece = pieceSize;
    final grain = int.tryParse(start.headers['x-goog-upload-chunk-granularity'] ?? '') ?? 0;
    if (grain > 0 && piece % grain != 0) piece = (piece ~/ grain + 1) * grain;

    var offset = 0;
    for (var failures = 0; ;) {
      final n = math.min(piece, size - offset);
      final last = offset + n == size;
      final watch = Stall();
      final request =
          _FileRequest(
              'POST',
              session,
              watch.stream(file.openRead(offset, offset + n), n, (p) => onProgress?.call((offset + p * n) / size)),
              n,
            )
            ..headers.addAll({
              'X-Goog-Upload-Command': last ? 'upload, finalize' : 'upload',
              'X-Goog-Upload-Offset': '$offset',
            });
      try {
        final r = await _send(request, watch: watch);
        if (last) return await _token(r);
        await r.stream.drain<void>();
        offset += n;
        failures = 0;
      } on Failure catch (e) {
        final passing = e.kind == FailureKind.transient || e.kind == FailureKind.offline;
        if (!passing || ++failures > 5) rethrow;
        await Future<void>.delayed(wait * (1 << failures));
        final received = await _received(session);
        if (received == null) continue;
        if (received < 0 || received > size) rethrow; // the session is gone
        offset = received;
      }
    }
  }

  /// How many bytes arrived, -1 if the upload has ended, or null if unknown.
  Future<int?> _received(Uri session) async {
    try {
      final r = await _send(http.Request('POST', session)..headers['X-Goog-Upload-Command'] = 'query');
      await r.stream.drain<void>();
      if ((r.headers['x-goog-upload-status'] ?? 'active') != 'active') return -1;
      return int.tryParse(r.headers['x-goog-upload-size-received'] ?? '');
    } on Failure {
      return null;
    }
  }
}
