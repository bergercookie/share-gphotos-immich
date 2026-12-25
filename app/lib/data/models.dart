import 'version.dart';

typedef Json = Map<String, dynamic>;

/// How far a photo got on one side.
enum DeliveryState {
  pending('on its way'),
  done('there'),
  failed('failed'),
  skipped('left out'),
  manual('waiting for you');

  const DeliveryState(this.label);
  final String label;

  static DeliveryState parse(Object? v) => values.asNameMap()[v] ?? pending;
}

class ImmichStatus {
  ImmichStatus(Json j)
    : connected = j['connected'] as bool,
      url = j['url'] as String,
      user = j['user'] as String,
      problem = j['problem'] as String,
      permissions = (j['permissions'] as List).cast<String>();

  final bool connected;
  final String url, user, problem;
  final List<String> permissions;
}

class GoogleStatus {
  GoogleStatus(Json j)
    : configured = j['configured'] as bool,
      connected = j['connected'] as bool,
      clientId = j['client_id'] as String,
      email = j['email'] as String,
      problem = j['problem'] as String,
      redirectUri = j['redirect_uri'] as String;

  final bool configured, connected;
  final String clientId, email, problem, redirectUri;

  bool get ready => connected && problem.isEmpty;
}

/// An Immich album and a Google Photos album that belong together.
class Pair {
  Pair(Json j)
    : id = j['id'] as int,
      immichName = j['immich_name'] as String,
      googleName = j['google_name'] as String,
      googleUrl = j['google_url'] as String,
      handoff = j['google_mode'] == 'handoff',
      cover = j['cover'] as String,
      autoSync = j['auto_sync'] as bool,
      syncing = j['syncing'] as bool,
      syncedAt = DateTime.tryParse('${j['synced_at']}')?.toLocal(),
      syncError = j['sync_error'] as String,
      total = j['total'] as int,
      pending = j['pending'] as int,
      failed = j['failed'] as int,
      waiting = j['waiting'] as int;

  final int id, total, pending, failed, waiting;
  final String immichName, googleName, googleUrl, cover, syncError;

  /// The Google album was not created by Twofold, so the owner adds photos to
  /// it in the Google Photos app.
  final bool handoff;
  final bool autoSync, syncing;
  final DateTime? syncedAt;

  String get name => immichName == googleName ? immichName : '$immichName and $googleName';
}

class ServerStatus {
  ServerStatus(Json j)
    : username = j['username'] as String,
      version = j['version'] as String,
      immich = ImmichStatus((j['connections'] as Json)['immich'] as Json),
      google = GoogleStatus((j['connections'] as Json)['google'] as Json),
      pairs = [for (final l in j['links'] as List) Pair(l as Json)],
      pending = (j['queue'] as Json)['pending'] as int,
      failed = (j['queue'] as Json)['failed'] as int,
      waiting = (j['queue'] as Json)['waiting'] as int,
      syncMinutes = j['sync_minutes'] as int;

  final String username, version;
  final ImmichStatus immich;
  final GoogleStatus google;
  final List<Pair> pairs;
  final int pending, failed, waiting, syncMinutes;

  Pair? pair(int id) => pairs.where((p) => p.id == id).firstOrNull;
}

class Album {
  Album(Json j) : id = j['id'] as String, name = j['name'] as String, count = j['count'] as int;

  final String id, name;
  final int count;
}

class Delivery {
  Delivery(Json j)
    : state = DeliveryState.parse(j['state']),
      error = j['error'] as String,
      retryAt = DateTime.tryParse('${j['retry_at']}')?.toLocal();

  final DeliveryState state;
  final String error;
  final DateTime? retryAt;
}

/// One photo or video in one pair.
class Item {
  Item(Json j)
    : id = j['id'] as int,
      pairId = j['link_id'] as int,
      name = j['name'] as String,
      mime = j['mime'] as String,
      shared = j['source'] == 'share',
      hasThumb = j['thumb'] as bool,
      createdAt = DateTime.parse(j['created_at'] as String).toLocal(),
      immich = Delivery(j['immich'] as Json),
      google = Delivery(j['google'] as Json);

  final int id, pairId;
  final String name, mime;
  final bool shared, hasThumb;
  final DateTime createdAt;
  final Delivery immich, google;

  bool get isVideo => mime.startsWith('video/');
}

class Release {
  Release(Json j) : version = Version.parse(j['version'] as String), url = j['url'] as String;

  final Version version;
  final String url;
}
