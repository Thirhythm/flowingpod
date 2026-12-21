import 'package:flowingpod/core/api/netease_client.dart';
import 'package:flowingpod/core/models/media_track.dart';
import 'package:flowingpod/core/models/play_mode.dart';
import 'package:flowingpod/core/models/player_state.dart';
import 'package:flowingpod/core/models/track_source.dart';
import 'package:flowingpod/core/models/update_check_frequency.dart';
import 'package:flowingpod/features/search/search_page.dart';
import 'package:flowingpod/features/shell/app_shell.dart';
import 'package:flowingpod/state/auth_controller.dart';
import 'package:flowingpod/state/player_controller.dart';
import 'package:flowingpod/state/providers.dart';
// Material also exports a `SearchController`, hence the prefix.
import 'package:flowingpod/state/search_controller.dart' as search;
import 'package:flowingpod/state/update_controller.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Keeps the shell's automatic update check, and its timer, out of this test.
class _NeverUpdateFrequency extends UpdateFrequencyController {
  @override
  UpdateCheckFrequency build() => UpdateCheckFrequency.never;
}

/// Signed-out session so the page never reaches the network.
class _SignedOutAuth extends AuthController {
  @override
  AuthState build() => const AuthState(initialized: true);
}

/// Reports one playing track, so the shell keeps its mini player docked.
class _FakePlayer extends PlayerController {
  @override
  PlayerState build() => const PlayerState(
    queue: [
      MediaTrack(
        bvid: 'BV1',
        aid: 1,
        cid: 2,
        title: '正在播放的歌曲',
        artist: 'UP主',
        cover: '',
        duration: Duration(minutes: 3),
      ),
    ],
    currentIndex: 0,
    mode: PlayMode.listLoop,
    playing: true,
    duration: Duration(minutes: 3),
  );
}

/// A finished search that failed: renders the message together with the retry
/// action, which is the tallest state of the page.
class _FailedSearch extends search.SearchController {
  _FailedSearch(super.source);

  @override
  search.SearchState build() => search.SearchState(
    source: source,
    keyword: 'taylor',
    error: '网络连接失败，请检查网络设置',
  );
}

/// Signed-out NetEase client, so the shell's profile tab needs no network.
late NeteaseClient _netease;
late SharedPreferences _prefs;

Widget _host() => ProviderScope(
  overrides: [
    sharedPreferencesProvider.overrideWithValue(_prefs),
    neteaseClientProvider.overrideWithValue(_netease),
    authControllerProvider.overrideWith(_SignedOutAuth.new),
    search
        .searchControllerProvider(TrackSource.bilibili)
        .overrideWith(() => _FailedSearch(TrackSource.bilibili)),
    // The edit test lands on this term; keep it off the network.
    search.searchSuggestionsProvider('taylo').overrideWith(
      (ref) async => const <String>[],
    ),
  ],
  // Mirrors AppShell: a Scaffold holding the mini player and the page Scaffold.
  child: MaterialApp(
    home: Scaffold(
      body: Column(
        children: [
          const Expanded(child: SearchPage()),
          const SizedBox(height: 62), // mini player slot
        ],
      ),
      bottomNavigationBar: NavigationBar(
        destinations: const [
          NavigationDestination(icon: Icon(Icons.home), label: '首页'),
          NavigationDestination(icon: Icon(Icons.library_music), label: '媒体库'),
        ],
      ),
    ),
  ),
);

/// Sizes the test view as [logicalSize] dp with a soft keyboard of [keyboard] dp.
void _setViewport(
  WidgetTester tester, {
  required Size logicalSize,
  required double keyboard,
  double pixelRatio = 3,
}) {
  tester.view.physicalSize = logicalSize * pixelRatio;
  tester.view.devicePixelRatio = pixelRatio;
  tester.view.viewInsets = FakeViewPadding(bottom: keyboard * pixelRatio);
  addTearDown(tester.view.reset);
}

void main() {
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    _prefs = await SharedPreferences.getInstance();
    _netease = await NeteaseClient.create(_prefs);
  });

  testWidgets('small phone with a tall keyboard', (tester) async {
    // 360x640dp with a keyboard that carries a toolbar/suggestion strip; this
    // used to overflow the search page by 34px.
    _setViewport(tester, logicalSize: const Size(360, 640), keyboard: 340);
    await tester.pumpWidget(_host());
    await tester.pumpAndSettle();

    expect(find.text('重试'), findsOneWidget);
    expect(tester.takeException(), isNull, reason: '搜索页在键盘展开时不应溢出');
  });

  testWidgets('large phone with the keyboard open', (tester) async {
    _setViewport(tester, logicalSize: const Size(411, 914), keyboard: 300);
    await tester.pumpWidget(_host());
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
  });

  testWidgets('landscape with the keyboard open', (tester) async {
    _setViewport(tester, logicalSize: const Size(640, 360), keyboard: 200);
    await tester.pumpWidget(_host());
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
  });

  testWidgets('editing the query after a search keeps the field focused', (
    tester,
  ) async {
    _setViewport(tester, logicalSize: const Size(411, 914), keyboard: 300);
    await tester.pumpWidget(_host());
    await tester.pumpAndSettle();

    final field = find.byType(TextField);
    await tester.enterText(field, 'taylor');
    await tester.pumpAndSettle();
    expect(find.text('重试'), findsOneWidget, reason: '搜索结果区应已出现');

    final focusNode = tester
        .widget<EditableText>(find.byType(EditableText))
        .focusNode;
    expect(focusNode.hasFocus, isTrue);

    // Backspace the last character: the query no longer matches the searched
    // keyword, so the tab bar is hidden and the body switches to suggestions.
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'taylo',
        selection: TextSelection.collapsed(offset: 5),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      tester.widget<EditableText>(find.byType(EditableText)).focusNode,
      same(focusNode),
      reason: '输入框不应被重建',
    );
    expect(focusNode.hasFocus, isTrue, reason: '删除字符后软键盘不应收起');
  });

  Future<void> pumpShell(WidgetTester tester) async {
    _setViewport(tester, logicalSize: const Size(411, 914), keyboard: 300);
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(preferences),
          neteaseClientProvider.overrideWithValue(_netease),
          authControllerProvider.overrideWith(_SignedOutAuth.new),
          playerStateProvider.overrideWith(_FakePlayer.new),
          playbackPositionProvider.overrideWithValue(
            const AsyncValue.data(Duration(seconds: 30)),
          ),
          updateFrequencyProvider.overrideWith(_NeverUpdateFrequency.new),
        ],
        child: const MaterialApp(home: AppShell()),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('the bottom bar has no search tab', (tester) async {
    await pumpShell(tester);

    final bar = tester.widget<NavigationBar>(find.byType(NavigationBar));
    final labels = bar.destinations
        .whereType<NavigationDestination>()
        .map((destination) => destination.label)
        .toList();
    expect(labels, ['首页', '媒体库', '我的']);
  });

  testWidgets('the real shell uses the whole area the keyboard leaves', (
    tester,
  ) async {
    await pumpShell(tester);

    // Open search from the home page's search entry.
    await tester.tap(find.text('搜索......'));
    await tester.pumpAndSettle();

    // The empty search page centres its hint in the body the route gives it,
    // so the body itself must reach all the way down to the keyboard.
    final body = tester.getRect(
      find.descendant(
        of: find.byType(SearchPage),
        matching: find.byType(SingleChildScrollView),
      ),
    );

    expect(
      body.bottom,
      moreOrLessEquals(914 - 300, epsilon: 0.5),
      reason: '键盘展开时，页面不应在键盘上方留出空白',
    );
  });
}
