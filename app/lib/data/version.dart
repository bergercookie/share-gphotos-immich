/// The version of this build, set by the build scripts.
const appVersion = String.fromEnvironment('APP_VERSION', defaultValue: 'dev');

/// A version such as 1.2.3.
class Version implements Comparable<Version> {
  Version(this.text, this.numbers);

  /// Accepts anything; an unreadable version, such as "dev", sorts first.
  factory Version.parse(String text) {
    final m = RegExp(r'^v?(\d+)\.(\d+)\.(\d+)$').firstMatch(text);
    if (m == null) return Version(text, const [-1, 0, 0]);
    return Version(text.startsWith('v') ? text.substring(1) : text, [for (var i = 1; i <= 3; i++) int.parse(m[i]!)]);
  }

  final String text;
  final List<int> numbers;

  bool get isRelease => numbers.first >= 0;

  @override
  int compareTo(Version other) {
    for (var i = 0; i < 3; i++) {
      final c = numbers[i].compareTo(other.numbers[i]);
      if (c != 0) return c;
    }
    return 0;
  }

  @override
  String toString() => text;
}
