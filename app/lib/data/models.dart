import 'media.dart' as media;

typedef Json = Map<String, dynamic>;

enum Side { immich, google }

/// How far a photo got on one side.
enum DeliveryState {
  pending('on its way'),
  done('there'),
  failed('failed'),
  skipped('left out'),
  manual('waiting for you');

  const DeliveryState(this.label);
  final String label;
}

class Delivery {
  Delivery(this.state);

  Delivery.fromJson(Json j)
    : state = DeliveryState.values.asNameMap()[j['state']] ?? DeliveryState.failed,
      error = j['error'] as String? ?? '',
      attempts = j['attempts'] as int? ?? 0;

  DeliveryState state;
  String error = '';
  int attempts = 0;

  /// When to try again. Not kept, so a restart tries at once.
  DateTime? retryAt;

  void reset(DeliveryState to) {
    state = to;
    error = '';
    attempts = 0;
    retryAt = null;
  }

  bool get open => state == DeliveryState.pending || state == DeliveryState.failed || state == DeliveryState.manual;

  Json toJson() => {'state': state.name, if (error.isNotEmpty) 'error': error, if (attempts > 0) 'attempts': attempts};
}

/// An Immich album and a Google Photos album that belong together.
class Pair {
  Pair({
    required this.id,
    required this.immichId,
    required this.immichName,
    required this.googleName,
    this.googleId,
    this.googleUrl = '',
    this.cover = '',
    this.backfill = false,
  });

  Pair.fromJson(Json j)
    : id = j['id'] as int,
      immichId = j['immich_id'] as String,
      immichName = j['immich_name'] as String,
      googleId = j['google_id'] as String?,
      googleName = j['google_name'] as String,
      googleUrl = j['google_url'] as String,
      cover = j['cover'] as String,
      backfill = j['backfill'] as bool,
      watch = j['watch'] as bool,
      comparedAt = DateTime.tryParse(j['compared_at'] as String? ?? '');

  final int id;
  final String immichId, googleName, googleUrl;
  final bool backfill;
  String immichName;

  /// Null when this app did not create the Google album. Then the owner adds
  /// photos to it in the Google Photos app.
  final String? googleId;

  /// The Immich asset that stands for the album.
  String cover;
  bool watch = true;
  DateTime? comparedAt;

  bool comparing = false;
  String problem = '';

  bool get handoff => googleId == null;
  String get name => immichName == googleName ? immichName : '$immichName and $googleName';

  Json toJson() => {
    'id': id,
    'immich_id': immichId,
    'immich_name': immichName,
    'google_id': googleId,
    'google_name': googleName,
    'google_url': googleUrl,
    'cover': cover,
    'backfill': backfill,
    'watch': watch,
    'compared_at': comparedAt?.toIso8601String(),
  };
}

/// One photo or video in one pair.
class Item {
  Item({
    required this.id,
    required this.pairId,
    required this.name,
    required this.sha1,
    required this.taken,
    required this.createdAt,
    required this.immich,
    required this.google,
    this.path,
    this.assetId,
  });

  Item.fromJson(Json j)
    : id = j['id'] as int,
      pairId = j['pair'] as int,
      name = j['name'] as String,
      sha1 = j['sha1'] as String,
      taken = DateTime.fromMillisecondsSinceEpoch(j['taken'] as int),
      createdAt = DateTime.fromMillisecondsSinceEpoch(j['created'] as int),
      path = j['path'] as String?,
      assetId = j['asset'] as String?,
      handedOver = j['handed_over'] as bool? ?? false,
      immich = Delivery.fromJson(j['immich'] as Json),
      google = Delivery.fromJson(j['google'] as Json);

  final int id, pairId;
  final String name, sha1;
  final DateTime taken, createdAt;
  final Delivery immich, google;

  /// Our copy of the file, while something still needs it.
  String? path;
  String? assetId;

  /// Whether Google Photos was given the file and may still be reading it.
  bool handedOver = false;

  /// How much of the current upload is through.
  double progress = 0;

  Delivery on(Side side) => side == Side.immich ? immich : google;
  bool get isVideo => media.isVideo(name);
  bool get failed => immich.state == DeliveryState.failed || google.state == DeliveryState.failed;
  bool get pending => immich.state == DeliveryState.pending || google.state == DeliveryState.pending;
  bool get waiting => google.state == DeliveryState.manual;

  Json toJson() => {
    'id': id,
    'pair': pairId,
    'name': name,
    'sha1': sha1,
    'taken': taken.millisecondsSinceEpoch,
    'created': createdAt.millisecondsSinceEpoch,
    'path': ?path,
    'asset': ?assetId,
    if (handedOver) 'handed_over': true,
    'immich': immich.toJson(),
    'google': google.toJson(),
  };
}
