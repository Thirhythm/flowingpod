import 'package:flowingpod/core/models/bili_subtitle.dart';
import 'package:flowingpod/core/models/song_lyric.dart';
import 'package:flowingpod/state/providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Timed lyrics of a NetEase song.
///
/// The repository keeps its own cache, so re-entering the lyrics view does not
/// hit the network again.
final neteaseLyricProvider = FutureProvider.family<SongLyric, int>(
  (ref, songId) => ref.watch(neteaseRepositoryProvider).fetchLyric(songId),
);

typedef BiliSubtitleKey = ({String bvid, int cid});

typedef BiliSubtitleLyricKey = ({String bvid, int cid, String? lan});

/// Subtitle tracks offered by one Bilibili video part.
final biliSubtitleTracksProvider =
    FutureProvider.family<List<BiliSubtitleTrack>, BiliSubtitleKey>(
      (ref, key) => ref
          .watch(videoRepositoryProvider)
          .fetchSubtitleTracks(bvid: key.bvid, cid: key.cid),
      isAutoDispose: true,
    );

/// Timed lyrics of a Bilibili video part, taken from one of its subtitles.
final biliSubtitleLyricProvider =
    FutureProvider.family<SongLyric, BiliSubtitleLyricKey>((ref, key) async {
      final repository = ref.watch(videoRepositoryProvider);
      final tracks = await ref.watch(
        biliSubtitleTracksProvider((bvid: key.bvid, cid: key.cid)).future,
      );
      final track = BiliSubtitleTrack.pick(tracks, lan: key.lan);
      if (track == null) return const SongLyric();
      return repository.fetchSubtitleDocument(cid: key.cid, track: track);
    }, isAutoDispose: true);
