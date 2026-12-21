import 'package:flowingpod/core/utils/secure_url.dart';

import 'json_utils.dart';

/// One subtitle track offered by a Bilibili video.
class BiliSubtitleTrack {
  const BiliSubtitleTrack({
    required this.lan,
    required this.lanDoc,
    required this.url,
  });

  final String lan;
  final String lanDoc;
  final String url;

  factory BiliSubtitleTrack.fromJson(Map<String, dynamic> json) {
    final lan = JsonUtils.string(json['lan']);
    final lanDoc = JsonUtils.string(json['lan_doc']);
    return BiliSubtitleTrack(
      lan: lan,
      lanDoc: lanDoc.isNotEmpty ? lanDoc : (lan.isNotEmpty ? lan : '字幕'),
      url: SecureUrl.ensureHttps(JsonUtils.string(json['subtitle_url'])) ?? '',
    );
  }

  bool get isUsable => url.isNotEmpty;

  /// Picks [lan] when present, otherwise Chinese, otherwise the first track.
  static BiliSubtitleTrack? pick(
    List<BiliSubtitleTrack> tracks, {
    String? lan,
  }) {
    if (tracks.isEmpty) return null;
    if (lan != null) {
      for (final track in tracks) {
        if (track.lan == lan) return track;
      }
    }
    for (final track in tracks) {
      if (track.lan.toLowerCase().startsWith('zh')) return track;
    }
    return tracks.first;
  }
}
