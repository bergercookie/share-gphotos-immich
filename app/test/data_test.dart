import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:share_gphotos_immich/data/failure.dart';
import 'package:share_gphotos_immich/data/immich.dart';
import 'package:share_gphotos_immich/data/media.dart';
import 'package:share_gphotos_immich/data/releases.dart';
import 'package:share_gphotos_immich/data/version.dart';

import 'fakes.dart';

void main() {
  test('versions sort by number', () {
    const order = ['dev', '0.1.0', 'v0.2.0', '0.2.1', '0.10.0', '1.0.0'];
    for (var i = 1; i < order.length; i++) {
      expect(Version.parse(order[i - 1]).compareTo(Version.parse(order[i])), lessThan(0), reason: order[i]);
    }
    expect(Version.parse('v1.0.0').compareTo(Version.parse('1.0.0')), 0);
  });

  group('checking for updates', () {
    final latest = Release(Version.parse('v0.2.0'), 'https://example.com/v0.2.0');
    test('compares this build with the latest release', () {
      final newer = updateMessage('0.1.0', latest);
      expect((newer.text, newer.url), ('Version 0.2.0 is available. You have 0.1.0.', latest.url));
      expect(updateMessage('0.2.0', latest).text, 'You have the latest version.');
      expect(updateMessage('0.2.0', null).text, contains('No version'));
      expect(updateMessage('dev', latest).text, contains('development build'));
    });
    test('reads the latest release of GitHub', () async {
      final found = await fetchLatest(
        MockClient((r) async {
          expect('${r.url}', 'https://api.github.com/repos/bergercookie/share-gphotos-immich/releases/latest');
          return FakeCloud.json({'tag_name': 'v0.3.0', 'html_url': 'https://github.com/x'});
        }),
      );
      expect('${found!.version}', '0.3.0');
    });
    test('knows when nothing is published', () async {
      expect(await fetchLatest(MockClient((_) async => FakeCloud.error(404))), isNull);
    });
    test('says when GitHub cannot be reached', () {
      final client = MockClient((_) async => throw http.ClientException('no'));
      expect(fetchLatest(client), throwsA(isA<Failure>()));
    });
  });

  test('Immich addresses', () {
    expect('${parseImmichAddress(' photos.example.com/ ')}', 'https://photos.example.com');
    expect('${parseImmichAddress('https://example.com:8443/immich/api/')}', 'https://example.com:8443/immich');
    for (final ok in [
      '192.168.1.5:2283',
      '10.0.0.2',
      '172.20.0.1',
      '100.100.1.1',
      'nas',
      'nas.local',
      'nas.lan',
      '[fd00::1]:80',
      'localhost',
    ]) {
      expect(parseImmichAddress('http://$ok').scheme, 'http', reason: ok);
    }
    for (final bad in [
      '',
      'http://photos.example.com',
      'http://8.8.8.8',
      'http://172.32.0.1',
      'http://192.168.1.5.example.com',
      'http://local.example.com',
      'ftp://photos.example.com',
      'https://user:pass@photos.example.com',
    ]) {
      expect(() => parseImmichAddress(bad), throwsA(isA<Failure>()), reason: bad);
    }
  });

  test('names from elsewhere cannot leave their folder', () {
    expect(fileName('../../etc/passwd'), 'passwd');
    expect(fileName(r'a\..\b.jpg'), 'b.jpg');
    expect(fileName('..'), isNot(startsWith('.')));
    expect(fileName(''), 'photo');
    expect(fileName('a:b?.jpg'), 'a_b_.jpg');
    expect(fileName('${'x' * 400}.jpg'), allOf(hasLength(150), endsWith('.jpg')));
  });
}
