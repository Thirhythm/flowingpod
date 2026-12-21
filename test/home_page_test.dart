import 'package:flowingpod/core/models/fav_folder.dart';
import 'package:flowingpod/core/models/local_playlist.dart';
import 'package:flowingpod/core/models/media_track.dart';
import 'package:flowingpod/core/models/paged_result.dart';
import 'package:flowingpod/core/models/player_state.dart';
import 'package:flowingpod/core/models/playlist_ref.dart';
import 'package:flowingpod/core/models/recent_playlist.dart';
import 'package:flowingpod/data/repositories/local_history_repository.dart';
import 'package:flowingpod/data/repositories/local_playlist_repository.dart';
import 'package:flowingpod/data/repositories/local_recent_playlists_repository.dart';
import 'package:flowingpod/features/home/home_page.dart';
import 'package:flowingpod/features/library/playlist_detail_page.dart';
import 'package:flowingpod/features/search/search_page.dart';
import 'package:flowingpod/state/auth_controller.dart';
import 'package:flowingpod/state/library_controllers.dart';
import 'package:flowingpod/state/netease_auth_controller.dart';
import 'package:flowingpod/state/player_controller.dart';
import 'package:flowingpod/state/providers.dart';
import 'package:flowingpod/theme/app_theme.dart';
import 'package:flowingpod/widgets/cover_image.dart';
import 'package:flowingpod/widgets/track_tile.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Signed-out session: the home page still shows what played in this app.
class _SignedOutAuth extends AuthController {
  @override
  AuthState build() => const AuthState(initialized: true);
}

/// Signed-out NetEase session, so the personal FM card needs no API access.
class _SignedOutNeteaseAuth extends NeteaseAuthController {
  @override
  NeteaseAuthState build() => const NeteaseAuthState(initialized: true);
}

/// An idle queue, so the mini player on the pushed folder page stays quiet and
/// playback requests never reach the audio service.
class _IdlePlayer extends PlayerController {
  @override
  PlayerState build() => const PlayerState();

  @override
  Future<void> playTracks(
    List<MediaTrack> tracks, {
    int startIndex = 0,
  }) async {}
}

const _played = MediaTrack(
  bvid: 'BV2',
  aid: 22,
  cid: 202,
  title: '本机播放过的歌曲',
  artist: 'UP主',
  cover: '',
);

const _folderTrack = MediaTrack(
  bvid: 'BV3',
  aid: 33,
  cid: 0,
  title: '收藏夹里的歌曲',
  artist: 'UP主',
  cover: '',
);

const _folder = RecentPlaylist(
  source: PlaylistSource.bilibili,
  id: '7',
  title: '深夜电台',
  cover: '',
  count: 3,
);

/// Serves [_folderTrack] for the folder, so its page loads without a client.
class _FakeFavMedia extends FavMediaController {
  _FakeFavMedia(super.mediaId);

  @override
  Future<PagedResult<MediaTrack>> build() async =>
      const PagedResult(items: [_folderTrack], page: 1, hasMore: false);
}

/// Serves a folder whose total has moved on since it was recorded.
class _FakeFolders extends FavFoldersController {
  @override
  Future<List<FavFolder>> build() async => const [
    FavFolder(id: 7, title: '深夜电台', mediaCount: 5),
  ];
}

Future<SharedPreferences> _seedPrefs({bool withFolder = true}) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  await LocalHistoryRepository(prefs).record(_played);
  if (withFolder) {
    await LocalRecentPlaylistsRepository(prefs).record(_folder);
  }
  return prefs;
}

Widget _wrap(SharedPreferences prefs, {Widget home = const HomePage()}) =>
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        authControllerProvider.overrideWith(_SignedOutAuth.new),
        neteaseAuthProvider.overrideWith(_SignedOutNeteaseAuth.new),
        playerStateProvider.overrideWith(_IdlePlayer.new),
        favMediaProvider(_folder.toRef().numericId)
            .overrideWith(() => _FakeFavMedia(_folder.toRef().numericId)),
      ],
      child: MaterialApp(theme: AppTheme.light(), home: home),
    );

/// Seeds [count] play records, newest first being 最近歌曲[count - 1].
Future<SharedPreferences> _seedHistory(int count) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final history = LocalHistoryRepository(prefs);
  for (var i = 0; i < count; i++) {
    await history.record(
      MediaTrack(
        bvid: 'BV$i',
        aid: i,
        cid: i + 100,
        title: '最近歌曲$i',
        artist: 'UP主',
        cover: '',
      ),
    );
  }
  return prefs;
}

/// Whether the track labelled [title] has its centre inside the pager.
bool _inPager(WidgetTester tester, String title) {
  final finder = find.text(title, skipOffstage: false);
  if (finder.evaluate().isEmpty) return false;
  final rect = tester.getRect(finder.first);
  final viewport = tester.getRect(find.byType(PageView));
  return rect.center.dx >= viewport.left && rect.center.dx <= viewport.right;
}

/// Asserts the pager currently shows the tracks with [indices] as its page,
/// with none of the remaining tracks from [total] visible.
void _expectPage(WidgetTester tester, List<int> indices, {required int total}) {
  for (var i = 0; i < total; i++) {
    expect(
      _inPager(tester, '最近歌曲$i'),
      indices.contains(i),
      reason: '最近歌曲$i visibility',
    );
  }
}

Finder _horizontalStrips() => find.byWidgetPredicate(
  (widget) => widget is ListView && widget.scrollDirection == Axis.horizontal,
);

void main() {
  testWidgets('recently played folders sit above the recently played tracks', (
    tester,
  ) async {
    final prefs = await _seedPrefs();
    await tester.pumpWidget(_wrap(prefs));
    await tester.pumpAndSettle();

    expect(find.text(_folder.title), findsOneWidget);
    expect(find.text('3 个内容'), findsOneWidget);
    expect(find.text(_played.title), findsOneWidget);

    // Covers are laid out horizontally under the 最近歌单 title …
    expect(_horizontalStrips(), findsOneWidget);
    expect(find.text('最近歌单'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('最近歌单')).dy,
      lessThan(tester.getTopLeft(find.text(_folder.title)).dy),
    );
    // … and above the 最近播放 section.
    expect(
      tester.getTopLeft(find.text(_folder.title)).dy,
      lessThan(tester.getTopLeft(find.text('最近播放')).dy),
    );
    expect(
      tester.getTopLeft(find.text('最近播放')).dy,
      lessThan(tester.getTopLeft(find.text(_played.title)).dy),
    );
  });

  testWidgets('the home page has no app bar and keeps both section titles', (
    tester,
  ) async {
    final prefs = await _seedPrefs();
    await tester.pumpWidget(_wrap(prefs));
    await tester.pumpAndSettle();

    expect(find.byType(AppBar), findsNothing);
    expect(find.text('搜索......'), findsOneWidget);
    expect(find.text('最近歌单'), findsOneWidget);
    expect(find.text('最近播放'), findsOneWidget);
  });

  testWidgets('the folder strip is hidden until one has been played from', (
    tester,
  ) async {
    final prefs = await _seedPrefs(withFolder: false);
    await tester.pumpWidget(_wrap(prefs));
    await tester.pumpAndSettle();

    expect(_horizontalStrips(), findsNothing);
    expect(find.text('最近歌单'), findsNothing);
    expect(find.text('最近播放'), findsOneWidget);
    expect(find.text(_played.title), findsOneWidget);
  });

  testWidgets('recent tracks page three at a time across three pages', (
    tester,
  ) async {
    final prefs = await _seedHistory(10);
    await tester.pumpWidget(_wrap(prefs));
    await tester.pumpAndSettle();

    // Newest first: the first page shows the three latest tracks.
    _expectPage(tester, [9, 8, 7], total: 10);

    final pager = find.byType(PageView);
    expect(pager, findsOneWidget);
    final pageController = tester.widget<PageView>(pager).controller!;
    expect(pageController.page, 0);

    await tester.drag(pager, const Offset(-400, 0));
    await tester.pumpAndSettle();
    expect(pageController.page, 1);
    _expectPage(tester, [6, 5, 4], total: 10);

    await tester.drag(pager, const Offset(-400, 0));
    await tester.pumpAndSettle();
    expect(pageController.page, 2);
    _expectPage(tester, [3, 2, 1], total: 10);

    // A tenth entry stays off the pages; swiping further does nothing.
    expect(find.text('最近歌曲0', skipOffstage: false), findsNothing);
    await tester.drag(pager, const Offset(-400, 0));
    await tester.pumpAndSettle();
    expect(pageController.page, 2);
  });

  testWidgets('only the next page peeks in, from the right', (tester) async {
    final prefs = await _seedHistory(9);
    await tester.pumpWidget(_wrap(prefs));
    await tester.pumpAndSettle();

    final pager = find.byType(PageView);
    final screen = tester.getRect(find.byType(Scaffold));
    final controller = tester.widget<PageView>(pager).controller!;

    // On the first page the current page starts at the screen's left edge and
    // the next page shows through on the right.
    final first = tester.getRect(
      find.ancestor(of: find.text('最近歌曲8'), matching: find.byType(ListTile)),
    );
    expect(first.left, moreOrLessEquals(screen.left, epsilon: 0.5));
    expect(first.right, lessThan(screen.right));
    final secondPeek = tester.getRect(
      find.ancestor(of: find.text('最近歌曲5'), matching: find.byType(ListTile)),
    );
    expect(secondPeek.left, greaterThanOrEqualTo(first.right - 0.5));
    expect(secondPeek.left, lessThan(screen.right));
    expect(screen.right - secondPeek.left, greaterThanOrEqualTo(16));

    await tester.drag(pager, const Offset(-400, 0));
    await tester.pumpAndSettle();
    expect(controller.page, 1);

    // On a middle page the current page is still flush left, the previous page
    // is off-screen to the left, and the next page peeks in on the right.
    final current = tester.getRect(
      find.ancestor(of: find.text('最近歌曲5'), matching: find.byType(ListTile)),
    );
    expect(current.left, moreOrLessEquals(screen.left, epsilon: 0.5));
    expect(current.right, lessThan(screen.right));

    final previous = tester.getRect(
      find.ancestor(of: find.text('最近歌曲8'), matching: find.byType(ListTile)),
    );
    expect(previous.right, lessThanOrEqualTo(screen.left + 0.5));

    final next = tester.getRect(
      find.ancestor(of: find.text('最近歌曲2'), matching: find.byType(ListTile)),
    );
    expect(next.left, greaterThanOrEqualTo(current.right - 0.5));
    expect(next.left, lessThan(screen.right));
    expect(screen.right - next.left, greaterThanOrEqualTo(16));

    // On the last page nothing peeks in: the page keeps the same left
    // alignment and the previous page is fully off-screen to the left.
    await tester.drag(pager, const Offset(-400, 0));
    await tester.pumpAndSettle();
    expect(controller.page, 2);
    final last = tester.getRect(
      find.ancestor(of: find.text('最近歌曲2'), matching: find.byType(ListTile)),
    );
    expect(last.left, moreOrLessEquals(screen.left, epsilon: 0.5));
    expect(last.right, lessThan(screen.right));
    expect(find.text('最近歌曲0', skipOffstage: false), findsOneWidget);
  });

  testWidgets('recent track rows are compact with a single-line title', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final history = LocalHistoryRepository(prefs);
    await history.record(
      const MediaTrack(
        bvid: 'BVshort',
        aid: 1,
        cid: 101,
        title: '短标题',
        artist: 'UP主',
        cover: '',
      ),
    );
    await history.record(
      MediaTrack(
        bvid: 'BVlong',
        aid: 2,
        cid: 102,
        title: '非常非常长的标题' * 12,
        artist: 'UP主',
        cover: '',
      ),
    );
    await tester.pumpWidget(_wrap(prefs));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    final rows = find.byType(TrackTile);
    expect(rows, findsNWidgets(2));
    final first = tester.getRect(rows.at(0));
    final second = tester.getRect(rows.at(1));
    expect(first.height, second.height);
    expect(first.height, lessThanOrEqualTo(72));

    // The long title stays on one line and ellipsises instead of wrapping.
    final longTitle = tester.getRect(
      find.text('非常非常长的标题' * 12, skipOffstage: false),
    );
    expect(longTitle.height, lessThan(30));
    expect(longTitle.top, greaterThanOrEqualTo(first.top));
    expect(longTitle.bottom, lessThanOrEqualTo(first.bottom));

    // Rows have no trailing play icon (the FM card keeps its own).
    expect(
      find.descendant(
        of: find.byType(TrackTile),
        matching: find.byIcon(Icons.play_arrow_rounded),
      ),
      findsNothing,
    );
  });

  testWidgets('recent track rows centre their cover with even padding', (
    tester,
  ) async {
    final prefs = await _seedHistory(3);
    await tester.pumpWidget(_wrap(prefs));
    await tester.pumpAndSettle();

    final rows = find.byType(TrackTile);
    expect(rows, findsNWidgets(3));
    for (var i = 0; i < 3; i++) {
      final row = tester.getRect(rows.at(i));
      final cover = tester.getRect(
        find.descendant(of: rows.at(i), matching: find.byType(CoverImage)),
      );
      expect(
        cover.top - row.top,
        moreOrLessEquals(row.bottom - cover.bottom, epsilon: 0.5),
        reason: 'row $i cover top/bottom padding should match',
      );
      expect(cover.top - row.top, greaterThan(0));
    }
  });

  testWidgets('rows grow with the system text scale', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final prefs = await _seedHistory(3);
    await tester.pumpWidget(_wrap(prefs));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    final rows = find.byType(TrackTile);
    expect(rows, findsNWidgets(3));
    final row = tester.getRect(rows.first);
    final title = tester.getRect(find.text('最近歌曲2'));
    expect(title.top, greaterThanOrEqualTo(row.top));
    expect(title.bottom, lessThanOrEqualTo(row.bottom));
  });

  testWidgets('a folder shortcut count follows the folder total', (
    tester,
  ) async {
    final prefs = await _seedPrefs();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          authControllerProvider.overrideWith(_SignedOutAuth.new),
          neteaseAuthProvider.overrideWith(_SignedOutNeteaseAuth.new),
          playerStateProvider.overrideWith(_IdlePlayer.new),
          favFoldersProvider.overrideWith(_FakeFolders.new),
          favMediaProvider(_folder.toRef().numericId)
              .overrideWith(() => _FakeFavMedia(_folder.toRef().numericId)),
        ],
        child: const MaterialApp(home: HomePage()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('5 个内容'), findsOneWidget);
    expect(find.text('3 个内容'), findsNothing);
  });

  testWidgets('a local shortcut count follows the playlist total', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await LocalPlaylistRepository(prefs)
        .addTracks(LocalPlaylist.likedId, const [_played]);
    await LocalRecentPlaylistsRepository(prefs).record(
      const RecentPlaylist(
        source: PlaylistSource.local,
        id: LocalPlaylist.likedId,
        title: LocalPlaylist.likedName,
        cover: '',
        count: 9,
      ),
    );

    await tester.pumpWidget(_wrap(prefs));
    await tester.pumpAndSettle();

    expect(find.text('1 首'), findsOneWidget);
    expect(find.text('9 首'), findsNothing);
  });

  testWidgets('an empty history keeps its hint', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(_wrap(prefs));
    await tester.pumpAndSettle();

    expect(find.text('没有播放记录'), findsOneWidget);
    expect(_horizontalStrips(), findsNothing);
  });

  testWidgets('tapping a folder cover opens the folder', (tester) async {
    final prefs = await _seedPrefs();
    await tester.pumpWidget(_wrap(prefs));
    await tester.pumpAndSettle();

    await tester.tap(find.text(_folder.title));
    await tester.pumpAndSettle();

    expect(find.byType(PlaylistDetailPage), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AppBar),
        matching: find.text(_folder.title),
      ),
      findsOneWidget,
    );
    // The folder contents load instead of the error state.
    expect(find.text(_folderTrack.title), findsOneWidget);
  });

  testWidgets('playing from a folder feeds the home shortcuts', (tester) async {
    final prefs = await _seedPrefs(withFolder: false);
    await tester.pumpWidget(
      _wrap(prefs, home: PlaylistDetailPage(playlist: _folder.toRef())),
    );
    await tester.pumpAndSettle();
    expect(LocalRecentPlaylistsRepository(prefs).load(), isEmpty);

    await tester.tap(find.text(_folderTrack.title));
    await tester.pumpAndSettle();

    // The shortcut keeps the playlist identity plus the cover it was played with.
    final recorded = LocalRecentPlaylistsRepository(prefs).load();
    expect(recorded, hasLength(1));
    expect(recorded.single.id, _folder.id);
    expect(recorded.single.source, PlaylistSource.bilibili);
    expect(recorded.single.title, _folder.title);
    expect(recorded.single.count, _folder.count);
    expect(recorded.single.cover, _folderTrack.cover);
  });

  testWidgets('the search entry opens the search page', (tester) async {
    final prefs = await _seedPrefs();
    await tester.pumpWidget(_wrap(prefs));
    await tester.pumpAndSettle();

    await tester.tap(find.text('搜索......'));
    await tester.pumpAndSettle();

    expect(find.byType(SearchPage), findsOneWidget);
    expect(find.text('输入关键词搜索'), findsOneWidget);
  });

  testWidgets('the search entry stays visible while scrolling', (
    tester,
  ) async {
    // A short viewport leaves the seeded home content scrollable.
    tester.view.physicalSize = const Size(400, 420) * 3;
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final prefs = await _seedHistory(10);
    await tester.pumpWidget(_wrap(prefs));
    await tester.pumpAndSettle();

    final entry = find.text('搜索......');
    expect(entry, findsOneWidget);
    final before = tester.getRect(entry);

    await tester.drag(find.byType(ListView).first, const Offset(0, -160));
    await tester.pumpAndSettle();

    expect(entry, findsOneWidget);
    expect(tester.getRect(entry), before);

    await tester.drag(find.byType(ListView).first, const Offset(0, 160));
    await tester.pumpAndSettle();

    expect(entry, findsOneWidget);
    expect(tester.getRect(entry), before);
  });

  testWidgets('long pressing a folder cover removes only the shortcut', (
    tester,
  ) async {
    final prefs = await _seedPrefs();
    await tester.pumpWidget(_wrap(prefs));
    await tester.pumpAndSettle();

    await tester.longPress(find.text(_folder.title));
    await tester.pumpAndSettle();

    expect(find.text('确定将「${_folder.title}」从最近播放中移除吗？'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '移除'));
    await tester.pumpAndSettle();

    expect(find.text(_folder.title), findsNothing);
    expect(LocalRecentPlaylistsRepository(prefs).load(), isEmpty);
    // The played track stays.
    expect(find.text(_played.title), findsOneWidget);
  });
}
