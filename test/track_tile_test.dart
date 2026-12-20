import 'package:flowingpod/core/models/media_track.dart';
import 'package:flowingpod/core/models/player_state.dart';
import 'package:flowingpod/core/models/track_source.dart';
import 'package:flowingpod/state/player_controller.dart';
import 'package:flowingpod/widgets/track_tile.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

MediaTrack _track({
  required TrackSource source,
  String artist = 'UP主',
  bool vip = false,
}) => MediaTrack(
  source: source,
  bvid: 'BV1',
  aid: 1,
  cid: 1,
  songId: source == TrackSource.netease ? 1 : 0,
  title: '曲目',
  artist: artist,
  cover: '',
  vip: vip,
);

/// Reports [currentTrack] as the one playing, so the tile's highlight can be
/// exercised without the player.
class _FakePlayer extends PlayerController {
  _FakePlayer(this.currentTrack);

  final MediaTrack? currentTrack;

  @override
  PlayerState build() => currentTrack == null
      ? const PlayerState()
      : PlayerState(queue: [currentTrack!], currentIndex: 0);
}

Widget _host(
  MediaTrack track, {
  bool showSource = true,
  MediaTrack? current,
}) => ProviderScope(
  overrides: [
    playerStateProvider.overrideWith(() => _FakePlayer(current)),
  ],
  child: MaterialApp(
    home: Scaffold(
      body: TrackTile(track: track, showSource: showSource),
    ),
  ),
);

bool _isSelected(WidgetTester tester) =>
    tester.widget<ListTile>(find.byType(ListTile)).selected;

void main() {
  testWidgets('names the source of a Bilibili track', (tester) async {
    await tester.pumpWidget(_host(_track(source: TrackSource.bilibili)));

    expect(find.text('哔哩哔哩'), findsOneWidget);
    expect(find.text('网易云音乐'), findsNothing);
  });

  testWidgets('names the source of a NetEase track', (tester) async {
    await tester.pumpWidget(_host(_track(source: TrackSource.netease)));

    expect(find.text('网易云音乐'), findsOneWidget);
    expect(find.text('哔哩哔哩'), findsNothing);
  });

  testWidgets('hides the source when the list is already scoped', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(_track(source: TrackSource.bilibili), showSource: false),
    );

    expect(find.text('哔哩哔哩'), findsNothing);
  });

  testWidgets('marks a NetEase VIP track', (tester) async {
    await tester.pumpWidget(
      _host(_track(source: TrackSource.netease, vip: true)),
    );

    expect(find.text('VIP'), findsOneWidget);
  });

  testWidgets('shows no VIP badge for a free track', (tester) async {
    await tester.pumpWidget(_host(_track(source: TrackSource.netease)));

    expect(find.text('VIP'), findsNothing);
  });

  testWidgets('long artist names ellipsise instead of overflowing', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(_track(source: TrackSource.netease, artist: '很长的歌手名' * 20)),
    );

    expect(tester.takeException(), isNull);
    expect(find.textContaining('很长的歌手名'), findsOneWidget);
  });

  testWidgets('highlights the entry playing right now', (tester) async {
    final track = _track(source: TrackSource.bilibili);
    await tester.pumpWidget(_host(track, current: track));

    expect(_isSelected(tester), isTrue);
  });

  testWidgets('leaves the other entries unhighlighted', (tester) async {
    await tester.pumpWidget(
      _host(
        _track(source: TrackSource.bilibili),
        current: _track(source: TrackSource.netease),
      ),
    );

    expect(_isSelected(tester), isFalse);
  });

  testWidgets('highlights a search result whose part id is unresolved', (
    tester,
  ) async {
    const unresolved = MediaTrack(
      bvid: 'BV9',
      aid: 9,
      cid: 0,
      title: '结果歌曲',
      artist: 'UP主',
      cover: '',
    );
    await tester.pumpWidget(
      _host(unresolved, current: unresolved.copyWith(cid: 99)),
    );

    expect(_isSelected(tester), isTrue);
  });

  testWidgets('paints its highlight on a material inside the tile', (
    tester,
  ) async {
    final track = _track(source: TrackSource.bilibili);
    await tester.pumpWidget(_host(track, current: track));

    // The selected colour is drawn on the nearest Material. It has to live
    // inside the tile so it moves with the row when the surrounding list
    // reflows; on the page's material it would stay at the stale position.
    final tileElement = tester.element(find.byType(TrackTile));
    final listTileElement = tester.element(find.byType(ListTile));
    Element? material;
    listTileElement.visitAncestorElements((ancestor) {
      if (ancestor.widget is Material) {
        material = ancestor;
        return false;
      }
      return true;
    });
    expect(material, isNotNull, reason: 'ListTile 需要一个 Material 祖先');

    var insideTile = false;
    material!.visitAncestorElements((ancestor) {
      if (identical(ancestor, tileElement)) {
        insideTile = true;
        return false;
      }
      return true;
    });
    expect(insideTile, isTrue, reason: '选中行的高亮应由行内的 Material 绘制');
  });
}
