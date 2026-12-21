import 'dart:async';

import 'package:flowingpod/core/api/api_exception.dart';
import 'package:flowingpod/core/api/netease_client.dart';
import 'package:flowingpod/core/models/media_track.dart';
import 'package:flowingpod/core/models/netease_user.dart';
import 'package:flowingpod/core/models/player_state.dart';
import 'package:flowingpod/core/models/track_source.dart';
import 'package:flowingpod/data/repositories/netease_repository.dart';
import 'package:flowingpod/features/home/home_page.dart';
import 'package:flowingpod/features/login/netease_login_page.dart';
import 'package:flowingpod/state/auth_controller.dart';
import 'package:flowingpod/state/netease_auth_controller.dart';
import 'package:flowingpod/state/player_controller.dart';
import 'package:flowingpod/state/providers.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _SignedOutAuth extends AuthController {
  @override
  AuthState build() => const AuthState(initialized: true);
}

class _SignedInNeteaseAuth extends NeteaseAuthController {
  @override
  NeteaseAuthState build() => const NeteaseAuthState(
    initialized: true,
    user: NeteaseUser(userId: 7, nickname: '漫游用户'),
  );
}

class _SignedOutNeteaseAuth extends NeteaseAuthController {
  @override
  NeteaseAuthState build() => const NeteaseAuthState(initialized: true);
}

class _FakeFmRepository extends NeteaseRepository {
  _FakeFmRepository(super.client);

  Completer<List<MediaTrack>>? pending;
  Object? error;
  final List<List<MediaTrack>> batches = [];
  int calls = 0;

  @override
  Future<List<MediaTrack>> fetchPersonalFm() {
    calls++;
    final waiting = pending;
    if (waiting != null) return waiting.future;
    final failure = error;
    if (failure != null) return Future.error(failure);
    return Future.value(batches.isEmpty ? const [] : batches.removeAt(0));
  }
}

class _RecordingPlayer extends PlayerController {
  List<MediaTrack>? played;

  @override
  PlayerState build() => const PlayerState();

  @override
  Future<void> playTracks(List<MediaTrack> tracks, {int startIndex = 0}) async {
    played = tracks;
    state = PlayerState(queue: tracks, currentIndex: startIndex);
  }
}

MediaTrack _song(int id) => MediaTrack(
  source: TrackSource.netease,
  songId: id,
  title: '漫游歌曲$id',
  artist: '歌手',
  cover: '',
  duration: Duration(minutes: 3),
);

List<MediaTrack> _batch(int first) => [
  _song(first),
  _song(first + 1),
  _song(first + 2),
];

late NeteaseClient _client;

Future<SharedPreferences> _prefs() async {
  SharedPreferences.setMockInitialValues({});
  return SharedPreferences.getInstance();
}

Widget _wrap(
  SharedPreferences prefs, {
  required NeteaseAuthController auth,
  required _FakeFmRepository repository,
  required _RecordingPlayer player,
  Widget home = const HomePage(),
}) => ProviderScope(
  overrides: [
    sharedPreferencesProvider.overrideWithValue(prefs),
    authControllerProvider.overrideWith(_SignedOutAuth.new),
    neteaseAuthProvider.overrideWith(() => auth),
    neteaseRepositoryProvider.overrideWithValue(repository),
    playerStateProvider.overrideWith(() => player),
  ],
  child: MaterialApp(home: home),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    _client = await NeteaseClient.create(await SharedPreferences.getInstance());
  });

  testWidgets('the 私人漫游 card is the first thing on the home page', (
    tester,
  ) async {
    final repository = _FakeFmRepository(_client);
    final player = _RecordingPlayer();
    await tester.pumpWidget(
      _wrap(
        await _prefs(),
        auth: _SignedOutNeteaseAuth(),
        repository: repository,
        player: player,
      ),
    );
    await tester.pumpAndSettle();

    final title = find.text('私人漫游');
    expect(title, findsOneWidget);
    expect(find.text('为你推荐'), findsNothing);
    expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);

    // The entry sits at the top of the body, directly under the search entry
    // and above 最近播放's content.
    expect(find.byType(AppBar), findsNothing);
    final searchEntry = find.text('搜索......');
    expect(searchEntry, findsOneWidget);
    expect(tester.getTopLeft(searchEntry).dy, lessThan(60));
    final cardTop = tester.getTopLeft(title).dy;
    expect(cardTop, greaterThan(tester.getBottomLeft(searchEntry).dy));
    expect(cardTop, lessThan(tester.getBottomLeft(searchEntry).dy + 60));
    expect(find.text('没有播放记录'), findsOneWidget);
    expect(
      tester.getBottomLeft(title).dy,
      lessThan(tester.getTopLeft(find.text('没有播放记录')).dy),
    );
  });

  testWidgets('a signed-out tap leads to the NetEase login page', (
    tester,
  ) async {
    final repository = _FakeFmRepository(_client);
    final player = _RecordingPlayer();
    await tester.pumpWidget(
      _wrap(
        await _prefs(),
        auth: _SignedOutNeteaseAuth(),
        repository: repository,
        player: player,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('私人漫游'));
    // The login page starts its QR request and shows a spinner, so it never
    // settles; a fixed number of frames is enough to see the route.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byType(NeteaseLoginPage), findsOneWidget);
    expect(repository.calls, 0);
    expect(player.played, isNull);
  });

  testWidgets('a signed-in tap fetches the first batch and starts playback', (
    tester,
  ) async {
    final first = _batch(501);
    final repository = _FakeFmRepository(_client)..batches.add(first);
    final player = _RecordingPlayer();
    final prefs = await _prefs();
    await tester.pumpWidget(
      _wrap(
        prefs,
        auth: _SignedInNeteaseAuth(),
        repository: repository,
        player: player,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
    await tester.tap(find.text('私人漫游'));
    await tester.pumpAndSettle();

    expect(repository.calls, 1);
    expect(player.played, first);
    expect(player.state.currentTrack, first.first);
    // The mini player is not part of this harness; the page stays put.
    expect(find.byType(HomePage), findsOneWidget);
  });

  testWidgets('the card shows progress while the first batch is loading', (
    tester,
  ) async {
    final pending = Completer<List<MediaTrack>>();
    final repository = _FakeFmRepository(_client)..pending = pending;
    final player = _RecordingPlayer();
    await tester.pumpWidget(
      _wrap(
        await _prefs(),
        auth: _SignedInNeteaseAuth(),
        repository: repository,
        player: player,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('私人漫游'));
    await tester.pump();

    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byIcon(Icons.play_arrow_rounded), findsNothing);
    // A second tap while loading must not start a second request.
    await tester.tap(find.text('私人漫游'));
    await tester.pump();
    expect(repository.calls, 1);

    final first = _batch(501);
    pending.complete(first);
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
    expect(player.played, first);
  });

  testWidgets('a failed start shows the reason and keeps the entry usable', (
    tester,
  ) async {
    final repository = _FakeFmRepository(_client)
      ..error = const BiliApiException(code: -1, message: '网络连接失败，请检查网络设置');
    final player = _RecordingPlayer();
    await tester.pumpWidget(
      _wrap(
        await _prefs(),
        auth: _SignedInNeteaseAuth(),
        repository: repository,
        player: player,
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('私人漫游'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.text('网络连接失败，请检查网络设置'), findsOneWidget);
    expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
    expect(player.played, isNull);

    repository
      ..error = null
      ..batches.add(_batch(501));
    await tester.tap(find.text('私人漫游'));
    await tester.pumpAndSettle();
    expect(player.played?.first.songId, 501);
    expect(repository.calls, 2);
  });

  testWidgets('the card fits a narrow phone without overflowing', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320 * 3, 640 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);

    final repository = _FakeFmRepository(_client);
    final player = _RecordingPlayer();
    await tester.pumpWidget(
      _wrap(
        await _prefs(),
        auth: _SignedInNeteaseAuth(),
        repository: repository,
        player: player,
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('私人漫游'), findsOneWidget);
    expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
