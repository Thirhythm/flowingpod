import 'package:flowingpod/core/api/gitcode_endpoints.dart';
import 'package:flowingpod/core/models/json_utils.dart';

/// A published release that is newer than the running build.
class AppUpdate {
  const AppUpdate({
    required this.version,
    required this.notes,
    required this.downloadUrl,
    required this.pageUrl,
  });

  /// Version carried by the release tag, e.g. `1.5.0`.
  final String version;

  /// Release notes the author wrote for this version, may be empty.
  final String notes;

  /// Direct link to the attached APK, when the release ships one.
  final String? downloadUrl;

  /// Human facing release list, used when no APK is attached.
  final String pageUrl;

  /// Link the update prompt should open: the direct APK download when present,
  /// otherwise the release page.
  Uri get actionUri => Uri.parse(downloadUrl ?? pageUrl);

  /// Builds an update from one GitCode release object, or returns `null` for
  /// pre-releases, drafts and malformed entries.
  static AppUpdate? fromRelease(Map<String, dynamic> release) {
    if (JsonUtils.boolean(release['prerelease']) ||
        JsonUtils.string(release['release_status']) == 'pre') {
      return null;
    }

    final tag = JsonUtils.nullableString(release['tag_name'])?.trim();
    if (tag == null || tag.isEmpty) return null;

    String? downloadUrl;
    for (final asset in JsonUtils.list(release['assets'])) {
      final name = JsonUtils.string(asset['name']).toLowerCase();
      final url = JsonUtils.nullableString(asset['browser_download_url']);
      if (url != null && name.endsWith('.apk')) {
        downloadUrl = url;
        break;
      }
    }

    return AppUpdate(
      version: tag,
      notes: JsonUtils.string(release['body']).trim(),
      downloadUrl: downloadUrl,
      pageUrl: GitCodeEndpoints.releasesPage,
    );
  }
}
