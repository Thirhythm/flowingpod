import 'package:dio/dio.dart';
import 'package:flowingpod/core/api/api_exception.dart';
import 'package:flowingpod/core/api/gitcode_endpoints.dart';
import 'package:flowingpod/core/models/app_update.dart';
import 'package:flowingpod/core/models/json_utils.dart';
import 'package:flowingpod/core/utils/version_utils.dart';

/// Reads the release feed of the project's GitCode repository.
class UpdateRepository {
  UpdateRepository({Dio? dio})
    : _dio =
          dio ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 15),
              receiveTimeout: const Duration(seconds: 20),
              responseType: ResponseType.json,
            ),
          );

  final Dio _dio;

  /// Returns the newest published release whose version is newer than
  /// [currentVersion], or `null` when the app is up to date.
  ///
  /// Throws a [BiliApiException] with a user facing message on transport or
  /// response errors.
  Future<AppUpdate?> checkForUpdate({required String currentVersion}) async {
    final releases = await _fetchReleases();
    AppUpdate? newest;
    for (final release in releases) {
      final update = AppUpdate.fromRelease(release);
      if (update == null) continue;
      if (!isNewerVersion(update.version, currentVersion)) continue;
      if (newest == null ||
          compareVersions(update.version, newest.version) > 0) {
        newest = update;
      }
    }
    return newest;
  }

  Future<List<Map<String, dynamic>>> _fetchReleases() async {
    try {
      final response = await _dio.get<dynamic>(
        '${GitCodeEndpoints.apiBase}${GitCodeEndpoints.releases}',
        queryParameters: const {'direction': 'desc', 'per_page': 100},
      );
      final data = response.data;
      if (data is List) return JsonUtils.list(data);
      throw const BiliApiException(code: -1, message: '更新服务返回了异常数据');
    } on DioException catch (error) {
      throw BiliApiException(
        code: -1,
        message: _transportMessage(error),
        path: GitCodeEndpoints.releases,
      );
    }
  }

  String _transportMessage(DioException error) {
    switch (error.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
        return '网络连接超时，请稍后重试';
      case DioExceptionType.connectionError:
        return '网络连接失败，请检查网络后重试';
      default:
        return '检查更新失败，请稍后重试';
    }
  }
}
