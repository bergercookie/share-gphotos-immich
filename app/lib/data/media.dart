import 'dart:async';

import 'failure.dart';

const _types = {
  'avif': 'image/avif', 'bmp': 'image/bmp', 'gif': 'image/gif', 'heic': 'image/heic', 'heif': 'image/heif', //
  'ico': 'image/x-icon', 'jpg': 'image/jpeg', 'jpeg': 'image/jpeg', 'png': 'image/png', 'tif': 'image/tiff',
  'tiff': 'image/tiff', 'webp': 'image/webp', 'jxl': 'image/jxl', 'jp2': 'image/jp2',
  'psd': 'image/vnd.adobe.photoshop', 'dng': 'image/x-adobe-dng', 'cr2': 'image/x-canon-cr2',
  'cr3': 'image/x-canon-cr3', 'nef': 'image/x-nikon-nef', 'arw': 'image/x-sony-arw', 'orf': 'image/x-olympus-orf',
  'raf': 'image/x-fuji-raf', 'rw2': 'image/x-panasonic-rw2', 'pef': 'image/x-pentax-pef',
  'srw': 'image/x-samsung-srw', '3gp': 'video/3gpp', '3g2': 'video/3gpp2', 'asf': 'video/x-ms-asf',
  'avi': 'video/x-msvideo', 'm2t': 'video/mp2t', 'm2ts': 'video/mp2t', 'm4v': 'video/x-m4v',
  'mkv': 'video/x-matroska', 'mov': 'video/quicktime', 'mp4': 'video/mp4', 'mpg': 'video/mpeg',
  'mpeg': 'video/mpeg', 'mts': 'video/mp2t', 'wmv': 'video/x-ms-wmv', 'webm': 'video/webm',
};
const _notForGoogle = {'jxl', 'jp2', 'psd', 'webm'};

String _extension(String name) => name.contains('.') ? name.split('.').last.toLowerCase() : '';

String mimeType(String name) => _types[_extension(name)] ?? 'application/octet-stream';

bool isVideo(String name) => mimeType(name).startsWith('video/');

/// Why Google Photos will not take a file, or null when it will.
String? googleProblem(String name, int size) {
  final e = _extension(name);
  if (!_types.containsKey(e) || _notForGoogle.contains(e)) return 'Google Photos does not accept this file type';
  if (isVideo(name)) return size > 20 << 30 ? 'Google Photos does not accept videos over 20 GB' : null;
  return size > 200 << 20 ? 'Google Photos does not accept photos over 200 MB' : null;
}

/// Makes a name from another device safe to use for a file here.
String fileName(String name) {
  var n = name.split(RegExp(r'[/\\]')).last.replaceAll(RegExp(r'[\x00-\x1f\x7f:*?"<>|]'), '_');
  if (n.length > 150) n = n.substring(n.length - 150);
  return n.isEmpty || n.startsWith('.') ? 'photo$n' : n;
}

/// Reports a transfer's progress and gives up once nothing has moved for a
/// while, which a dead mobile connection does not notice by itself.
class Stall {
  final _dead = Completer<Never>();
  Timer? _timer;

  void _touch() {
    _timer?.cancel();
    _timer = Timer(const Duration(minutes: 4), () {
      if (!_dead.isCompleted) _dead.completeError('stalled');
    });
  }

  Stream<List<int>> stream(Stream<List<int>> source, int size, void Function(double)? onProgress) {
    var sent = 0;
    return source.map((chunk) {
      _touch();
      sent += chunk.length;
      onProgress?.call(size == 0 ? 1 : sent / size);
      return chunk;
    });
  }

  Future<T> guard<T>(Future<T> work, String service) async {
    _touch();
    _dead.future.ignore();
    try {
      return await Future.any([work, _dead.future]);
    } on String {
      throw Failure('The connection to $service stalled', kind: FailureKind.offline);
    } finally {
      _timer?.cancel();
    }
  }
}
