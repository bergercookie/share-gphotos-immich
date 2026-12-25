import 'package:material_ui/material_ui.dart';

import '../data/api.dart';
import '../data/models.dart';
import 'photos_stub.dart'
    if (dart.library.js_interop) 'photos_web.dart'
    if (dart.library.io) 'photos_android.dart'
    as impl;

/// A photo or video on this device.
abstract class LocalPhoto {
  String get name;
  int get size;
  DateTime? get taken;

  /// A small picture, or null for videos and formats that cannot be shown.
  ImageProvider? get preview;

  bool get isVideo =>
      RegExp(r'\.(3gp|3g2|asf|avi|m2ts?|m4v|mkv|mov|mp4|mpe?g|mts|wmv|webm)$', caseSensitive: false).hasMatch(name);

  /// Sends the file and returns the items the server made of it.
  Future<List<Item>> upload(Api api, List<int> pairIds, void Function(double progress) onProgress);

  /// Deletes our copy of the file, if there is one.
  Future<void> discard() async {}

  /// How to find this file after a restart, or null if that is impossible.
  Json? toJson() => null;

  Uri uploadUrl(Api api, List<int> pairIds) => api.url('/uploads', {
    'name': name,
    'links': pairIds.join(','),
    if (taken != null) 'taken': '${taken!.millisecondsSinceEpoch}',
  });
}

enum HandOff { opened, notInstalled }

/// What each platform does differently with photos.
abstract class PhotoPlatform {
  factory PhotoPlatform() => impl.createPhotoPlatform();

  /// Photos that arrive from outside: shared from another app, or dropped on
  /// the browser window.
  Stream<List<LocalPhoto>> get incoming;

  Future<List<LocalPhoto>> pick();

  LocalPhoto? restore(Json saved);

  /// Whether this device can pass files to the Google Photos app.
  bool get canHandOff;

  Future<LocalPhoto> download(Api api, Item item);

  /// Opens Google Photos with the files, where the owner picks the album.
  Future<HandOff> handOff(List<LocalPhoto> photos);
}
