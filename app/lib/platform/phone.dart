import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../data/failure.dart';
import '../data/google.dart';
import '../data/media.dart' as media;

/// Our own copy of a photo or video.
class LocalPhoto {
  const LocalPhoto({required this.path, required this.name, required this.size, required this.sha1, this.taken});

  LocalPhoto.fromMap(Map<Object?, Object?> m)
    : path = m['path']! as String,
      name = m['name']! as String,
      size = m['size']! as int,
      sha1 = m['sha1']! as String,
      taken = m['taken'] is int ? DateTime.fromMillisecondsSinceEpoch(m['taken']! as int) : null;

  final String path, name, sha1;
  final int size;
  final DateTime? taken;

  bool get isVideo => media.isVideo(name);

  /// A small picture, or null for videos.
  ImageProvider? get preview => isVideo ? null : ResizeImage(FileImage(File(path)), width: 300);
}

/// What only Android can do for us. The other side is MainActivity.kt.
abstract class Phone implements GoogleAccess {
  /// Photos shared to this app from another app.
  Stream<List<LocalPhoto>> get incoming;

  Future<List<LocalPhoto>> pick();

  /// A new empty folder for one file.
  Future<String> newFolder();

  /// Opens Google Photos with the files, where the owner picks the album.
  /// Returns false when Google Photos is not installed.
  Future<bool> handOff(List<String> paths);

  /// Asks for access to Google Photos, with Google's own screen.
  Future<void> connectGoogle();

  /// The fingerprint that Google knows this build by.
  Future<String> fingerprint();

  /// Opens the Google Photos app. False when it is not installed.
  Future<bool> openGooglePhotos();

  /// Asks to show the progress of uploads. Android asks only once or twice.
  Future<void> allowNotifications();

  /// Keeps uploads running while another app is in front.
  Future<void> setWorking(int photos);
}

class AndroidPhone implements Phone {
  AndroidPhone() {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'shared') await _takeShared();
    });
    _incoming.onListen = _takeShared;
  }

  static const _channel = MethodChannel('share_gphotos_immich/phone');
  final _incoming = StreamController<List<LocalPhoto>>.broadcast();

  Future<T> _invoke<T>(String method, [Object? arguments]) async {
    try {
      return await _channel.invokeMethod(method, arguments) as T;
    } on PlatformException catch (e) {
      throw Failure(
        e.message ?? 'Android could not do this',
        kind: switch (e.code) {
          'google-access' => FailureKind.auth,
          'google-offline' => FailureKind.offline,
          _ => FailureKind.permanent,
        },
      );
    }
  }

  Future<List<LocalPhoto>> _photos(String method) async => [
    for (final m in await _invoke<List<Object?>>(method)) LocalPhoto.fromMap(m! as Map<Object?, Object?>),
  ];

  Future<void> _takeShared() async {
    try {
      final photos = await _photos('takeShared');
      if (photos.isNotEmpty) _incoming.add(photos);
    } on Failure catch (e) {
      _incoming.addError(e);
    }
  }

  @override
  Stream<List<LocalPhoto>> get incoming => _incoming.stream;
  @override
  Future<List<LocalPhoto>> pick() => _photos('pick');
  @override
  Future<String> newFolder() => _invoke('newFolder');
  @override
  Future<bool> handOff(List<String> paths) => _invoke('handOff', paths);
  @override
  Future<void> connectGoogle() => _invoke('connectGoogle');
  @override
  Future<String> googleToken() => _invoke('googleToken');
  @override
  Future<void> forgetGoogleToken(String token) => _invoke('forgetGoogleToken', token);
  @override
  Future<String> fingerprint() => _invoke('fingerprint');
  @override
  Future<bool> openGooglePhotos() => _invoke('openGooglePhotos');
  @override
  Future<void> allowNotifications() => _invoke('allowNotifications');
  @override
  Future<void> setWorking(int photos) => _invoke('setWorking', photos);
}
