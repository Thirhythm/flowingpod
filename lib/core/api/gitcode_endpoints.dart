/// Endpoints of the public GitCode OpenAPI used to read release information.
///
/// The releases of FlowingPod live in the `Thirhythm/flowingpod` repository;
/// these calls are unauthenticated and only read public data.
abstract final class GitCodeEndpoints {
  static const String apiBase = 'https://api.gitcode.com/api/v5';

  static const String owner = 'Thirhythm';
  static const String repo = 'flowingpod';

  static const String releases = '/repos/$owner/$repo/releases';

  /// Browser page listing all releases, used when a release has no download.
  static const String releasesPage = 'https://gitcode.com/$owner/$repo/releases';
}
