import 'dart:math' as math;

import 'package:flowingpod/core/models/media_track.dart';
import 'package:flowingpod/core/models/playlist_ref.dart';
import 'package:flowingpod/core/models/recent_playlist.dart';
import 'package:flowingpod/features/library/playlist_detail_page.dart';
import 'package:flowingpod/features/login/netease_login_page.dart';
import 'package:flowingpod/features/player/player_navigation.dart';
import 'package:flowingpod/features/search/search_page.dart';
import 'package:flowingpod/state/auth_controller.dart';
import 'package:flowingpod/state/local_history_controller.dart';
import 'package:flowingpod/state/local_recent_playlists_controller.dart';
import 'package:flowingpod/state/netease_auth_controller.dart';
import 'package:flowingpod/state/personal_fm_controller.dart';
import 'package:flowingpod/state/player_controller.dart';
import 'package:flowingpod/widgets/cover_image.dart';
import 'package:flowingpod/widgets/section_header.dart';
import 'package:flowingpod/widgets/track_action_menu.dart';
import 'package:flowingpod/widgets/track_tile.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Landing page: the search entry, the 网易云私人漫游 entry, the playlists
/// played recently plus the nine most recently played tracks, three per page.
class HomePage extends ConsumerWidget {
  const HomePage({super.key});

  void _openSearch(BuildContext context) {
    FocusScope.of(context).unfocus();
    Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => const SearchPage()));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: Column(
          children: [
            _SearchEntry(onTap: () => _openSearch(context)),
            Expanded(
              child: RefreshIndicator(
                onRefresh: () =>
                    ref.read(authControllerProvider.notifier).refresh(),
                child: ListView(
                  physics: const AlwaysScrollableScrollPhysics(),
                  padding: const EdgeInsets.only(bottom: 24),
                  children: const [
                    _NeteasePersonalFmCard(),
                    _RecentPlaylists(),
                    _RecentPlays(),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Capsule-shaped entry at the top of the home page that opens 搜索.
class _SearchEntry extends StatelessWidget {
  const _SearchEntry({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Semantics(
        button: true,
        label: '搜索',
        child: Material(
          color: scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(24),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            child: ExcludeSemantics(
              child: SizedBox(
                height: 44,
                child: Row(
                  children: [
                    const SizedBox(width: 16),
                    Icon(
                      Icons.search_rounded,
                      size: 22,
                      color: scheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        '搜索......',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyLarge?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Large entry to 网易云私人漫游 at the very top of the home page.
///
/// Tapping it starts a radio session while signed in to NetEase; while signed
/// out it leads to the NetEase login page instead. The radio keeps fetching
/// further batches as it plays, so the queue never loops back to the songs
/// that already played.
class _NeteasePersonalFmCard extends ConsumerWidget {
  const _NeteasePersonalFmCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = Theme.of(context).colorScheme;
    final gradient = LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [
        scheme.primary,
        Color.lerp(scheme.primary, scheme.onPrimary, 0.06)!,
        Color.lerp(scheme.primary, scheme.onPrimary, 0.12)!,
      ],
    );
    final foreground = scheme.onPrimary;
    final initialized = ref.watch(
      neteaseAuthProvider.select((state) => state.initialized),
    );
    final fm = ref.watch(personalFmProvider);
    final busy = fm.starting;
    final enabled = initialized && !busy;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      child: Semantics(
        button: true,
        enabled: enabled,
        label: '私人漫游',
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(24),
          clipBehavior: Clip.antiAlias,
          child: Ink(
            decoration: BoxDecoration(gradient: gradient),
            child: InkWell(
              onTap: enabled ? () => _open(context, ref) : null,
              child: Stack(
                children: [
                  Positioned(
                    top: -48,
                    right: -34,
                    child: _Glow(size: 176, color: foreground),
                  ),
                  Positioned(
                    bottom: -70,
                    right: 68,
                    child: _Glow(size: 132, color: foreground),
                  ),
                  Positioned(
                    right: 6,
                    bottom: 0,
                    child: IgnorePointer(
                      child: Icon(
                        Icons.headphones_rounded,
                        size: 88,
                        color: foreground.withValues(alpha: 0.15),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '私人漫游',
                          style: TextStyle(
                            color: foreground,
                            fontSize: 24,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0.2,
                            height: 1.15,
                          ),
                        ),
                        const SizedBox(height: 66),
                        DecoratedBox(
                          decoration: BoxDecoration(
                            color: foreground,
                            shape: BoxShape.circle,
                          ),
                          child: Padding(
                            padding: const EdgeInsets.all(8),
                            child: busy
                                ? SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: scheme.primary,
                                    ),
                                  )
                                : Icon(
                                    Icons.play_arrow_rounded,
                                    size: 18,
                                    color: scheme.primary,
                                  ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _open(BuildContext context, WidgetRef ref) async {
    final auth = ref.read(neteaseAuthProvider);
    if (!auth.initialized) return;
    if (!auth.isLoggedIn) {
      ref.read(neteaseSmsProvider.notifier).reset();
      await Navigator.of(
        context,
      ).push(MaterialPageRoute<void>(builder: (_) => const NeteaseLoginPage()));
      return;
    }
    final started = await ref.read(personalFmProvider.notifier).start();
    if (!context.mounted) return;
    if (!started) {
      final error = ref.read(personalFmProvider).error;
      if (error != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(error), duration: const Duration(seconds: 3)),
        );
      }
      return;
    }
    await openPlayerIfEnabled(context, ref);
  }
}

class _Glow extends StatelessWidget {
  const _Glow({required this.size, required this.color});

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      color: color.withValues(alpha: 0.07),
    ),
  );
}

/// Playlists played recently, shown as large cover shortcuts under 最近歌单.
/// The whole section stays hidden until one has been played from.
class _RecentPlaylists extends ConsumerWidget {
  const _RecentPlaylists();

  /// Home only ever surfaces a short teaser across all sources.
  static const int limit = 6;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final playlists = ref.watch(localRecentPlaylistsProvider);
    if (playlists.isEmpty) return const SizedBox.shrink();
    final recent = playlists.take(limit).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SectionHeader(title: '最近歌单'),
        SizedBox(
          height: 168,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            itemCount: recent.length,
            separatorBuilder: (_, _) => const SizedBox(width: 12),
            itemBuilder: (context, index) =>
                _RecentPlaylistCard(playlist: recent[index]),
          ),
        ),
      ],
    );
  }
}

class _RecentPlaylistCard extends ConsumerWidget {
  const _RecentPlaylistCard({required this.playlist});

  static const double coverWidth = 160;
  static const double coverHeight = 100;

  final RecentPlaylist playlist;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final count = ref.watch(recentPlaylistCountProvider(playlist));
    final countLabel = playlist.source == PlaylistSource.bilibili
        ? '$count 个内容'
        : '$count 首';
    return SizedBox(
      width: coverWidth,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => PlaylistDetailPage(playlist: playlist.toRef()),
          ),
        ),
        onLongPress: () => _confirmRemove(context, ref),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            CoverImage(
              url: playlist.cover,
              width: coverWidth,
              height: coverHeight,
              radius: 12,
            ),
            const SizedBox(height: 6),
            Text(
              playlist.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(height: 2),
            Text(
              countLabel,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Asks before dropping the shortcut; the playlist itself stays untouched.
  Future<void> _confirmRemove(BuildContext context, WidgetRef ref) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('移除记录'),
        content: Text('确定将「${playlist.title}」从最近播放中移除吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('移除'),
          ),
        ],
      ),
    );
    if (confirmed ?? false) {
      await ref.read(localRecentPlaylistsProvider.notifier).remove(playlist);
    }
  }
}

class _RecentPlays extends ConsumerWidget {
  const _RecentPlays();

  /// Three pages of three rows; the full list lives in 媒体库.
  static const int pageSize = 3;
  static const int pages = 3;
  static const int limit = pageSize * pages;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final history = ref.watch(localHistoryProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SectionHeader(title: '最近播放'),
        if (history.isEmpty)
          const _EmptyHint('没有播放记录')
        else
          _RecentPlaysPager(tracks: history.take(limit).toList()),
      ],
    );
  }
}

/// Horizontally paged list of recently played tracks, three per page.
///
/// A page is narrower than the screen and anchored to the left edge, so the
/// next page peeks in from the right only — never from the left — hinting that
/// the section can be swiped. Rows are compact: a 56dp cover centred in a 68dp
/// row with a single-line title.
class _RecentPlaysPager extends StatefulWidget {
  const _RecentPlaysPager({required this.tracks});

  final List<MediaTrack> tracks;

  @override
  State<_RecentPlaysPager> createState() => _RecentPlaysPagerState();
}

class _RecentPlaysPagerState extends State<_RecentPlaysPager> {
  /// Fraction of the viewport a page occupies; the remaining strip on the
  /// right reveals the next page.
  static const double _viewportFraction = 0.92;

  /// Height of one compact row at the default text scale.
  static const double _minRowHeight = 68;

  final PageController _controller = PageController(
    viewportFraction: _viewportFraction,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final tracks = widget.tracks;
    final pageCount = (tracks.length / _RecentPlays.pageSize).ceil();
    final rowHeight = _rowHeight(context);
    return SizedBox(
      height: rowHeight * _RecentPlays.pageSize,
      child: LayoutBuilder(
        builder: (context, constraints) {
          // `PageView` centres each page when it is narrower than the viewport,
          // which would let the previous page show on the left too. Shifting
          // every page by that centring inset anchors it to the left edge,
          // leaving the whole leftover strip on the right for the next page.
          final inset = constraints.maxWidth * (1 - _viewportFraction) / 2;
          final shift = Directionality.of(context) == TextDirection.rtl
              ? inset
              : -inset;
          return PageView.builder(
            controller: _controller,
            itemCount: pageCount,
            itemBuilder: (context, page) {
              final start = page * _RecentPlays.pageSize;
              final end = math.min(
                start + _RecentPlays.pageSize,
                tracks.length,
              );
              return Transform.translate(
                offset: Offset(shift, 0),
                // Tell the tiles the same height they are given, otherwise
                // `ListTile` lays its content out for its default 72dp two-line
                // height and the 68dp slot clips it unevenly. Drop the theme's
                // vertical tile padding for the same reason: it would shave
                // the content box unevenly against the fixed slot.
                child: ListTileTheme.merge(
                  minTileHeight: rowHeight,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Column(
                    children: [
                      for (var i = start; i < end; i++)
                        SizedBox(
                          height: rowHeight,
                          child: _RecentTrackTile(track: tracks[i]),
                        ),
                    ],
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }

  /// Height of one row at the current text scale: the compact 68dp row, or
  /// taller when a large text scale needs more room for the single-line title
  /// and subtitle.
  double _rowHeight(BuildContext context) {
    final theme = Theme.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);

    double lineHeight(TextStyle? style, String sample) {
      final painter = TextPainter(
        text: TextSpan(text: sample, style: style),
        maxLines: 1,
        textDirection: direction,
        textScaler: scaler,
      )..layout();
      final height = painter.height;
      painter.dispose();
      return height;
    }

    final titleHeight = lineHeight(theme.textTheme.bodyLarge, '标题');
    final subtitleHeight = lineHeight(theme.textTheme.bodyMedium, '歌手 · 03:00');
    // ListTile keeps 8dp above and below its text when it outgrows the
    // default height.
    final compact = titleHeight + subtitleHeight + 16;
    return math.max(_minRowHeight, compact) +
        theme.visualDensity.baseSizeAdjustment.dy;
  }
}

class _RecentTrackTile extends ConsumerWidget {
  const _RecentTrackTile({required this.track});

  /// Compact cover that leaves 6dp above and below inside a 68dp row.
  static const double _coverSize = 56;
  static const double _coverRadius = 4;

  final MediaTrack track;

  @override
  Widget build(BuildContext context, WidgetRef ref) => TrackTile(
    track: track,
    maxLines: 1,
    leading: CoverImage(
      url: track.cover,
      size: _coverSize,
      radius: _coverRadius,
    ),
    onTap: () async {
      await ref.read(playerStateProvider.notifier).playTrack(track);
      if (!context.mounted) return;
      await openPlayerIfEnabled(context, ref);
    },
    onLongPress: () => showTrackActions(
      context,
      ref,
      track: track,
      deleteLabel: '删除',
      onDelete: () => _confirmRemove(context, ref, track),
    ),
  );

  /// Asks before dropping a single entry from 最近播放.
  Future<void> _confirmRemove(
    BuildContext context,
    WidgetRef ref,
    MediaTrack track,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除记录'),
        content: Text('确定删除「${track.displayTitle}」的播放记录吗？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed ?? false) {
      await ref.read(localHistoryProvider.notifier).remove(track);
    }
  }
}

class _EmptyHint extends StatelessWidget {
  const _EmptyHint(this.message);

  final String message;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 18),
    child: Text(
      message,
      style: Theme.of(context).textTheme.bodyMedium
          ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
    ),
  );
}
