import 'dart:async';

import 'package:flowingpod/core/api/api_exception.dart';
import 'package:flowingpod/core/models/media_track.dart';
import 'package:flowingpod/core/models/song_lyric.dart';
import 'package:flowingpod/state/lyric_provider.dart';
import 'package:flowingpod/state/player_controller.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Lyrics of the playing track, synced to playback.
///
/// NetEase songs use their LRC lyrics; Bilibili entries use the video's
/// subtitles, with [subtitleLan] picking one of them when set.
///
/// Double-tapping a line seeks to it; tapping anywhere outside the lines exits
/// the view through [onExit].
class LyricView extends ConsumerWidget {
  const LyricView({
    super.key,
    required this.track,
    this.subtitleLan,
    required this.onExit,
  });

  final MediaTrack track;
  final String? subtitleLan;
  final VoidCallback onExit;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lyric = track.isNetease
        ? ref.watch(neteaseLyricProvider(track.songId))
        : ref.watch(
            biliSubtitleLyricProvider((
              bvid: track.bvid,
              cid: track.cid,
              lan: subtitleLan,
            )),
          );
    void retry() {
      if (track.isNetease) {
        ref.invalidate(neteaseLyricProvider(track.songId));
      } else {
        ref.invalidate(
          biliSubtitleTracksProvider((bvid: track.bvid, cid: track.cid)),
        );
        ref.invalidate(
          biliSubtitleLyricProvider((
            bvid: track.bvid,
            cid: track.cid,
            lan: subtitleLan,
          )),
        );
      }
    }

    final scheme = Theme.of(context).colorScheme;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onExit,
      child: lyric.when(
        loading: () => const Center(
          child: SizedBox(
            width: 24,
            height: 24,
            child: CircularProgressIndicator(strokeWidth: 2.5),
          ),
        ),
        error: (error, _) => Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                error is BiliApiException ? error.message : '歌词加载失败',
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyMedium
                    ?.copyWith(color: scheme.error),
              ),
              TextButton(
                onPressed: retry,
                child: const Text('重试'),
              ),
            ],
          ),
        ),
        data: (data) => data.isEmpty
            ? Center(
                child: Text(
                  '暂无歌词',
                  style: Theme.of(context).textTheme.bodyMedium
                      ?.copyWith(color: scheme.onSurfaceVariant),
                ),
              )
            : _SyncedLyrics(
                key: ValueKey('${track.id}:${subtitleLan ?? ''}'),
                lyric: data,
              ),
      ),
    );
  }
}

class _SyncedLyrics extends ConsumerStatefulWidget {
  const _SyncedLyrics({super.key, required this.lyric});

  final SongLyric lyric;

  @override
  ConsumerState<_SyncedLyrics> createState() => _SyncedLyricsState();
}

class _SyncedLyricsState extends ConsumerState<_SyncedLyrics> {
  static const _resumeDelay = Duration(seconds: 3);

  final ScrollController _scroll = ScrollController();
  List<GlobalKey> _keys = const [];
  int? _revealedIndex;
  int _activeIndex = -1;
  Timer? _resumeTimer;
  bool _followPaused = false;

  @override
  void dispose() {
    _resumeTimer?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  void _syncKeys() {
    final lines = widget.lyric.lines;
    if (_keys.length == lines.length) return;
    _keys = [for (var i = 0; i < lines.length; i++) GlobalKey()];
    _revealedIndex = null;
    _resumeTimer?.cancel();
    _resumeTimer = null;
    _followPaused = false;
  }

  void _reveal(int index) {
    if (!mounted || index < 0 || index >= _keys.length) return;
    final anchor = index > 0 ? index - 1 : index;
    final target = _keys[anchor].currentContext;
    if (target == null) return;
    Scrollable.ensureVisible(
      target,
      alignment: 0,
      duration: const Duration(milliseconds: 250),
      curve: Curves.easeOutCubic,
    );
  }

  /// Keeps the highlight in place while the user browses the lyrics, then
  /// scrolls back to it once they have stopped touching the list for a while.
  bool _onUserScroll(UserScrollNotification notification) {
    if (notification.depth != 0) return false;
    if (notification.direction == ScrollDirection.idle) {
      if (_followPaused) _scheduleResume();
    } else {
      _followPaused = true;
      _resumeTimer?.cancel();
      _resumeTimer = null;
    }
    return false;
  }

  void _scheduleResume() {
    _resumeTimer?.cancel();
    _resumeTimer = Timer(_resumeDelay, () {
      _resumeTimer = null;
      if (!mounted) return;
      _followPaused = false;
      _revealedIndex = _activeIndex;
      _reveal(_activeIndex);
    });
  }

  @override
  Widget build(BuildContext context) {
    _syncKeys();
    final lines = widget.lyric.lines;
    final activeIndex = ref.watch(
      playbackPositionProvider.select((position) {
        final value = position.value;
        return value == null ? -1 : widget.lyric.activeIndexAt(value);
      }),
    );
    _activeIndex = activeIndex;
    if (activeIndex != _revealedIndex) {
      _revealedIndex = activeIndex;
      if (!_followPaused) {
        WidgetsBinding.instance.addPostFrameCallback((_) => _reveal(activeIndex));
      }
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        return NotificationListener<UserScrollNotification>(
          onNotification: _onUserScroll,
          child: SingleChildScrollView(
            controller: _scroll,
            padding: EdgeInsets.fromLTRB(24, 0, 24, constraints.maxHeight),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var index = 0; index < lines.length; index++)
                  _LyricLineTile(
                    key: _keys[index],
                    line: lines[index],
                    active: index == activeIndex,
                    onDoubleTap: () => ref
                        .read(playerStateProvider.notifier)
                        .seek(lines[index].time),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _LyricLineTile extends StatelessWidget {
  const _LyricLineTile({
    super.key,
    required this.line,
    required this.active,
    required this.onDoubleTap,
  });

  final LyricLine line;
  final bool active;
  final VoidCallback onDoubleTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final textStyle = theme.textTheme.headlineSmall?.copyWith(
      fontSize: active ? 24 : 20,
      height: 1.4,
      color: active
          ? scheme.primary
          : scheme.onSurfaceVariant.withValues(alpha: 0.55),
      fontWeight: active ? FontWeight.w600 : FontWeight.normal,
    );
    final translationStyle = theme.textTheme.bodyLarge?.copyWith(
      fontSize: active ? 16 : 14,
      height: 1.4,
      color: active
          ? scheme.primary.withValues(alpha: 0.85)
          : scheme.onSurfaceVariant.withValues(alpha: 0.45),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Align(
        alignment: Alignment.centerLeft,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          // Absorbs single taps so they do not fall through to the exit handler.
          onTap: () {},
          onDoubleTap: onDoubleTap,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(line.text, textAlign: TextAlign.left, style: textStyle),
              if (line.translation != null)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    line.translation!,
                    textAlign: TextAlign.left,
                    style: translationStyle,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
