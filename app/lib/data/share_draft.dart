import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../platform/photos.dart';
import 'api.dart';
import 'app_state.dart';

enum SendState { ready, sending, sent, failed }

class DraftPhoto {
  DraftPhoto(this.photo);

  final LocalPhoto photo;
  SendState state = SendState.ready;
  double progress = 0;
  String error = '';
}

/// The photos being shared and where they go.
class ShareDraft extends ChangeNotifier {
  ShareDraft(this._app);

  final AppState _app;
  final List<DraftPhoto> photos = [];
  final Set<int> pairs = {};
  bool sending = false;

  /// Files kept for handing over to Google Photos, by item.
  final Map<int, LocalPhoto> kept = {};

  bool get finished => photos.isNotEmpty && photos.every((p) => p.state == SendState.sent);
  bool get hasFailed => !sending && photos.any((p) => p.state == SendState.failed);
  int get sentCount => photos.where((p) => p.state == SendState.sent).length;
  double get progress => photos.isEmpty ? 0 : photos.fold(0.0, (sum, p) => sum + p.progress) / photos.length;

  void add(List<LocalPhoto> added) {
    if (finished) clear();
    photos.addAll(added.map(DraftPhoto.new));
    if (pairs.isEmpty) _suggestPairs();
    notifyListeners();
  }

  void _suggestPairs() {
    if (_app.phase != Phase.signedIn) return;
    final known = _app.status.pairs.map((p) => p.id).toSet();
    pairs.addAll(known.length == 1 ? known : known.intersection(_app.lastPairs.toSet()));
  }

  void remove(DraftPhoto p) {
    photos.remove(p);
    p.photo.discard();
    notifyListeners();
  }

  void toggle(int pairId) {
    if (!pairs.remove(pairId)) pairs.add(pairId);
    notifyListeners();
  }

  void clear() {
    for (final p in photos) {
      if (!kept.containsValue(p.photo)) p.photo.discard();
    }
    photos.clear();
    pairs.clear();
    notifyListeners();
  }

  /// Sends everything not sent yet. Returns true when all photos arrived.
  Future<bool> send() async {
    if (sending || pairs.isEmpty) return false;
    sending = true;
    for (final p in photos) {
      if (p.state != SendState.sent) p.state = SendState.ready;
    }
    notifyListeners();
    await _app.prefs.setString('last-pairs', jsonEncode(pairs.toList()));
    await _save();
    try {
      // Two at a time keeps small photos moving while a video uploads.
      await Future.wait([_work(), _work()]);
    } finally {
      sending = false;
      await _save();
      notifyListeners();
    }
    await _app.refresh();
    return finished;
  }

  Future<void> _work() async {
    while (true) {
      final next = photos.where((p) => p.state == SendState.ready).firstOrNull;
      if (next == null) return;
      next
        ..state = SendState.sending
        ..progress = 0
        ..error = '';
      notifyListeners();
      try {
        final items = await next.photo.upload(_app.api, pairs.toList(), (v) {
          if ((v - next.progress).abs() < 0.02 && v < 1) return;
          next.progress = v;
          notifyListeners();
        });
        next.state = SendState.sent;
        next.progress = 1;
        for (final i in items) {
          if (_app.photos.canHandOff && (_app.status.pair(i.pairId)?.handoff ?? false)) kept[i.id] = next.photo;
        }
        await _save();
      } on ApiException catch (e) {
        next
          ..state = SendState.failed
          ..progress = 0
          ..error = e.message;
      }
      notifyListeners();
    }
  }

  /// Remembers unsent photos, in case Android stops the app halfway.
  Future<void> _save() async {
    final left = [
      for (final p in photos)
        if (p.state != SendState.sent) ?p.photo.toJson(),
    ];
    if (left.isEmpty) {
      await _app.prefs.remove('unsent');
    } else {
      await _app.prefs.setString('unsent', jsonEncode({'photos': left, 'pairs': pairs.toList()}));
    }
  }

  /// Continues sending what an earlier run did not finish.
  Future<void> resume() async {
    final saved = _app.prefs.getString('unsent');
    if (photos.isNotEmpty && pairs.isEmpty) _suggestPairs();
    if (saved == null || photos.isNotEmpty) return;
    final json = jsonDecode(saved) as Map<String, dynamic>;
    for (final p in json['photos'] as List) {
      if (_app.photos.restore(p as Map<String, dynamic>) case final photo?) photos.add(DraftPhoto(photo));
    }
    pairs.addAll((json['pairs'] as List).cast<int>().where((id) => _app.status.pair(id) != null));
    if (photos.isEmpty) {
      await _app.prefs.remove('unsent');
    } else if (pairs.isNotEmpty) {
      await send();
    } else {
      notifyListeners();
    }
  }
}
