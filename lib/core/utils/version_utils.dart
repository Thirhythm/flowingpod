/// Compares dotted version strings such as `1.4.0` and `1.5.0`, ignoring any
/// leading `v` and any pre-release suffix after `-`/`+`.
///
/// Returns a negative number when [a] is older than [b], zero when equal, and
/// a positive number when [a] is newer. Missing segments count as `0`, so
/// `1.4` and `1.4.0` compare equal.
int compareVersions(String a, String b) {
  final left = _segments(a);
  final right = _segments(b);
  final length = left.length > right.length ? left.length : right.length;
  for (var i = 0; i < length; i++) {
    final x = i < left.length ? left[i] : 0;
    final y = i < right.length ? right[i] : 0;
    if (x != y) return x.compareTo(y);
  }
  return 0;
}

/// Whether [candidate] is a strictly newer version than [current].
bool isNewerVersion(String candidate, String current) =>
    compareVersions(candidate, current) > 0;

List<int> _segments(String version) {
  var core = version.trim();
  if (core.startsWith('v') || core.startsWith('V')) core = core.substring(1);
  core = core.split(RegExp(r'[-+]')).first;
  return [
    for (final part in core.split('.')) int.tryParse(part.trim()) ?? 0,
  ];
}
