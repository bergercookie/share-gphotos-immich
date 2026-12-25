import 'dart:io';

import 'package:flutter/foundation.dart';

import '../platform/phone.dart';

/// The photos about to be shared and where they go.
class ShareDraft extends ChangeNotifier {
  ShareDraft(this._suggest);

  /// The pairs to choose for new photos.
  final Set<int> Function() _suggest;
  final List<LocalPhoto> photos = [];
  final Set<int> pairs = {};

  void add(List<LocalPhoto> added) {
    // The same photo shared twice would only be sent once anyway.
    for (final p in added) {
      photos.any((o) => o.sha1 == p.sha1) ? _discard(p) : photos.add(p);
    }
    if (pairs.isEmpty) pairs.addAll(_suggest());
    notifyListeners();
  }

  void remove(LocalPhoto p) {
    photos.remove(p);
    _discard(p);
    notifyListeners();
  }

  void toggle(int pairId) {
    if (!pairs.remove(pairId)) pairs.add(pairId);
    notifyListeners();
  }

  void choose(int pairId) {
    pairs
      ..clear()
      ..add(pairId);
    notifyListeners();
  }

  /// Empties the draft once its photos are queued.
  void sent() {
    photos.clear();
    pairs.clear();
    notifyListeners();
  }

  static void _discard(LocalPhoto p) => File(p.path).parent.delete(recursive: true).ignore();
}
