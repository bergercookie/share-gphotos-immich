import 'package:http/http.dart' as http;

import 'failure.dart';
import 'version.dart';

const repository = 'bergercookie/share-gphotos-immich';
const repositoryUrl = 'https://github.com/$repository';

class Release {
  const Release(this.version, this.url);

  final Version version;
  final String url;
}

/// Asks GitHub for the newest version. There is none before the first release.
Future<Release?> fetchLatest(http.Client client) async {
  final request = http.Request('GET', Uri.https('api.github.com', '/repos/$repository/releases/latest'))
    ..headers.addAll({'Accept': 'application/vnd.github+json', 'User-Agent': 'share-gphotos-immich'});
  try {
    final r = await readJson<Map<String, dynamic>>(await send(client, 'GitHub', request), 'GitHub');
    return Release(Version.parse(r['tag_name'] as String), r['html_url'] as String);
  } on Failure catch (e) {
    if (e.kind == FailureKind.missing) return null;
    rethrow;
  }
}

/// Decides what to say after comparing this build with the published one.
({String text, String? url}) updateMessage(String current, Release? latest) {
  final mine = Version.parse(current);
  if (!mine.isRelease) return (text: 'This is a development build, so it cannot be compared.', url: null);
  if (latest == null) return (text: 'No version has been published yet.', url: null);
  if (latest.version.compareTo(mine) > 0) {
    return (text: 'Version ${latest.version} is available. You have $mine.', url: latest.url);
  }
  return (text: 'You have the latest version.', url: null);
}
