import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import '../platform/phone.dart';
import 'failure.dart';
import 'google.dart';
import 'immich.dart';
import 'library.dart';
import 'media.dart';
import 'models.dart';

/// The work for one service. Photos go one after the other.
class _Lane {
  bool running = false;
  int failures = 0;
  DateTime? pausedUntil;
  Timer? timer;
}

/// Delivers photos to both services and keeps pairs level.
class Engine {
  Engine({
    required this.library,
    required this.phone,
    required this.immich,
    required this.google,
    required this.onChanged,
    required this.onAccessLost,
    this.retry = const Duration(seconds: 5),
  });

  static const _attempts = 8;
  static const _longestPause = Duration(minutes: 10);

  final Library library;
  final Phone phone;

  /// The services, or null while not connected.
  final Immich? Function() immich;
  final GooglePhotos? Function() google;
  final void Function() onChanged;
  final void Function(Side side, String problem) onAccessLost;
  final Duration retry;

  final _lanes = {for (final s in Side.values) s: _Lane()};
  int _shown = 0;
  bool _closed = false;

  void _changed() {
    library.changed();
    if (!_closed) onChanged();
  }

  /// Looks for work now, even during a pause.
  void wake() {
    for (final lane in _lanes.values) {
      lane
        ..failures = 0
        ..pausedUntil = null;
    }
    for (final i in library.items) {
      i.immich.retryAt = i.google.retryAt = null;
    }
    _start();
  }

  void _start() {
    for (final s in Side.values) {
      unawaited(_run(s));
    }
  }

  Future<void> _run(Side side) async {
    final lane = _lanes[side]!;
    if (lane.running || _closed) return;
    lane.running = true;
    lane.timer?.cancel();
    Duration? wait;
    while (!_closed) {
      wait = null;
      if (side == Side.immich ? immich() == null : google() == null) break;
      final now = DateTime.now();
      if (lane.pausedUntil case final until? when until.isAfter(now)) {
        if (_open(side).isNotEmpty) wait = until.difference(now);
        break;
      }
      Item? next;
      for (final i in _open(side)) {
        final at = i.on(side).retryAt;
        if (at == null || !at.isAfter(now)) {
          next = i;
          break;
        }
        final d = at.difference(now);
        if (wait == null || d < wait) wait = d;
      }
      if (next == null) break;
      _showWork();
      await _deliver(side, next);
    }
    lane.running = false;
    if (wait != null && !_closed) lane.timer = Timer(wait, () => unawaited(_run(side)));
    _showWork();
  }

  Iterable<Item> _open(Side side) => library.items.where((i) => i.on(side).state == DeliveryState.pending);

  /// Android stops apps in the background unless they show what they do.
  void _showWork() {
    final n = _lanes.values.any((l) => l.running) && !_closed ? library.items.where((i) => i.pending).length : 0;
    if (n == _shown) return;
    _shown = n;
    phone.setWorking(n).ignore();
  }

  Future<void> _deliver(Side side, Item item) async {
    final lane = _lanes[side]!;
    final d = item.on(side);
    item.progress = 0;
    try {
      final pair = library.pair(item.pairId);
      if (pair == null) return;
      if (side == Side.immich) {
        await _toImmich(immich()!, pair, item);
      } else {
        await _toGoogle(google()!, pair, item);
      }
      d.reset(DeliveryState.done);
      lane.failures = 0;
    } on Failure catch (e) {
      _failed(side, d, e);
    } on FileSystemException {
      _failed(side, d, const Failure('The file could not be read. Is there enough free space?'));
    } on Object {
      // An answer in an unexpected form, for example after an update.
      _failed(
        side,
        d,
        Failure(
          '${side == Side.immich ? 'Immich' : 'Google Photos'} gave an unexpected answer',
          kind: FailureKind.transient,
        ),
      );
    }
    item.progress = 0;
    await release(item);
    _changed();
  }

  void _failed(Side side, Delivery d, Failure e) {
    final lane = _lanes[side]!;
    switch (e.kind) {
      case FailureKind.auth:
        onAccessLost(side, e.message);
      case FailureKind.offline || FailureKind.throttled:
        d.error = e.message;
        lane.pausedUntil = DateTime.now().add(_backoff(e.retryAfter ?? retry, lane.failures++));
      case FailureKind.permanent || FailureKind.missing:
        d
          ..state = DeliveryState.failed
          ..error = e.message;
      case FailureKind.transient:
        d
          ..error = e.message
          ..retryAt = DateTime.now().add(_backoff(retry, d.attempts++));
        if (d.attempts >= _attempts) d.state = DeliveryState.failed;
    }
  }

  static Duration _backoff(Duration first, int failures) {
    final d = first * math.pow(2, math.min(failures, 10));
    return d > _longestPause && first < _longestPause ? _longestPause : d;
  }

  void Function(double) _progress(Item item) => (p) {
    if (p - item.progress < 0.02 && p < 1) return;
    item.progress = p;
    if (!_closed) onChanged();
  };

  String? _assetFor(Item item) =>
      library.items.where((i) => i.sha1 == item.sha1 && i.assetId != null).firstOrNull?.assetId;

  Future<void> _toImmich(Immich c, Pair pair, Item item) async {
    if (_assetFor(item) case final known?) {
      try {
        await c.addToAlbum(pair.immichId, known);
        item.assetId = known;
        return;
      } on Failure catch (e) {
        if (e.kind != FailureKind.permanent && e.kind != FailureKind.missing) rethrow;
        // Immich no longer has that photo, so upload it again.
      }
    }
    final path = item.path;
    if (path == null || !File(path).existsSync()) {
      throw const Failure('The file is no longer on this phone. Share it again');
    }
    item.assetId = await c.upload(
      File(path),
      name: item.name,
      sha1: item.sha1,
      taken: item.taken,
      onProgress: _progress(item),
    );
    await c.addToAlbum(pair.immichId, item.assetId!);
  }

  Future<void> _toGoogle(GooglePhotos c, Pair pair, Item item) async {
    if (googleProblem(item.name, 0) case final problem?) throw Failure(problem);
    await c.add(await fetch(item), name: item.name, albumId: pair.googleId!, onProgress: _progress(item));
  }

  /// Returns our copy of a file, getting it from Immich if there is none.
  Future<File> fetch(Item item) async {
    final sibling = library.items
        .where((i) => i.sha1 == item.sha1 && i.path != null && File(i.path!).existsSync())
        .firstOrNull;
    if (sibling != null) {
      item.path = sibling.path;
      return File(sibling.path!);
    }
    final asset = _assetFor(item);
    if (asset == null) throw const Failure('The file is no longer on this phone. Share it again');
    final c = immich();
    if (c == null) throw const Failure('Waiting for Immich to be connected', kind: FailureKind.offline);
    final file = File('${await phone.newFolder()}/${fileName(item.name)}');
    try {
      await c.download(asset, file);
    } on Object catch (e) {
      await file.parent.delete(recursive: true);
      if (e is Failure && e.kind == FailureKind.missing) throw const Failure('The photo is no longer in Immich');
      if (e is Failure && e.kind == FailureKind.auth) {
        onAccessLost(Side.immich, e.message);
        throw const Failure('Waiting for Immich to be connected', kind: FailureKind.offline);
      }
      rethrow;
    }
    item.path = file.path;
    library.changed();
    return file;
  }

  /// Deletes our copy of a file once nothing needs it. Files that Google
  /// Photos was given stay two more days, see [sweep].
  Future<void> release(Item item) async {
    final path = item.path;
    if (path == null) return;
    final users = library.items.where((i) => i.path == path).toList();
    if (users.any((i) => i.immich.open || i.google.open)) return;
    for (final i in users) {
      i.path = null;
    }
    if (users.any((i) => i.handedOver) || item.handedOver) return;
    await _delete(File(path).parent);
  }

  static Future<void> _delete(Directory d) async {
    try {
      await d.delete(recursive: true);
    } on FileSystemException {
      // Already gone.
    }
  }

  /// Deletes files that nothing needs and that nobody touched for two days.
  Future<void> sweep(Directory photos) async {
    if (!photos.existsSync()) return;
    final needed = {
      for (final i in library.items)
        if (i.path != null) File(i.path!).parent.path,
    };
    final old = DateTime.now().subtract(const Duration(days: 2));
    for (final d in photos.listSync().whereType<Directory>()) {
      if (!needed.contains(d.path) && d.statSync().modified.isBefore(old)) await _delete(d);
    }
  }

  /// Accepts photos for delivery to both sides of each pair.
  Future<void> queue(List<LocalPhoto> photos, Set<int> pairIds) async {
    final now = DateTime.now();
    for (final p in photos) {
      var used = false;
      for (final id in pairIds) {
        final pair = library.pair(id);
        if (pair == null) continue;
        final google = pair.handoff ? DeliveryState.manual : DeliveryState.pending;
        var item = library.of(id).where((i) => i.sha1 == p.sha1).firstOrNull;
        if (item == null) {
          item = Item(
            id: library.newId(),
            pairId: id,
            name: p.name,
            sha1: p.sha1,
            taken: p.taken ?? now,
            createdAt: now,
            immich: Delivery(DeliveryState.pending),
            google: Delivery(google),
          );
          library.items.add(item);
        } else {
          // Shared again: repeat what is cheap and complete what is missing.
          item.immich.reset(DeliveryState.pending);
          if (pair.handoff || item.google.state != DeliveryState.done) item.google.reset(google);
          item.handedOver = false;
        }
        item.path = p.path;
        used = true;
      }
      if (!used) await _delete(File(p.path).parent);
    }
    await library.save();
    _changed();
    _start();
  }

  void retryFailed(Iterable<Item> items) {
    for (final i in items) {
      for (final s in Side.values) {
        if (i.on(s).state == DeliveryState.failed) i.on(s).reset(DeliveryState.pending);
      }
    }
    _changed();
    wake();
  }

  Future<void> giveUp(Item item) async {
    for (final s in Side.values) {
      if (item.on(s).state == DeliveryState.failed) item.on(s).state = DeliveryState.skipped;
    }
    await release(item);
    _changed();
  }

  /// Records that the owner added these to the Google album.
  Future<void> confirm(Iterable<Item> items) async {
    for (final i in items) {
      i.google.reset(DeliveryState.done);
      await release(i);
    }
    _changed();
  }

  Future<void> removePair(Pair pair) async {
    final gone = library.of(pair.id).toList();
    library.pairs.remove(pair);
    library.items.removeWhere((i) => i.pairId == pair.id);
    for (final i in gone) {
      final shared = library.items.any((o) => o.path == i.path);
      if (i.path != null && !shared && !i.handedOver) await _delete(File(i.path!).parent);
    }
    _changed();
  }

  /// Finds photos that reached the Immich album some other way and passes
  /// them to the Google side. The opposite is impossible: Google does not show
  /// an app photos that the app did not upload.
  Future<void> compare(Pair pair) async {
    final c = immich();
    if (c == null || pair.comparing) return;
    pair.comparing = true;
    onChanged();
    try {
      await c.readVersion();
      final ImmichAlbum album;
      try {
        album = await c.album(pair.immichId);
      } on Failure catch (e) {
        // Immich answers 400 for albums it does not have.
        if (e.kind == FailureKind.missing || e.kind == FailureKind.permanent) {
          throw const Failure('The Immich album no longer exists');
        }
        rethrow;
      }
      final known = {for (final i in library.of(pair.id)) i.sha1: i};
      final google = pair.comparedAt == null && !pair.backfill
          ? DeliveryState.skipped
          : pair.handoff
          ? DeliveryState.manual
          : DeliveryState.pending;
      await for (final page in c.albumAssets(pair.immichId)) {
        for (final a in page) {
          if (!a.usable || a.sha1.isEmpty) continue;
          if (known[a.sha1] case final item?) {
            item.assetId ??= a.id;
            continue;
          }
          final item = Item(
            id: library.newId(),
            pairId: pair.id,
            name: fileName(a.name),
            sha1: a.sha1,
            taken: a.taken ?? DateTime.now(),
            createdAt: DateTime.now(),
            assetId: a.id,
            immich: Delivery(DeliveryState.done),
            google: Delivery(google),
          );
          known[a.sha1] = item;
          if (library.pair(pair.id) == null) return; // removed meanwhile
          library.items.add(item);
        }
      }
      pair
        ..immichName = album.name
        ..cover = album.cover
        ..comparedAt = DateTime.now()
        ..problem = '';
    } on Failure catch (e) {
      if (e.kind == FailureKind.auth) {
        onAccessLost(Side.immich, e.message);
      } else {
        pair.problem = e.message;
      }
    } on Object {
      pair.problem = 'Immich gave an unexpected answer';
    } finally {
      pair.comparing = false;
      _changed();
      _start();
    }
  }

  Future<void> close() async {
    _closed = true;
    for (final l in _lanes.values) {
      l.timer?.cancel();
    }
    if (_shown > 0) phone.setWorking(0).ignore();
    await library.close();
  }
}
