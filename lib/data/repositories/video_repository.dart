import 'package:flowingpod/core/api/api_exception.dart';
import 'package:flowingpod/core/api/bili_client.dart';
import 'package:flowingpod/core/api/bili_endpoints.dart';
import 'package:flowingpod/core/models/audio_stream.dart';
import 'package:flowingpod/core/models/bili_subtitle.dart';
import 'package:flowingpod/core/models/json_utils.dart';
import 'package:flowingpod/core/models/song_lyric.dart';
import 'package:flowingpod/core/models/video_detail.dart';

/// Reads video metadata and resolves audio-only play URLs.
class VideoRepository {
  VideoRepository(this._client);

  final BiliClient _client;

  /// `fnval` requesting DASH plus Dolby and Hi-Res audio when available.
  static const int _dashFnval = 4048;

  /// Parsed subtitle documents, keyed by part, language and login state.
  final Map<String, SongLyric> _subtitleLyricCache = {};

  /// Loads the full metadata (including every part) of a video.
  Future<VideoDetail> fetchDetail({String? bvid, int? aid}) async {
    final response = await _client.getJson(
      BiliEndpoints.videoView,
      query: {
        if (bvid != null && bvid.isNotEmpty) 'bvid': bvid,
        if (aid != null && aid > 0) 'aid': aid,
      },
    );
    final detail = VideoDetail.fromJson(JsonUtils.map(response['data']));
    if (detail.bvid.isEmpty || detail.parts.isEmpty) {
      throw const BiliApiException(
        code: -404,
        message: '视频不存在或已被删除',
        path: BiliEndpoints.videoView,
      );
    }
    return detail;
  }

  /// Resolves the audio streams of a single video part.
  Future<PlaybackSource> fetchPlaybackSource({
    required String bvid,
    required int cid,
  }) async {
    if (bvid.isEmpty || cid <= 0) {
      throw const BiliApiException(code: -400, message: '无效的视频标识');
    }
    final response = await _client.getJson(
      BiliEndpoints.videoPlayUrl,
      signed: true,
      query: {
        'bvid': bvid,
        'cid': cid,
        'qn': 80,
        'fnval': _dashFnval,
        'fnver': 0,
        'fourk': 1,
        'platform': 'pc',
        'high_quality': 1,
        'try_look': 1,
        'otype': 'json',
      },
    );
    final source = PlaybackSource.fromPlayUrl(JsonUtils.map(response['data']));
    if (source.isEmpty) {
      throw const BiliApiException(
        code: -1,
        message: '无法获取音频流，该视频可能没有音轨或需要登录',
        path: BiliEndpoints.videoPlayUrl,
      );
    }
    return source;
  }

  /// Lists the subtitle tracks available for one video part.
  ///
  /// Not cached here: subtitle URLs carry a short-lived `auth_key`, and the
  /// lyrics view already keeps the provider alive while it is open.
  Future<List<BiliSubtitleTrack>> fetchSubtitleTracks({
    required String bvid,
    required int cid,
  }) async {
    if (bvid.isEmpty || cid <= 0) return const [];
    final response = await _client.getJson(
      BiliEndpoints.playerV2,
      signed: true,
      query: {'bvid': bvid, 'cid': cid},
    );
    final subtitle = JsonUtils.map(JsonUtils.map(response['data'])['subtitle']);
    final seen = <String>{};
    final tracks = <BiliSubtitleTrack>[];
    for (final item in JsonUtils.list(subtitle['subtitles'])) {
      final track = BiliSubtitleTrack.fromJson(item);
      if (!track.isUsable) continue;
      if (track.lan.isNotEmpty && !seen.add(track.lan)) continue;
      tracks.add(track);
    }
    return tracks;
  }

  /// Loads the document of [track] as timed lyrics.
  Future<SongLyric> fetchSubtitleDocument({
    required int cid,
    required BiliSubtitleTrack track,
  }) async {
    final cacheKey = '$cid:${track.lan}:${_client.isLoggedIn}';
    final cached = _subtitleLyricCache[cacheKey];
    if (cached != null) return cached;

    final json = await _client.getJsonFromUrl(track.url);
    final lyric = SongLyric.fromBiliSubtitle(json);
    _subtitleLyricCache[cacheKey] = lyric;
    return lyric;
  }
}
