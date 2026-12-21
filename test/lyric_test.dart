import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flowingpod/core/api/bili_client.dart';
import 'package:flowingpod/core/api/cookie_store.dart';
import 'package:flowingpod/core/api/netease_client.dart';
import 'package:flowingpod/core/models/bili_subtitle.dart';
import 'package:flowingpod/core/models/media_track.dart';
import 'package:flowingpod/core/models/player_state.dart';
import 'package:flowingpod/core/models/song_lyric.dart';
import 'package:flowingpod/core/models/track_source.dart';
import 'package:flowingpod/data/repositories/netease_repository.dart';
import 'package:flowingpod/data/repositories/video_repository.dart';
import 'package:flowingpod/features/player/lyric_view.dart';
import 'package:flowingpod/features/player/player_page.dart';
import 'package:flowingpod/state/auth_controller.dart';
import 'package:flowingpod/state/player_controller.dart';
import 'package:flowingpod/state/providers.dart';
import 'package:flowingpod/widgets/cover_image.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _neteaseTrack = MediaTrack(
  source: TrackSource.netease,
  songId: 123,
  title: '网易云歌曲',
  artist: '歌手',
  cover: '',
  duration: Duration(minutes: 3),
);

const _biliTrack = MediaTrack(
  bvid: 'BV1',
  aid: 1,
  cid: 2,
  title: '视频歌曲',
  artist: 'UP主',
  cover: '',
  duration: Duration(minutes: 3),
);

ResponseBody _jsonResponse(Map<String, dynamic> body) =>
    ResponseBody.fromString(
      jsonEncode(body),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );

class _FakeAdapter implements HttpClientAdapter {
  _FakeAdapter(this.handler);

  final ResponseBody Function(RequestOptions options) handler;
  final List<RequestOptions> requests = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

class _RecordingClient extends NeteaseClient {
  _RecordingClient(super.cookies);

  final List<String> paths = [];
  final List<Map<String, Object?>> payloads = [];
  Map<String, dynamic> response = const {'code': 200};

  @override
  Future<Map<String, dynamic>> request(
    String path, {
    Map<String, Object?> data = const {},
    bool requireLogin = false,
  }) async {
    paths.add(path);
    payloads.add(data);
    return response;
  }
}

class _FakeRepository extends NeteaseRepository {
  _FakeRepository(super.client, this.lyric);

  final SongLyric lyric;
  int fetchCalls = 0;

  @override
  Future<SongLyric> fetchLyric(int songId) async {
    fetchCalls++;
    return lyric;
  }
}

class _FakeVideoRepository extends VideoRepository {
  _FakeVideoRepository(super.client, this.tracks, this.documents);

  final List<BiliSubtitleTrack> tracks;
  final Map<String, SongLyric> documents;
  int trackCalls = 0;
  final List<String> documentLans = [];

  @override
  Future<List<BiliSubtitleTrack>> fetchSubtitleTracks({
    required String bvid,
    required int cid,
  }) async {
    trackCalls++;
    return tracks;
  }

  @override
  Future<SongLyric> fetchSubtitleDocument({
    required int cid,
    required BiliSubtitleTrack track,
  }) async {
    documentLans.add(track.lan);
    return documents[track.lan] ?? const SongLyric();
  }
}

class _SignedOutAuth extends AuthController {
  @override
  AuthState build() => const AuthState(initialized: true);
}

class _FakePlayer extends PlayerController {
  _FakePlayer(this.track, {this.playing = true});

  final MediaTrack track;
  final bool playing;
  final List<Duration> seeks = [];

  @override
  PlayerState build() => PlayerState(
    queue: [track],
    currentIndex: 0,
    playing: playing,
    duration: track.duration,
  );

  @override
  Future<void> seek(Duration position) async {
    seeks.add(position);
  }
}

Future<void> _pumpPlayer(
  WidgetTester tester, {
  required _FakePlayer player,
  required _FakeRepository repository,
  VideoRepository? videoRepository,
  Stream<Duration>? positions,
  Map<String, Object> initialPrefs = const {},
}) async {
  SharedPreferences.setMockInitialValues(initialPrefs);
  final prefs = await SharedPreferences.getInstance();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        authControllerProvider.overrideWith(_SignedOutAuth.new),
        playerStateProvider.overrideWith(() => player),
        if (positions != null)
          playbackPositionProvider.overrideWith((ref) => positions)
        else
          playbackPositionProvider.overrideWithValue(
            const AsyncValue.data(Duration(seconds: 30)),
          ),
        neteaseRepositoryProvider.overrideWithValue(repository),
        if (videoRepository != null)
          videoRepositoryProvider.overrideWithValue(videoRepository),
      ],
      child: const MaterialApp(home: PlayerPage()),
    ),
  );
  await tester.pumpAndSettle();
}

Future<_FakeVideoRepository> _createVideoRepository({
  List<BiliSubtitleTrack>? tracks,
  Map<String, SongLyric> documents = const {},
}) async {
  SharedPreferences.setMockInitialValues({});
  final client = BiliClient.withDio(Dio(), await CookieStore.create());
  return _FakeVideoRepository(
    client,
    tracks ??
        const [
          BiliSubtitleTrack(
            lan: 'zh-Hans',
            lanDoc: '中文（简体）',
            url: 'https://example.com/zh.json',
          ),
        ],
    documents,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SongLyric.parse', () {
    test('parses timed lines and skips metadata', () {
      final lyric = SongLyric.parse(
        lrc: '[ti:标题]\n[ar:歌手]\n[00:12.50]第一行\n[00:20.00]第二行\n[00:25.00]\n',
      );

      expect(lyric.lines, hasLength(2));
      expect(
        lyric.lines[0].time,
        const Duration(seconds: 12, milliseconds: 500),
      );
      expect(lyric.lines[0].text, '第一行');
      expect(lyric.lines[1].time, const Duration(seconds: 20));
    });

    test('expands lines carrying several timestamps', () {
      final lyric = SongLyric.parse(lrc: '[00:10.00][01:10.00]副歌');

      expect(lyric.lines.map((line) => line.time), [
        const Duration(seconds: 10),
        const Duration(seconds: 70),
      ]);
      expect(lyric.lines.map((line) => line.text), ['副歌', '副歌']);
    });

    test('merges translations within tolerance and leaves others empty', () {
      final lyric = SongLyric.parse(
        lrc: '[00:10.00]Hello\n[00:20.00]World\n',
        translation: '[00:10.08]你好\n',
      );

      expect(lyric.lines[0].translation, '你好');
      expect(lyric.lines[1].translation, isNull);
    });

    test('returns empty lines for an empty document', () {
      expect(SongLyric.parse(lrc: '').isEmpty, isTrue);
    });
  });

  group('SongLyric.fromBiliSubtitle', () {
    test('parses fractional timestamps and skips empty lines', () {
      final lyric = SongLyric.fromBiliSubtitle({
        'body': [
          {'from': 12.345, 'to': 14.0, 'content': '第一行'},
          {'from': 20.0, 'to': 22.0, 'content': '   '},
          {'from': 25.5, 'to': 27.0, 'content': ' 第二行 '},
        ],
      });

      expect(lyric.lines, hasLength(2));
      expect(
        lyric.lines[0].time,
        const Duration(seconds: 12, milliseconds: 345),
      );
      expect(lyric.lines[0].text, '第一行');
      expect(lyric.lines[1].time, const Duration(seconds: 25, milliseconds: 500));
      expect(lyric.lines[1].text, '第二行');
    });

    test('returns empty lines for a document without a body', () {
      expect(SongLyric.fromBiliSubtitle(const {}).isEmpty, isTrue);
    });
  });

  group('BiliSubtitleTrack.pick', () {
    const zh = BiliSubtitleTrack(
      lan: 'zh-Hans',
      lanDoc: '中文（简体）',
      url: 'https://example.com/zh.json',
    );
    const en = BiliSubtitleTrack(
      lan: 'en-US',
      lanDoc: '英语（美国）',
      url: 'https://example.com/en.json',
    );
    const ja = BiliSubtitleTrack(
      lan: 'ja',
      lanDoc: '日语',
      url: 'https://example.com/ja.json',
    );

    test('prefers the requested language', () {
      expect(BiliSubtitleTrack.pick([zh, en], lan: 'en-US'), en);
    });

    test('falls back to Chinese, then the first track', () {
      expect(BiliSubtitleTrack.pick([en, zh, ja]), zh);
      expect(BiliSubtitleTrack.pick([ja, en]), ja);
      expect(BiliSubtitleTrack.pick(const []), isNull);
    });
  });

  group('VideoRepository subtitles', () {
    late _FakeAdapter adapter;
    late VideoRepository repository;

    Future<void> setUpClient() async {
      SharedPreferences.setMockInitialValues({});
      final cookies = await CookieStore.create();
      adapter = _FakeAdapter((options) {
        if (options.uri.path == '/x/web-interface/nav') {
          return _jsonResponse({
            'code': -101,
            'data': {
              'wbi_img': {
                'img_url':
                    'https://i0.hdslb.com/bfs/wbi/abcdef0123456789abcdef0123456789.png',
                'sub_url':
                    'https://i0.hdslb.com/bfs/wbi/fedcba9876543210fedcba9876543210.png',
              },
            },
          });
        }
        if (options.uri.path == '/x/player/wbi/v2') {
          return _jsonResponse({
            'code': 0,
            'data': {
              'subtitle': {
                'subtitles': [
                  {
                    'lan': 'zh-Hans',
                    'lan_doc': '中文（简体）',
                    'subtitle_url':
                        '//aisubtitle.hdslb.com/bfs/subtitle/zh.json?auth_key=1',
                  },
                  {
                    'lan': 'zh-Hans',
                    'lan_doc': '中文（简体）',
                    'subtitle_url':
                        '//aisubtitle.hdslb.com/bfs/subtitle/zh2.json',
                  },
                  {
                    'lan': 'en-US',
                    'lan_doc': '英语（美国）',
                    'subtitle_url':
                        '//aisubtitle.hdslb.com/bfs/subtitle/en.json',
                  },
                  {'lan': 'ja', 'lan_doc': '日语', 'subtitle_url': ''},
                ],
              },
            },
          });
        }
        if (options.uri.host == 'aisubtitle.hdslb.com') {
          return _jsonResponse({
            'body': [
              {'from': 1.25, 'to': 3.0, 'content': '字幕内容'},
            ],
          });
        }
        return _jsonResponse({'code': -404, 'message': 'not found'});
      });
      final dio = Dio(
        BaseOptions(
          responseType: ResponseType.json,
          validateStatus: (_) => true,
        ),
      )..httpClientAdapter = adapter;
      repository = VideoRepository(BiliClient.withDio(dio, cookies));
    }

    test('lists usable subtitle tracks without duplicates', () async {
      await setUpClient();

      final tracks = await repository.fetchSubtitleTracks(
        bvid: 'BV1',
        cid: 2,
      );

      expect(tracks.map((track) => track.lan), ['zh-Hans', 'en-US']);
      expect(tracks.first.url, startsWith('https://aisubtitle.hdslb.com/'));
      final playerRequest = adapter.requests.firstWhere(
        (request) => request.uri.path == '/x/player/wbi/v2',
      );
      expect(playerRequest.uri.queryParameters['bvid'], 'BV1');
      expect(playerRequest.uri.queryParameters['cid'], '2');
    });

    test('loads a subtitle document as timed lyrics and caches it', () async {
      await setUpClient();
      final tracks = await repository.fetchSubtitleTracks(
        bvid: 'BV1',
        cid: 2,
      );

      final first = await repository.fetchSubtitleDocument(
        cid: 2,
        track: tracks.first,
      );
      final second = await repository.fetchSubtitleDocument(
        cid: 2,
        track: tracks.first,
      );

      expect(first.lines.single.text, '字幕内容');
      expect(first.lines.single.time, const Duration(milliseconds: 1250));
      expect(identical(first, second), isTrue);
      expect(
        adapter.requests
            .where((request) => request.uri.host == 'aisubtitle.hdslb.com')
            .length,
        1,
      );
    });
  });

  group('SongLyric.activeIndexAt', () {
    final lyric = SongLyric.parse(
      lrc: '[00:10.00]一\n[00:20.00]二\n[00:30.00]三\n',
    );

    test('returns -1 before the first line', () {
      expect(lyric.activeIndexAt(const Duration(seconds: 5)), -1);
    });

    test('finds the last line at or before the position', () {
      expect(lyric.activeIndexAt(const Duration(seconds: 10)), 0);
      expect(lyric.activeIndexAt(const Duration(seconds: 19)), 0);
      expect(lyric.activeIndexAt(const Duration(seconds: 25)), 1);
      expect(lyric.activeIndexAt(const Duration(seconds: 99)), 2);
    });
  });

  group('NeteaseRepository.fetchLyric', () {
    test('requests the lyric route, parses it and caches the result', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final client = _RecordingClient(
        (await NeteaseClient.create(prefs)).cookies,
      );
      client.response = {
        'code': 200,
        'lrc': {'lyric': '[00:01.00]原文\n'},
        'tlyric': {'lyric': '[00:01.00]译文\n'},
      };
      final repository = NeteaseRepository(client);

      final first = await repository.fetchLyric(123);
      final second = await repository.fetchLyric(123);

      expect(client.paths, ['/song/lyric']);
      expect(client.payloads.single['id'], 123);
      expect(first.lines.single.text, '原文');
      expect(first.lines.single.translation, '译文');
      expect(identical(first, second), isTrue);
    });
  });

  group('PlayerPage lyrics', () {
    late _FakeRepository repository;

    Future<void> setUpRepository() async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final client = _RecordingClient(
        (await NeteaseClient.create(prefs)).cookies,
      );
      repository = _FakeRepository(
        client,
        SongLyric.parse(
          lrc: '[00:00.00]第一行歌词\n[00:45.00]第二行歌词\n',
          translation: '[00:00.00]First line\n',
        ),
      );
    }

    testWidgets('tapping a NetEase cover opens the synced lyrics', (
      tester,
    ) async {
      await setUpRepository();
      final player = _FakePlayer(_neteaseTrack);
      await _pumpPlayer(tester, player: player, repository: repository);

      await tester.tap(find.byType(CoverImage));
      await tester.pumpAndSettle();

      expect(find.byType(LyricView), findsOneWidget);
      expect(find.text('第一行歌词'), findsOneWidget);
      expect(find.text('First line'), findsOneWidget);
      expect(find.text('第二行歌词'), findsOneWidget);
      expect(find.text('网易云歌曲'), findsNothing);
    });

    testWidgets('double-tapping a lyric line seeks to its timestamp', (
      tester,
    ) async {
      await setUpRepository();
      final player = _FakePlayer(_neteaseTrack);
      await _pumpPlayer(tester, player: player, repository: repository);
      await tester.tap(find.byType(CoverImage));
      await tester.pumpAndSettle();

      await tester.tap(find.text('第二行歌词'));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.text('第二行歌词'));
      await tester.pump(const Duration(milliseconds: 400));

      expect(player.seeks, [const Duration(seconds: 45)]);
    });

    testWidgets('single-tapping a lyric line neither seeks nor exits', (
      tester,
    ) async {
      await setUpRepository();
      final player = _FakePlayer(_neteaseTrack);
      await _pumpPlayer(tester, player: player, repository: repository);
      await tester.tap(find.byType(CoverImage));
      await tester.pumpAndSettle();

      await tester.tap(find.text('第二行歌词'));
      await tester.pumpAndSettle();

      expect(player.seeks, isEmpty);
      expect(find.byType(LyricView), findsOneWidget);
    });

    testWidgets('tapping blank space brings the cover back', (tester) async {
      await setUpRepository();
      final player = _FakePlayer(_neteaseTrack);
      await _pumpPlayer(tester, player: player, repository: repository);
      await tester.tap(find.byType(CoverImage));
      await tester.pumpAndSettle();

      final topLeft = tester.getTopLeft(find.byType(LyricView));
      await tester.tapAt(topLeft + const Offset(8, 8));
      await tester.pumpAndSettle();

      expect(find.byType(LyricView), findsNothing);
      expect(find.byType(CoverImage), findsOneWidget);
    });

    testWidgets('tapping blank space beside a lyric line brings the cover back', (
      tester,
    ) async {
      await setUpRepository();
      final player = _FakePlayer(_neteaseTrack);
      await _pumpPlayer(tester, player: player, repository: repository);
      await tester.tap(find.byType(CoverImage));
      await tester.pumpAndSettle();

      final line = find.text('第一行歌词');
      final lineRect = tester.getRect(line);
      final lyricRect = tester.getRect(find.byType(LyricView));
      final tapPoint = Offset(
        (lineRect.right + lyricRect.right) / 2,
        lineRect.center.dy,
      );
      expect(tapPoint.dx, greaterThan(lineRect.right));

      await tester.tapAt(tapPoint);
      await tester.pumpAndSettle();

      expect(player.seeks, isEmpty);
      expect(find.byType(LyricView), findsNothing);
      expect(find.byType(CoverImage), findsOneWidget);
    });

    testWidgets('tapping a Bilibili cover opens the subtitle as lyrics', (
      tester,
    ) async {
      await setUpRepository();
      final videoRepository = await _createVideoRepository(
        documents: {
          'zh-Hans': SongLyric.fromBiliSubtitle({
            'body': [
              {'from': 1.5, 'to': 3.0, 'content': '第一句字幕'},
              {'from': 45.0, 'to': 48.0, 'content': '第二句字幕'},
            ],
          }),
        },
      );
      final player = _FakePlayer(_biliTrack);
      await _pumpPlayer(
        tester,
        player: player,
        repository: repository,
        videoRepository: videoRepository,
      );

      await tester.tap(find.byType(CoverImage));
      await tester.pumpAndSettle();

      expect(find.byType(LyricView), findsOneWidget);
      expect(find.text('第一句字幕'), findsOneWidget);
      expect(find.text('第二句字幕'), findsOneWidget);
      expect(repository.fetchCalls, 0);
      expect(videoRepository.documentLans, ['zh-Hans']);
    });

    testWidgets('a Bilibili video without subtitles shows no lyrics', (
      tester,
    ) async {
      await setUpRepository();
      final videoRepository = await _createVideoRepository(tracks: const []);
      final player = _FakePlayer(_biliTrack);
      await _pumpPlayer(
        tester,
        player: player,
        repository: repository,
        videoRepository: videoRepository,
      );

      await tester.tap(find.byType(CoverImage));
      await tester.pumpAndSettle();

      expect(find.byType(LyricView), findsOneWidget);
      expect(find.text('暂无歌词'), findsOneWidget);
      expect(find.byIcon(Icons.subtitles_rounded), findsNothing);
    });

    testWidgets('switching the subtitle language swaps the lyrics', (
      tester,
    ) async {
      await setUpRepository();
      final videoRepository = await _createVideoRepository(
        tracks: const [
          BiliSubtitleTrack(
            lan: 'zh-Hans',
            lanDoc: '中文（简体）',
            url: 'https://example.com/zh.json',
          ),
          BiliSubtitleTrack(
            lan: 'en-US',
            lanDoc: '英语（美国）',
            url: 'https://example.com/en.json',
          ),
        ],
        documents: {
          'zh-Hans': SongLyric.fromBiliSubtitle({
            'body': [
              {'from': 0.0, 'to': 2.0, 'content': '中文歌词'},
            ],
          }),
          'en-US': SongLyric.fromBiliSubtitle({
            'body': [
              {'from': 0.0, 'to': 2.0, 'content': 'English lyric'},
            ],
          }),
        },
      );
      final player = _FakePlayer(_biliTrack);
      await _pumpPlayer(
        tester,
        player: player,
        repository: repository,
        videoRepository: videoRepository,
      );

      await tester.tap(find.byType(CoverImage));
      await tester.pumpAndSettle();
      expect(find.text('中文歌词'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.subtitles_rounded));
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(CheckedPopupMenuItem<String>, '英语（美国）'),
      );
      await tester.pumpAndSettle();

      expect(find.text('English lyric'), findsOneWidget);
      expect(find.text('中文歌词'), findsNothing);

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('settings_bili_subtitle_lan_v1'), 'en-US');
    });

    testWidgets('a remembered language is used automatically on later videos', (
      tester,
    ) async {
      await setUpRepository();
      final videoRepository = await _createVideoRepository(
        tracks: const [
          BiliSubtitleTrack(
            lan: 'zh-Hans',
            lanDoc: '中文（简体）',
            url: 'https://example.com/zh.json',
          ),
          BiliSubtitleTrack(
            lan: 'en-US',
            lanDoc: '英语（美国）',
            url: 'https://example.com/en.json',
          ),
        ],
        documents: {
          'zh-Hans': SongLyric.fromBiliSubtitle({
            'body': [
              {'from': 0.0, 'to': 2.0, 'content': '中文歌词'},
            ],
          }),
          'en-US': SongLyric.fromBiliSubtitle({
            'body': [
              {'from': 0.0, 'to': 2.0, 'content': 'English lyric'},
            ],
          }),
        },
      );
      final player = _FakePlayer(_biliTrack);
      await _pumpPlayer(
        tester,
        player: player,
        repository: repository,
        videoRepository: videoRepository,
        initialPrefs: const {'settings_bili_subtitle_lan_v1': 'en-US'},
      );

      await tester.tap(find.byType(CoverImage));
      await tester.pumpAndSettle();

      expect(find.text('English lyric'), findsOneWidget);
      expect(find.text('中文歌词'), findsNothing);
    });

    testWidgets('a missing remembered language falls back to the default', (
      tester,
    ) async {
      await setUpRepository();
      final videoRepository = await _createVideoRepository(
        tracks: const [
          BiliSubtitleTrack(
            lan: 'zh-Hans',
            lanDoc: '中文（简体）',
            url: 'https://example.com/zh.json',
          ),
          BiliSubtitleTrack(
            lan: 'ja',
            lanDoc: '日语',
            url: 'https://example.com/ja.json',
          ),
        ],
        documents: {
          'zh-Hans': SongLyric.fromBiliSubtitle({
            'body': [
              {'from': 0.0, 'to': 2.0, 'content': '中文歌词'},
            ],
          }),
          'ja': SongLyric.fromBiliSubtitle({
            'body': [
              {'from': 0.0, 'to': 2.0, 'content': '日本語の歌詞'},
            ],
          }),
        },
      );
      final player = _FakePlayer(_biliTrack);
      await _pumpPlayer(
        tester,
        player: player,
        repository: repository,
        videoRepository: videoRepository,
        initialPrefs: const {'settings_bili_subtitle_lan_v1': 'en-US'},
      );

      await tester.tap(find.byType(CoverImage));
      await tester.pumpAndSettle();

      expect(find.text('中文歌词'), findsOneWidget);
      expect(find.text('日本語の歌詞'), findsNothing);
    });

    testWidgets('the subtitle picker is hidden for a single language', (
      tester,
    ) async {
      await setUpRepository();
      final videoRepository = await _createVideoRepository(
        documents: {
          'zh-Hans': SongLyric.fromBiliSubtitle({
            'body': [
              {'from': 0.0, 'to': 2.0, 'content': '中文歌词'},
            ],
          }),
        },
      );
      final player = _FakePlayer(_biliTrack);
      await _pumpPlayer(
        tester,
        player: player,
        repository: repository,
        videoRepository: videoRepository,
      );

      await tester.tap(find.byType(CoverImage));
      await tester.pumpAndSettle();

      expect(find.byType(LyricView), findsOneWidget);
      expect(find.byIcon(Icons.subtitles_rounded), findsNothing);
    });
  });

  group('PlayerPage lyric dragging', () {
    late _FakeRepository repository;
    late StreamController<Duration> positions;

    Future<void> setUpManyLines() async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final client = _RecordingClient(
        (await NeteaseClient.create(prefs)).cookies,
      );
      final lrc = StringBuffer();
      for (var i = 0; i < 40; i++) {
        lrc.writeln('[00:${i.toString().padLeft(2, '0')}.00]第${i + 1}行');
      }
      repository = _FakeRepository(client, SongLyric.parse(lrc: lrc.toString()));
      positions = StreamController<Duration>.broadcast();
      addTearDown(positions.close);
    }

    Finder lyricScroll() => find.descendant(
      of: find.byType(LyricView),
      matching: find.byType(SingleChildScrollView),
    );

    double scrollOffset(WidgetTester tester) =>
        tester.widget<SingleChildScrollView>(lyricScroll()).controller!.offset;

    Future<void> openLyricsAt30s(
      WidgetTester tester, {
      required bool playing,
    }) async {
      final player = _FakePlayer(_neteaseTrack, playing: playing);
      await _pumpPlayer(
        tester,
        player: player,
        repository: repository,
        positions: positions.stream,
      );
      await tester.tap(find.byType(CoverImage));
      await tester.pumpAndSettle();
      positions.add(const Duration(seconds: 30));
      await tester.pumpAndSettle();
    }

    Future<void> dragLyrics(WidgetTester tester, double dy) async {
      final gesture = await tester.startGesture(
        tester.getCenter(lyricScroll()),
      );
      await gesture.moveBy(Offset(0, dy));
      await tester.pump();
      await gesture.moveBy(Offset(0, dy));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
    }

    testWidgets('paused: returns to the highlighted line after dragging', (
      tester,
    ) async {
      await setUpManyLines();
      await openLyricsAt30s(tester, playing: false);
      final revealed = scrollOffset(tester);

      await dragLyrics(tester, 120);
      final dragged = scrollOffset(tester);
      expect(dragged, isNot(closeTo(revealed, 1)));

      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();

      expect(scrollOffset(tester), closeTo(revealed, 1));
    });

    testWidgets('playing: drag pauses following until idle for 3 seconds', (
      tester,
    ) async {
      await setUpManyLines();
      await openLyricsAt30s(tester, playing: true);

      await dragLyrics(tester, 120);
      final dragged = scrollOffset(tester);

      positions.add(const Duration(seconds: 35));
      await tester.pumpAndSettle();
      expect(scrollOffset(tester), closeTo(dragged, 1));

      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(scrollOffset(tester), isNot(closeTo(dragged, 1)));
      final lyricTop = tester.getTopLeft(find.byType(LyricView)).dy;
      final anchorTop = tester.getTopLeft(find.text('第35行')).dy;
      expect((anchorTop - lyricTop).abs(), lessThan(40));
    });
  });
}
