import 'package:flowingpod/core/models/app_update.dart';
import 'package:flowingpod/core/utils/version_utils.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('compareVersions', () {
    test('orders numeric segments', () {
      expect(compareVersions('1.2.0', '1.1.9'), greaterThan(0));
      expect(compareVersions('1.1.9', '1.2.0'), lessThan(0));
      expect(compareVersions('1.4.0', '1.4.0'), 0);
    });

    test('treats missing segments as zero', () {
      expect(compareVersions('1.4', '1.4.0'), 0);
      expect(compareVersions('1.5', '1.4.9'), greaterThan(0));
    });

    test('ignores a leading v and pre-release suffix', () {
      expect(compareVersions('v1.5.0', '1.4.0'), greaterThan(0));
      expect(compareVersions('1.5.0-beta.1', '1.5.0'), 0);
    });
  });

  group('isNewerVersion', () {
    test('only newer versions count', () {
      expect(isNewerVersion('1.5.0', '1.4.0'), isTrue);
      expect(isNewerVersion('1.4.0', '1.4.0'), isFalse);
      expect(isNewerVersion('1.3.0', '1.4.0'), isFalse);
    });
  });

  group('AppUpdate.fromRelease', () {
    test('skips pre-releases', () {
      expect(
        AppUpdate.fromRelease(const {
          'tag_name': '1.5.0',
          'prerelease': true,
          'assets': <Object>[],
        }),
        isNull,
      );
      expect(
        AppUpdate.fromRelease(const {
          'tag_name': '1.5.0',
          'prerelease': false,
          'release_status': 'pre',
          'assets': <Object>[],
        }),
        isNull,
      );
    });

    test('picks the first apk asset as the download link', () {
      final update = AppUpdate.fromRelease(const {
        'tag_name': '1.5.0',
        'prerelease': false,
        'body': '更新说明',
        'assets': [
          {'name': 'source.zip', 'browser_download_url': 'https://x/1.5.0.zip'},
          {
            'name': 'app-release.apk',
            'browser_download_url': 'https://x/app-release.apk',
          },
        ],
      });

      expect(update, isNotNull);
      expect(update!.version, '1.5.0');
      expect(update.notes, '更新说明');
      expect(update.downloadUrl, 'https://x/app-release.apk');
      expect(update.actionUri.toString(), 'https://x/app-release.apk');
    });

    test('falls back to the release page when no apk is attached', () {
      final update = AppUpdate.fromRelease(const {
        'tag_name': '1.5.0',
        'prerelease': false,
        'assets': <Object>[],
      });

      expect(update, isNotNull);
      expect(update!.downloadUrl, isNull);
      expect(update.actionUri.toString(), contains('releases'));
    });
  });
}
