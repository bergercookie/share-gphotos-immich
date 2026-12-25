import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../data/api.dart';
import '../data/models.dart';
import 'photos.dart';

PhotoPlatform createPhotoPlatform() => AndroidPhotos();

class _FilePhoto extends LocalPhoto {
  _FilePhoto(this.path, this.name, this.size, this.taken);

  factory _FilePhoto.fromMap(Map<Object?, Object?> m) {
    final taken = m['taken'] as int?;
    return _FilePhoto(
      m['path']! as String,
      m['name']! as String,
      m['size']! as int,
      taken == null ? null : DateTime.fromMillisecondsSinceEpoch(taken),
    );
  }

  final String path;
  @override
  final String name;
  @override
  final int size;
  @override
  final DateTime? taken;

  @override
  ImageProvider? get preview => isVideo ? null : ResizeImage(FileImage(File(path)), width: 300);

  @override
  Json toJson() => {'path': path, 'name': name, 'size': size, 'taken': taken?.millisecondsSinceEpoch};

  @override
  Future<List<Item>> upload(Api api, List<int> pairIds, void Function(double) onProgress) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
    try {
      final request = await client.postUrl(uploadUrl(api, pairIds));
      api.headers.forEach(request.headers.set);
      request
        ..followRedirects = false
        ..contentLength = size;
      var sent = 0;
      await request.addStream(
        File(path).openRead().map((chunk) {
          sent += chunk.length;
          onProgress(sent / size);
          return chunk;
        }),
      );
      final response = await request.close();
      final body = await response.transform(utf8.decoder).join();
      return [for (final i in api.read(response.statusCode, body) as List) Item(i as Json)];
    } on IOException {
      throw const ApiException('The connection was lost while sending', code: 'offline');
    } finally {
      client.close(force: true);
    }
  }

  @override
  Future<void> discard() async {
    try {
      await File(path).parent.delete(recursive: true); // each file has its own folder
    } on FileSystemException {
      // Already gone.
    }
  }
}

class AndroidPhotos implements PhotoPlatform {
  AndroidPhotos() {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'shared') await _takeShared();
    });
    _incoming.onListen = _takeShared;
  }

  static const _channel = MethodChannel('twofold/photos');
  final _incoming = StreamController<List<LocalPhoto>>.broadcast();

  Future<void> _takeShared() async {
    try {
      final photos = await _invoke('takeShared');
      if (photos.isNotEmpty) _incoming.add(photos);
    } on ApiException catch (e) {
      _incoming.addError(e);
    }
  }

  Future<List<LocalPhoto>> _invoke(String method) async {
    try {
      final list = await _channel.invokeListMethod<Map<Object?, Object?>>(method) ?? const [];
      return [for (final m in list) _FilePhoto.fromMap(m)];
    } on PlatformException catch (e) {
      throw ApiException(e.message ?? 'The photos could not be read');
    }
  }

  @override
  Stream<List<LocalPhoto>> get incoming => _incoming.stream;

  @override
  Future<List<LocalPhoto>> pick() => _invoke('pick');

  @override
  LocalPhoto? restore(Json saved) => File(saved['path'] as String).existsSync() ? _FilePhoto.fromMap(saved) : null;

  @override
  bool get canHandOff => true;

  @override
  Future<LocalPhoto> download(Api api, Item item) async {
    final dir = await _channel.invokeMethod<String>('newHandOffFolder');
    final file = File('$dir/${item.name}');
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 20);
    try {
      final request = await client.getUrl(api.url('/items/${item.id}/file'));
      api.headers.forEach(request.headers.set);
      request.followRedirects = false;
      final response = await request.close();
      if (response.statusCode != 200) {
        api.read(response.statusCode, await response.transform(utf8.decoder).join());
      }
      await response.pipe(file.openWrite());
    } on IOException {
      throw const ApiException('The connection was lost while fetching the photos', code: 'offline');
    } finally {
      client.close(force: true);
    }
    return _FilePhoto(file.path, item.name, await file.length(), null);
  }

  @override
  Future<HandOff> handOff(List<LocalPhoto> photos) async {
    try {
      final opened = await _channel.invokeMethod<bool>('handOff', [for (final p in photos) (p as _FilePhoto).path]);
      return opened ?? false ? HandOff.opened : HandOff.notInstalled;
    } on PlatformException catch (e) {
      throw ApiException(e.message ?? 'Google Photos could not be opened');
    }
  }
}
