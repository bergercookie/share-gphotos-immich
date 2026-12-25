import 'dart:convert';

import 'package:http/http.dart' as http;

/// What to do about a failure.
enum FailureKind {
  /// The service was not reached. This says nothing about the photo.
  offline,

  /// Trying again later may help.
  transient,

  /// Trying again will not help.
  permanent,

  /// The owner has to connect the service again.
  auth,

  /// The service asked for a pause.
  throttled,

  /// The thing asked for no longer exists.
  missing,
}

/// Something that went wrong, with a message to show.
class Failure implements Exception {
  const Failure(this.message, {this.kind = FailureKind.permanent, this.retryAfter});

  final String message;
  final FailureKind kind;
  final Duration? retryAfter;

  @override
  String toString() => message;
}

/// Sends a request without following redirects, which could carry the key to
/// another address. Error answers become a [Failure].
Future<http.StreamedResponse> send(
  http.Client client,
  String service,
  http.BaseRequest request, {
  Duration timeout = const Duration(minutes: 1),
}) async {
  request.followRedirects = false;
  final http.StreamedResponse response;
  try {
    response = await client.send(request).timeout(timeout);
  } on Failure {
    rethrow;
  } on Exception {
    throw Failure('$service could not be reached', kind: FailureKind.offline);
  }
  if (response.statusCode < 300) return response;
  throw _refused(service, response.statusCode, response.headers, await readText(response, service));
}

Future<String> readText(http.StreamedResponse response, String service) async {
  try {
    return await response.stream
        .transform(const Utf8Decoder(allowMalformed: true))
        .join()
        .timeout(const Duration(minutes: 1));
  } on Exception {
    throw Failure('The connection to $service was lost', kind: FailureKind.offline);
  }
}

/// Reads a JSON answer.
Future<T> readJson<T>(http.StreamedResponse response, String service) async {
  final text = await readText(response, service);
  try {
    return jsonDecode(text) as T;
  } on Object {
    throw Failure('This address did not answer like $service', kind: FailureKind.transient);
  }
}

Failure _refused(String service, int status, Map<String, String> headers, String body) {
  final detail = _detail(body);
  final suffix = detail.isEmpty ? '' : ' ($detail)';
  return switch (status) {
    401 => Failure('$service no longer accepts the saved login$suffix', kind: FailureKind.auth),
    403 => Failure('$service refused access$suffix', kind: FailureKind.auth),
    404 => Failure('$service could not find it$suffix', kind: FailureKind.missing),
    429 => Failure(
      '$service asked to slow down',
      kind: FailureKind.throttled,
      retryAfter: Duration(seconds: (int.tryParse(headers['retry-after'] ?? '') ?? 60).clamp(30, 86400)),
    ),
    408 || >= 500 => Failure('$service had a temporary problem$suffix', kind: FailureKind.transient),
    >= 300 && < 400 => Failure('$service redirected the request. Use its final address'),
    _ => Failure('$service rejected the request$suffix'),
  };
}

/// Finds the message in an error answer of Immich or Google.
String _detail(String body) {
  Object? json;
  try {
    json = jsonDecode(body);
  } on FormatException {
    return '';
  }
  if (json is! Map) return '';
  for (final v in [json['error'], json['message']]) {
    final text = v is Map ? v['message'] : v;
    if (text is String && text.isNotEmpty) return text.length > 200 ? '${text.substring(0, 200)}…' : text;
  }
  return '';
}
