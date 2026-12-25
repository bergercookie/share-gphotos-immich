import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'models.dart';

/// The pairs and photos this phone knows, kept in one file.
class Library {
  Library(this._file);

  final File _file;
  final List<Pair> pairs = [];
  final List<Item> items = [];
  int _nextId = 1;
  Timer? _timer;
  Future<void> _writing = Future.value();

  int newId() => _nextId++;

  Pair? pair(int id) => pairs.where((p) => p.id == id).firstOrNull;
  Iterable<Item> of(int pairId) => items.where((i) => i.pairId == pairId);

  Future<void> load() async {
    if (!_file.existsSync()) return;
    try {
      final j = jsonDecode(await _file.readAsString()) as Json;
      pairs.addAll([for (final p in j['pairs'] as List) Pair.fromJson(p as Json)]);
      items.addAll([for (final i in j['items'] as List) Item.fromJson(i as Json)]);
      _nextId = j['next_id'] as int;
    } on Object {
      // Starting empty is better than never starting. The file is kept aside.
      pairs.clear();
      items.clear();
      await _file.rename('${_file.path}.unreadable');
    }
  }

  /// Saves soon. Changes in quick succession are written once. If the storage
  /// is full, the old file stays and the next change tries again.
  void changed() => _timer ??= Timer(const Duration(milliseconds: 400), () => save().ignore());

  /// Saves now. The new file replaces the old one only when it is complete.
  Future<void> save() {
    _timer?.cancel();
    _timer = null;
    final text = jsonEncode({'next_id': _nextId, 'pairs': pairs, 'items': items});
    return _writing = _writing.catchError((_) {}).then((_) async {
      final fresh = File('${_file.path}.new');
      await fresh.writeAsString(text, flush: true);
      await fresh.rename(_file.path);
    });
  }

  Future<void> close() => _timer == null ? _writing : save();
}
