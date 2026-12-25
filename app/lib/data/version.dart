/// The version of this build, set by the build scripts.
const appVersion = String.fromEnvironment('APP_VERSION', defaultValue: 'dev');

const repositoryUrl = 'https://github.com/bergercookie/share-gphotos-immich';

/// A version such as 1.2.3 or 1.2.3-nightly.202612250200.
class Version implements Comparable<Version> {
  Version(this.text, this.numbers, this.nightly);

  /// Accepts anything; an unreadable version, such as "dev", sorts first.
  factory Version.parse(String text) {
    final m = RegExp(r'^v?(\d+)\.(\d+)\.(\d+)(?:-nightly\.(\d+))?').firstMatch(text);
    if (m == null) return Version(text, const [-1, 0, 0], null);
    final build = m[4];
    return Version(text.startsWith('v') ? text.substring(1) : text, [
      for (var i = 1; i <= 3; i++) int.parse(m[i]!),
    ], build == null ? null : int.parse(build));
  }

  final String text;
  final List<int> numbers;
  final int? nightly;

  bool get isNightly => nightly != null;
  bool get isRelease => numbers.first >= 0;

  @override
  int compareTo(Version other) {
    for (var i = 0; i < 3; i++) {
      final c = numbers[i].compareTo(other.numbers[i]);
      if (c != 0) return c;
    }
    // A nightly comes before the release it leads up to.
    if (nightly == null || other.nightly == null) {
      return (nightly == null ? 1 : 0) - (other.nightly == null ? 1 : 0);
    }
    return nightly!.compareTo(other.nightly!);
  }

  @override
  String toString() => text;
}
