import 'dart:async';
import 'dart:js_interop';

import 'package:material_ui/material_ui.dart';
import 'package:web/web.dart' as web;

import '../data/api.dart';
import '../data/models.dart';
import 'photos.dart';

PhotoPlatform createPhotoPlatform() => WebPhotos();

class _WebPhoto extends LocalPhoto {
  _WebPhoto(this.file);

  final web.File file;
  String? _objectUrl;

  @override
  String get name => file.name;
  @override
  int get size => file.size;
  @override
  DateTime? get taken => DateTime.fromMillisecondsSinceEpoch(file.lastModified);

  @override
  ImageProvider? get preview =>
      isVideo ? null : ResizeImage(NetworkImage(_objectUrl ??= web.URL.createObjectURL(file)), width: 300);

  @override
  Future<void> discard() async {
    if (_objectUrl case final url?) web.URL.revokeObjectURL(url);
    _objectUrl = null;
  }

  @override
  Future<List<Item>> upload(Api api, List<int> pairIds, void Function(double) onProgress) {
    // XMLHttpRequest streams the file from disk and reports progress; fetch
    // does neither for uploads.
    final done = Completer<List<Item>>();
    final xhr = web.XMLHttpRequest()..open('POST', uploadUrl(api, pairIds).toString());
    void lost(web.Event _) =>
        done.completeError(const ApiException('The connection was lost while sending', code: 'offline'));
    xhr.upload.onprogress = ((web.ProgressEvent e) {
      if (e.lengthComputable && e.total > 0) onProgress(e.loaded / e.total);
    }).toJS;
    xhr
      ..onerror = lost.toJS
      ..onabort = lost.toJS
      ..onload = ((web.Event _) {
        try {
          done.complete([for (final i in api.read(xhr.status, xhr.responseText) as List) Item(i as Json)]);
        } on ApiException catch (e) {
          done.completeError(e);
        }
      }).toJS
      ..send(file);
    return done.future;
  }
}

class WebPhotos implements PhotoPlatform {
  WebPhotos() {
    void over(web.DragEvent e) => e.preventDefault();
    void drop(web.DragEvent e) {
      e.preventDefault();
      final photos = _read(e.dataTransfer?.files);
      if (photos.isNotEmpty) _incoming.add(photos);
    }

    web.window
      ..addEventListener('dragover', over.toJS)
      ..addEventListener('drop', drop.toJS);
  }

  final _incoming = StreamController<List<LocalPhoto>>.broadcast();

  static List<LocalPhoto> _read(web.FileList? files) => [
    for (var i = 0; i < (files?.length ?? 0); i++) _WebPhoto(files!.item(i)!),
  ];

  @override
  Stream<List<LocalPhoto>> get incoming => _incoming.stream;

  @override
  Future<List<LocalPhoto>> pick() {
    final done = Completer<List<LocalPhoto>>();
    final input = web.HTMLInputElement()
      ..type = 'file'
      ..multiple = true
      ..accept = 'image/*,video/*,.heic,.heif,.dng,.cr2,.cr3,.nef,.arw,.raf,.rw2,.orf,.mkv';
    void finish(web.Event _) {
      if (!done.isCompleted) done.complete(_read(input.files));
      input.remove();
    }

    input
      ..style.display = 'none'
      ..addEventListener('change', finish.toJS)
      ..addEventListener('cancel', finish.toJS);
    web.document.body!.append(input);
    input.click();
    return done.future;
  }

  @override
  LocalPhoto? restore(Json saved) => null;

  @override
  bool get canHandOff => false;

  @override
  Future<LocalPhoto> download(Api api, Item item) => throw UnsupportedError('Only phones hand photos over');

  @override
  Future<HandOff> handOff(List<LocalPhoto> photos) => throw UnsupportedError('Only phones hand photos over');
}
