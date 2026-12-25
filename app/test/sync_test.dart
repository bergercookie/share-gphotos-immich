import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:share_gphotos_immich/data/app_state.dart';
import 'package:share_gphotos_immich/data/failure.dart';
import 'package:share_gphotos_immich/data/google.dart';
import 'package:share_gphotos_immich/data/immich.dart';
import 'package:share_gphotos_immich/data/models.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fakes.dart';

const _address = 'https://immich.example.com';

/// The app's working parts against imitated services, without a screen.
class Bench {
  Bench(this.cloud, this.phone, this.app, this.secrets);

  final FakeCloud cloud;
  final FakePhone phone;
  final AppState app;
  final FakeSecrets secrets;

  static Future<Bench> start({FakeCloud? cloud, bool connect = true, bool google = true}) async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    final folder = Directory.systemTemp.createTempSync('sgi');
    cloud ??= FakeCloud();
    final b = Bench._(cloud, FakePhone(folder, cloud), FakeSecrets(), await SharedPreferences.getInstance());
    addTearDown(() async {
      await b.app.engine.close();
      folder.deleteSync(recursive: true);
    });
    await b.app.start();
    if (connect) await b.app.connectImmich(_address, key: 'good-key');
    if (google) await b.app.connectGoogle();
    return b;
  }

  factory Bench._(FakeCloud cloud, FakePhone phone, FakeSecrets secrets, SharedPreferences prefs) => Bench(
    cloud,
    phone,
    AppState(
      prefs: prefs,
      phone: phone,
      client: cloud.client,
      folder: phone.folder,
      secrets: secrets,
      retry: const Duration(milliseconds: 10),
    ),
    secrets,
  );

  /// The app after Android ended it and the owner opened it again.
  Future<Bench> restart() async {
    await app.engine.close();
    final b = Bench._(cloud, phone, secrets, app.prefs);
    addTearDown(b.app.engine.close);
    await b.app.start();
    return b;
  }

  Future<Pair> pair(FakeAlbum immich, {String? google, bool backfill = false}) async {
    final album = (await app.immich!.albums()).firstWhere((a) => a.id == immich.id);
    final p = await app.addPair(
      immich: album,
      auto: google == null ? null : await app.google.createAlbum(google),
      name: 'Existing album',
      backfill: backfill,
    );
    await until(() => !p.comparing && p.comparedAt != null);
    return p;
  }

  Future<void> share(List<String> names, List<Pair> pairs) async {
    app.draft
      ..pairs.clear()
      ..add([for (final n in names) phone.photo(n)]);
    app.draft.pairs
      ..clear()
      ..addAll(pairs.map((p) => p.id));
    await app.share();
  }

  Item item(String name) => app.library.items.lastWhere((i) => i.name == name);
  Future<void> idle() => until(() => !app.library.items.any((i) => i.pending));
}

Future<void> until(bool Function() ready) async {
  final end = DateTime.now().add(const Duration(seconds: 10));
  while (!ready()) {
    if (DateTime.now().isAfter(end)) fail('waited too long');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  test('a shared photo reaches both albums, and our copy is deleted', () async {
    final b = await Bench.start();
    final immich = b.cloud.immichAlbum('Crete');
    final p = await b.pair(immich, google: 'Crete too');
    await b.share(['a.jpg', 'b.jpg'], [p]);
    await b.idle();
    expect(immich.assets.map((a) => String.fromCharCodes(a.bytes)), ['bytes of a.jpg', 'bytes of b.jpg']);
    final google = b.cloud.googleAlbums.values.single;
    expect(google.assets.map((a) => (a.name, String.fromCharCodes(a.bytes))), [
      ('a.jpg', 'bytes of a.jpg'),
      ('b.jpg', 'bytes of b.jpg'),
    ]);
    await until(() => b.phone.files == 0);
    expect(b.phone.working.first, 2, reason: 'keeps running in the background');
    await until(() => b.phone.working.last == 0);
    await b.app.engine.compare(p);
    expect(b.app.library.items, hasLength(2), reason: 'comparing does not find them a second time');
  });

  test('one photo for two pairs is uploaded to Immich once', () async {
    final b = await Bench.start();
    final one = b.cloud.immichAlbum('One'), two = b.cloud.immichAlbum('Two');
    await b.share(['a.jpg'], [await b.pair(one, google: 'One'), await b.pair(two, google: 'Two')]);
    await b.idle();
    expect((one.assets.length, two.assets.length, b.cloud.uploads), (1, 1, 1));
    expect(b.cloud.googleAlbums.values.map((a) => a.assets.length), [1, 1]);
  });

  test('an existing Google album waits for the owner', () async {
    final b = await Bench.start(google: false);
    final immich = b.cloud.immichAlbum('Family');
    final p = await b.pair(immich);
    await b.share(['a.jpg'], [p]);
    await b.idle();
    final item = b.item('a.jpg');
    expect(immich.assets, hasLength(1));
    expect(item.waiting, isTrue);
    expect(b.phone.files, 1, reason: 'the file is still needed');
    expect(await (await b.app.engine.fetch(item)).readAsString(), 'bytes of a.jpg');
    item.handedOver = true;
    await b.app.engine.confirm([item]);
    expect(item.google.state, DeliveryState.done);
    expect(b.phone.files, 1, reason: 'Google Photos may still be reading it');
    expect(b.cloud.requests.where((r) => r.url.host.contains('google')), isEmpty);
  });

  for (final major in [2, 3, 4]) {
    test('photos added in Immich $major elsewhere go to Google', () async {
      final b = await Bench.start(cloud: FakeCloud(immichMajor: major));
      final immich = b.cloud.immichAlbum('Crete', ['old1.jpg', 'old2.jpg', 'old3.jpg']);
      final p = await b.pair(immich, google: 'Crete');
      expect(b.app.library.items, hasLength(3));
      expect(b.cloud.googleAlbums.values.single.assets, isEmpty, reason: 'older photos were not asked for');
      immich.assets.add(b.cloud.asset('new.jpg', 'fresh'.codeUnits));
      await b.app.engine.compare(p);
      await b.idle();
      expect(b.cloud.googleAlbums.values.single.assets.map((a) => (a.name, String.fromCharCodes(a.bytes))), [
        ('new.jpg', 'fresh'),
      ]);
      expect(b.phone.files, 0);
    });
  }

  test('older photos are included when asked for', () async {
    final b = await Bench.start();
    await b.pair(b.cloud.immichAlbum('Crete', ['1.jpg', '2.jpg', '3.jpg']), google: 'Crete', backfill: true);
    await b.idle();
    expect(b.cloud.googleAlbums.values.single.assets, hasLength(3));
  });

  test('without a network photos wait, even over a restart', () async {
    var b = await Bench.start();
    final immich = b.cloud.immichAlbum('Crete');
    final p = await b.pair(immich, google: 'Crete');
    b.cloud.offline = true;
    await b.share(['a.jpg'], [p]);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(b.item('a.jpg').pending, isTrue);
    expect(b.item('a.jpg').immich.attempts, 0, reason: 'being offline is not the photo\'s fault');
    b = await b.restart();
    b.cloud.offline = false;
    b.app.engine.wake();
    await b.idle();
    expect((immich.assets.length, b.cloud.googleAlbums.values.single.assets.length), (1, 1));
  });

  test('passing trouble is retried and lasting trouble is reported', () async {
    final b = await Bench.start();
    final p = await b.pair(b.cloud.immichAlbum('Crete'), google: 'Crete');
    b.cloud.trouble['POST /assets'] = [FakeCloud.error(503), FakeCloud.error(500)];
    b.cloud.trouble['POST :batchCreate'] = [FakeCloud.error(400, 'odd file')];
    await b.share(['a.jpg'], [p]);
    await b.idle();
    final item = b.item('a.jpg');
    expect(item.immich.state, DeliveryState.done);
    expect(item.google.state, DeliveryState.failed);
    expect(item.google.error, contains('odd file'));
    expect(b.phone.files, 1, reason: 'kept for trying again');
    b.app.engine.retryFailed([item]);
    await b.idle();
    expect(item.google.state, DeliveryState.done);
  });

  test('a file Google does not take still reaches Immich', () async {
    final b = await Bench.start();
    final immich = b.cloud.immichAlbum('Crete');
    await b.share(['film.webm'], [await b.pair(immich, google: 'Crete')]);
    await b.idle();
    expect(immich.assets, hasLength(1));
    expect(b.item('film.webm').google.error, 'Google Photos does not accept this file type');
    await b.app.engine.giveUp(b.item('film.webm'));
    expect(b.phone.files, 0);
  });

  test('a withdrawn key stops the work until it is fixed', () async {
    final b = await Bench.start();
    final immich = b.cloud.immichAlbum('Crete');
    final p = await b.pair(immich, google: 'Crete');
    b.cloud.key = 'other-key';
    await b.share(['a.jpg'], [p]);
    await until(() => b.app.immichProblem.isNotEmpty);
    expect(b.item('a.jpg').immich.state, DeliveryState.pending);
    await b.app.connectImmich(_address, key: 'other-key');
    await b.idle();
    expect(immich.assets, hasLength(1));
  });

  test('an old Google token is replaced, and lost access is reported', () async {
    final b = await Bench.start();
    final p = await b.pair(b.cloud.immichAlbum('Crete'), google: 'Crete');
    b.phone.stale = 'token-0';
    await b.share(['a.jpg'], [p]);
    await b.idle();
    expect(b.item('a.jpg').google.state, DeliveryState.done);
    b.phone.googleAccess = false;
    await b.share(['b.jpg'], [p]);
    await until(() => b.app.googleProblem.isNotEmpty);
    expect(b.app.googleReady, isFalse);
  });

  test('large files continue where the connection broke', () async {
    final b = await Bench.start();
    final bytes = Uint8List(GooglePhotos.wholeUpTo + 12345);
    for (var i = 0; i < bytes.length; i += 997) {
      bytes[i] = i & 0xff;
    }
    final google = GooglePhotos(b.cloud.client, b.phone, wait: Duration.zero);
    final album = await google.createAlbum('Films');
    b.cloud.pieceErrors = 2;
    final progress = <double>[];
    final file = File(b.phone.photo('film.mp4', bytes).path);
    await google.add(file, name: 'film.mp4', albumId: album.id, onProgress: progress.add);
    expect(b.cloud.googleAlbums[album.id]!.assets.single.bytes, bytes);
    expect(progress.last, 1);
  });

  test('sharing a photo again repairs what is missing', () async {
    final b = await Bench.start();
    final immich = b.cloud.immichAlbum('Crete');
    final p = await b.pair(immich, google: 'Crete');
    await b.share(['a.jpg'], [p]);
    await b.idle();
    immich.assets.clear();
    b.cloud.assets.clear(); // deleted in Immich
    await b.share(['a.jpg'], [p]);
    await b.idle();
    expect(immich.assets, hasLength(1));
    expect(b.app.library.items, hasLength(1));
    expect(b.cloud.googleAlbums.values.single.assets, hasLength(1), reason: 'not added twice');
  });

  test('removing a pair drops its photos and files', () async {
    final b = await Bench.start();
    final p = await b.pair(b.cloud.immichAlbum('Crete'));
    await b.share(['a.jpg'], [p]);
    await b.idle();
    await b.app.engine.removePair(p);
    expect((b.app.library.items.length, b.app.pairs.length, b.phone.files), (0, 0, 0));
  });

  test('forgotten files are deleted after two days, needed ones stay', () async {
    final b = await Bench.start();
    await b.share(['needed.jpg'], [await b.pair(b.cloud.immichAlbum('Crete'))]);
    await b.idle();
    final old = File(b.phone.photo('old.jpg').path).parent;
    b.phone.photo('recent.jpg');
    for (final d in [old.path, File(b.item('needed.jpg').path!).parent.path]) {
      Process.runSync('touch', ['-d', '3 days ago', d]);
    }
    await b.app.engine.sweep(Directory('${b.phone.folder.path}/photos'));
    expect(b.phone.files, 2);
    expect(old.existsSync(), isFalse);
  });

  group('connecting Immich', () {
    test('with the login makes a limited key and forgets the password', () async {
      final b = await Bench.start(connect: false);
      await b.app.connectImmich(_address, email: ' me@example.com ', password: 'secret words');
      expect(b.secrets.values, {'immich-key': 'good-key'});
      expect(b.cloud.permissions, immichPermissions);
      expect(b.cloud.requests.any((r) => r.url.path == '/api/auth/logout'), isTrue);
      for (final k in b.app.prefs.getKeys()) {
        expect('${b.app.prefs.get(k)}', isNot(contains('secret')));
        expect('${b.app.prefs.get(k)}', isNot(contains('good-key')));
      }
      expect((await b.restart()).app.immich, isNotNull);
    });

    Future<String> refused(Bench b, {String key = '', String password = ''}) async {
      try {
        await b.app.connectImmich(_address, key: key, email: 'me@example.com', password: password);
      } on Failure catch (e) {
        expect(b.secrets.values, isEmpty, reason: 'nothing is saved');
        return e.message;
      }
      fail('accepted');
    }

    test('explains what is wrong', () async {
      final b = await Bench.start(connect: false);
      expect(await refused(b, password: 'wrong'), 'Immich does not accept this email and password');
      expect(await refused(b, key: 'wrong'), 'Immich does not accept this API key');
      b.cloud.permissions = ['album.read'];
      expect(await refused(b, key: 'good-key'), contains('asset.upload'));
      b.cloud.offline = true;
      expect(await refused(b, key: 'good-key'), 'Immich could not be reached');
    });

    test('refuses another account while there are pairs', () async {
      final b = await Bench.start();
      await b.pair(b.cloud.immichAlbum('Crete'));
      b.cloud.userId = 'user-2';
      await expectLater(b.app.connectImmich(_address, key: 'good-key'), throwsA(isA<Failure>()));
    });

    test('never follows a redirect with the key', () async {
      final b = await Bench.start(connect: false);
      b.cloud.trouble['GET /server/version'] = [FakeCloud.error(302)];
      expect(await refused(b, key: 'good-key'), contains('final address'));
      expect(b.cloud.requests.every((r) => !r.followRedirects), isTrue);
    });
  });

  test('an unreadable library is kept aside and the app starts', () async {
    final b = await Bench.start();
    await b.app.engine.close();
    File('${b.phone.folder.path}/library.json').writeAsStringSync('{"pairs": [');
    final again = await b.restart();
    expect(again.app.pairs, isEmpty);
    expect(File('${b.phone.folder.path}/library.json.unreadable').existsSync(), isTrue);
  });
}
