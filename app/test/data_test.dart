import 'package:flutter_test/flutter_test.dart';
import 'package:twofold/data/api.dart';
import 'package:twofold/data/models.dart';
import 'package:twofold/data/version.dart';
import 'package:twofold/features/settings/settings_screen.dart';

void main() {
  test('versions sort in the order they were published', () {
    const order = ['dev', '0.1.0-nightly.202601010200', '0.1.0-nightly.202601020200', '0.1.0', 'v0.1.1', '0.10.0'];
    for (var i = 1; i < order.length; i++) {
      expect(Version.parse(order[i - 1]).compareTo(Version.parse(order[i])), lessThan(0), reason: order[i]);
    }
    expect(Version.parse('v1.0.0').compareTo(Version.parse('1.0.0')), 0);
  });

  group('checking for updates', () {
    Release r(String v) => Release({'version': v, 'url': 'https://example.com/$v'});
    final stable = r('0.2.0'), nightly = r('0.3.0-nightly.202601020200');
    String? url(String mine, {Release? s, Release? n}) => updateMessage(mine, stable: s, nightly: n).url;

    test('offers a newer release', () => expect(url('0.1.0', s: stable, n: nightly), endsWith('/0.2.0')));
    test('does not offer nightlies to a release', () => expect(url('0.2.0', s: stable, n: nightly), isNull));
    test('offers a newer nightly to a nightly', () {
      expect(url('0.3.0-nightly.202601010200', s: stable, n: nightly), endsWith('202601020200'));
    });
    test('offers the finished release to a nightly', () {
      expect(url('0.2.0-nightly.202601010200', s: stable), endsWith('/0.2.0'));
    });
    test('explains the rest', () {
      expect(updateMessage('0.2.0', stable: stable).text, 'You have the latest version.');
      expect(updateMessage('0.2.0').text, contains('No version'));
      expect(updateMessage('dev', stable: stable).text, contains('development build'));
    });
  });

  test('server addresses', () {
    String ok(String s) => parseServerAddress(s, allowInsecure: false).toString();
    expect(ok(' photos.example.com '), 'https://photos.example.com');
    expect(ok('https://photos.example.com:8443/pairs?x=1'), 'https://photos.example.com:8443');
    expect(ok('http://localhost:8080'), 'http://localhost:8080');
    for (final bad in [
      '',
      'http://photos.example.com',
      'ftp://photos.example.com',
      'https://user:pass@photos.example.com',
      'http://localhost.example.com',
    ]) {
      expect(() => ok(bad), throwsA(isA<ApiException>()), reason: bad);
    }
  });
}
