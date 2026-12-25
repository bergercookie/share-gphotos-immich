import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'models.dart';

/// A failure with a message that can be shown as it is.
class ApiException implements Exception {
  const ApiException(this.message, {this.code = '', this.status = 0});

  final String message, code;
  final int status;

  @override
  String toString() => message;
}

/// Turns what a person types into a server address.
Uri parseServerAddress(String text, {bool allowInsecure = kDebugMode}) {
  var t = text.trim();
  if (!t.contains('://')) t = 'https://$t';
  final uri = Uri.tryParse(t);
  if (uri == null || uri.host.isEmpty || uri.userInfo.isNotEmpty || !(uri.isScheme('https') || uri.isScheme('http'))) {
    throw const ApiException('Enter an address like photos-sync.example.com');
  }
  final local = uri.host == 'localhost' || uri.host == '127.0.0.1';
  if (uri.isScheme('http') && !local && !allowInsecure) {
    throw const ApiException('Use an https address. Without it, your password would travel unprotected');
  }
  return Uri(scheme: uri.scheme, host: uri.host, port: uri.hasPort ? uri.port : null);
}

/// Talks to the Twofold server.
class Api {
  Api(this.base, {this.token, http.Client? client}) : _client = client ?? http.Client();

  final Uri base;
  final String? token;
  final http.Client _client;

  /// Called when the server no longer accepts the session.
  VoidCallback? onSignedOut;

  /// Browsers send the session cookie by themselves; the phone sends a token.
  Map<String, String> get headers => {if (token != null) 'Authorization': 'Bearer $token'};

  Uri url(String path, [Map<String, String>? query]) => base.replace(path: '/api/v1$path', queryParameters: query);

  Future<dynamic> call(String method, String path, {Map<String, String>? query, Object? body}) async {
    final request = http.Request(method, url(path, query))
      ..headers.addAll(headers)
      ..followRedirects = kIsWeb; // browsers cannot turn this off
    if (body != null) {
      request.headers['Content-Type'] = 'application/json';
      request.body = jsonEncode(body);
    }
    final http.Response response;
    try {
      response = await http.Response.fromStream(await _client.send(request)).timeout(const Duration(minutes: 2));
    } on Exception {
      throw const ApiException('The Twofold server could not be reached. Check your connection', code: 'offline');
    }
    return read(response.statusCode, response.body);
  }

  /// Decodes a response, turning errors into an [ApiException].
  dynamic read(int status, String body) {
    dynamic json;
    try {
      json = body.isEmpty ? null : jsonDecode(body);
    } on FormatException {
      throw ApiException('This address did not answer like a Twofold server', status: status);
    }
    if (status >= 200 && status < 300) return json;
    final error = json is Json ? json['error'] : null;
    if (error is! Json) throw ApiException('The server answered with an error ($status)', status: status);
    final e = ApiException('${error['message']}', code: '${error['code']}', status: status);
    if (e.code == 'signed_out') onSignedOut?.call();
    throw e;
  }

  Future<ServerStatus> status() async => ServerStatus(await call('GET', '/status') as Json);

  Future<String?> login(String username, String password) async {
    final r = await call(
      'POST',
      '/auth/login',
      body: {'username': username, 'password': password, 'client': kIsWeb ? 'web' : 'app'},
    );
    return (r as Json)['token'] as String?;
  }

  Future<List<Album>> albums(String side) async => [
    for (final a in await call('GET', '/$side/albums') as List) Album(a as Json),
  ];

  Future<List<Item>> items({int? before, String state = ''}) async =>
      _items(await call('GET', '/items', query: {'state': state, if (before != null) 'before': '$before'}));

  Future<List<Item>> waiting(int pairId) async => _items(await call('GET', '/links/$pairId/waiting'));

  static List<Item> _items(dynamic json) => [for (final i in json as List) Item(i as Json)];

  Future<({Release? stable, Release? nightly})> updates() async {
    final j = await call('GET', '/updates') as Json;
    Release? read(String key) => j[key] == null ? null : Release(j[key] as Json);
    return (stable: read('stable'), nightly: read('nightly'));
  }
}
