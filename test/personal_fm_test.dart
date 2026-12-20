import 'dart:async';

import 'package:flowingpod/core/api/api_exception.dart';
import 'package:flowingpod/core/api/netease_client.dart';
import 'package:flowingpod/core/models/media_track.dart';
import 'package:flowingpod/core/models/netease_user.dart';
import 'package:flowingpod/core/models/player_state.dart';
import 'package:flowingpod/core/models/track_source.dart';
import 'package:flowingpod/data/repositories/netease_repository.dart';
import 'package:flowingpod/data/services/player_service.dart';
import 'package:flowingpod/state/netease_auth_controller.dart';
import 'package:flowingpod/state/personal_fm_controller.dart';
import 'package:flowingpod/state/player_controller.dart';
import 'package:flowingpod/state/providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Records requests and answers them with a canned JSON body.
class _RecordingClient extends NeteaseClient {
  _RecordingClient(super.cookies);

  final List<String> paths = [];
  bool requireLogin = false;
  Map<String, dynamic> response = const {'code': 200, 'data': []};

  @override
  Future<Map<String, dynamic>> request(
    String path, {
    Map<String, Object?> data = const {},
    bool requireLogin = false,
  }) async {
    paths.add(path);
    this.requireLogin = requireLogin;
    return response;
  }
}

class _SignedInAuth extends NeteaseAuthController {
  @override
  NeteaseAuthState build() => const NeteaseAuthState(
    initialized: true,
    user: NeteaseUser(userId: 7, nickname: '漫游用户'),
  );
}

class _SignedOutAuth extends NeteaseAuthController {
  @override
  NeteaseAuthState build() => const NeteaseAuthState(initialized: true);
}

/// Signed-in auth state that the test can end while a request is in flight.
class _SwitchableAuth extends NeteaseAuthController {
  @override
  NeteaseAuthState build() => const NeteaseAuthState(
    initialized: true,
    user: NeteaseUser(userId: 7, nickname: '漫游用户'),
  );

  void signOut() => state = const NeteaseAuthState(initialized: true);
}

/// Records the queue commands without touching the audio engine.
class _RecordingPlayer extends PlayerController {
  final List<List<MediaTrack>> played = [];
  final List<List<MediaTrack>> appended = [];

  PlayerState _current = const PlayerState();

  @override
  PlayerState build() => _current;

  void _set(PlayerState next) {
    _current = next;
    state = next;
  }

  @override
  Future<void> playTracks(List<MediaTrack> tracks, {int startIndex = 0}) async {
    played.add(tracks);
    _set(
      PlayerState(
        queue: tracks,
        currentIndex: startIndex,
        playing: true,
        duration: tracks[startIndex].duration,
      ),
    );
  }

  @override
  Future<void> appendTracks(List<MediaTrack> tracks) async {
    appended.add(tracks);
    _set(
      PlayerState(
        queue: [..._current.queue, ...tracks],
        currentIndex: _current.currentIndex,
        playing: true,
        duration: _current.duration,
      ),
    );
  }

  void advance() => _set(
    PlayerState(
      queue: _current.queue,
      currentIndex: _current.currentIndex + 1,
      playing: true,
      duration: _current.duration,
    ),
  );
}

class _FakeRepository extends NeteaseRepository {
  _FakeRepository(super.client);

  /// Batches handed out in order; an [Object] entry is thrown instead.
  final List<Object> batches = [];
  int fetchCalls = 0;

  /// When set, the next fetch waits for it before using [batches].
  Completer<void>? gate;

  @override
  Future<List<MediaTrack>> fetchPersonalFm() async {
    fetchCalls++;
    final pending = gate;
    if (pending != null) {
      gate = null;
      await pending.future;
    }
    if (batches.isEmpty) return const [];
    final next = batches.removeAt(0);
    if (next is List<MediaTrack>) return next;
    throw next;
  }
}

MediaTrack _song(int id) => MediaTrack(
  source: TrackSource.netease,
  songId: id,
  title: '漫游歌曲$id',
  artist: '歌手$id',
  cover: '',
  duration: const Duration(minutes: 3),
);

List<MediaTrack> _batch(int first, [int count = 3]) => [
  for (var offset = 0; offset < count; offset++) _song(first + offset),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('NeteaseRepository.fetchPersonalFm', () {
    late _RecordingClient client;
    late NeteaseRepository repository;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      client = _RecordingClient((await NeteaseClient.create(prefs)).cookies);
      repository = NeteaseRepository(client);
    });

    test('requests the personal FM route and maps the songs', () async {
      client.response = {
        'code': 200,
        'data': [
          {
            'id': 101,
            'name': '第一首',
            'ar': [
              {'name': '歌手A'},
              {'name': '歌手B'},
            ],
            'al': {'picUrl': 'https://p1.music.126.net/cover.jpg'},
            'dt': 215000,
            'fee': 1,
          },
          {'id': 0, 'name': '无效条目'},
        ],
      };

      final tracks = await repository.fetchPersonalFm();

      expect(client.paths, ['/v1/radio/get']);
      expect(client.requireLogin, isTrue);
      expect(tracks, hasLength(1));
      final track = tracks.single;
      expect(track.source, TrackSource.netease);
      expect(track.songId, 101);
      expect(track.title, '第一首');
      expect(track.artist, '歌手A / 歌手B');
      expect(track.cover, 'https://p1.music.126.net/cover.jpg');
      expect(track.duration, const Duration(milliseconds: 215000));
      expect(track.vip, isTrue);
    });

    test('surfaces the API error when the account is rejected', () async {
      client.response = {'code': 301};

      expect(
        repository.fetchPersonalFm,
        throwsA(isA<BiliApiException>().having((e) => e.code, 'code', 301)),
      );
    });
  });

  group('planAppendTracks', () {
    test('keeps the order and skips songs already queued', () {
      final result = planAppendTracks(
        [_song(1), _song(2)],
        [_song(2), _song(3), _song(3), _song(4)],
      );

      expect(result.map((track) => track.songId), [3, 4]);
    });

    test('returns an empty list when every song is already queued', () {
      expect(
        planAppendTracks([_song(1), _song(2)], [_song(1), _song(2)]),
        isEmpty,
      );
    });
  });

  group('PersonalFmController', () {
    late SharedPreferences prefs;
    late NeteaseClient baseClient;
    late _FakeRepository repository;
    late _RecordingPlayer player;

    Future<ProviderContainer> createContainer({
      NeteaseAuthController? auth,
      _FakeRepository? repo,
    }) async {
      final container = ProviderContainer(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          neteaseRepositoryProvider.overrideWithValue(repo ?? repository),
          neteaseAuthProvider.overrideWith(
            auth == null ? _SignedInAuth.new : () => auth,
          ),
          playerStateProvider.overrideWith(() => player),
        ],
      );
      addTearDown(container.dispose);
      return container;
    }

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      prefs = await SharedPreferences.getInstance();
      baseClient = await NeteaseClient.create(prefs);
      repository = _FakeRepository(baseClient);
      player = _RecordingPlayer();
    });

    test(
      'starts the radio with the first batch and replaces the queue',
      () async {
        repository.batches.add(_batch(1));
        final container = await createContainer();
        final controller = container.read(personalFmProvider.notifier);

        final started = await controller.start();

        expect(started, isTrue);
        expect(repository.fetchCalls, 1);
        expect(player.played, hasLength(1));
        expect(player.played.single.map((t) => t.songId), [1, 2, 3]);
        expect(player.appended, isEmpty);
        expect(container.read(personalFmProvider).starting, isFalse);
        expect(container.read(personalFmProvider).error, isNull);
      },
    );

    test(
      'does not start when signed out and keeps the error state on failure',
      () async {
        final signedOut = await createContainer(auth: _SignedOutAuth());
        expect(
          await signedOut.read(personalFmProvider.notifier).start(),
          isFalse,
        );
        expect(repository.fetchCalls, 0);

        repository.batches.add(
          const BiliApiException(code: -1, message: '网络连接失败，请检查网络设置'),
        );
        final container = await createContainer();
        final controller = container.read(personalFmProvider.notifier);

        expect(await controller.start(), isFalse);
        expect(container.read(personalFmProvider).error, '网络连接失败，请检查网络设置');
        expect(container.read(personalFmProvider).starting, isFalse);
        expect(player.played, isEmpty);
      },
    );

    test('reports an empty batch instead of starting a silent queue', () async {
      repository.batches.add(<MediaTrack>[]);
      final container = await createContainer();
      final controller = container.read(personalFmProvider.notifier);

      expect(await controller.start(), isFalse);
      expect(container.read(personalFmProvider).error, isNotEmpty);
      expect(player.played, isEmpty);
    });

    test('only accepts one start at a time', () async {
      final gate = Completer<void>();
      repository.gate = gate;
      repository.batches.add(_batch(1));
      final container = await createContainer();
      final controller = container.read(personalFmProvider.notifier);

      final first = controller.start();
      await Future<void>.delayed(Duration.zero);
      expect(container.read(personalFmProvider).starting, isTrue);
      expect(await controller.start(), isFalse);
      gate.complete();
      expect(await first, isTrue);
      expect(repository.fetchCalls, 1);
      expect(player.played, hasLength(1));
    });

    test(
      'fetches the next batch only when the first is about to run out',
      () async {
        repository.batches
          ..add(_batch(1))
          ..add(_batch(4));
        final container = await createContainer();
        await container.read(personalFmProvider.notifier).start();
        expect(repository.fetchCalls, 1);

        // The second song starts: one song remains queued, so the next batch is
        // requested and appended without replacing the queue.
        player.advance();
        await Future<void>.delayed(Duration.zero);
        await Future<void>.delayed(Duration.zero);

        expect(repository.fetchCalls, 2);
        expect(player.played, hasLength(1));
        expect(player.appended, hasLength(1));
        expect(player.appended.single.map((t) => t.songId), [4, 5, 6]);
        expect(container.read(playerStateProvider).queue, hasLength(6));

        // The appended songs do not immediately trigger another fetch.
        await Future<void>.delayed(Duration.zero);
        expect(repository.fetchCalls, 2);
      },
    );

    test(
      'skips duplicates and retries until the batch adds new songs',
      () async {
        repository.batches
          ..add(_batch(1))
          ..add(_batch(1))
          ..add([_song(3), _song(4), _song(4)]);
        final container = await createContainer();
        await container.read(personalFmProvider.notifier).start();

        player.advance();
        await Future<void>.delayed(Duration.zero);
        await Future<void>.delayed(Duration.zero);

        expect(repository.fetchCalls, 3);
        expect(player.appended.single.map((t) => t.songId), [4]);
        expect(container.read(playerStateProvider).queue.map((t) => t.songId), [
          1,
          2,
          3,
          4,
        ]);
      },
    );

    test(
      'a failed refill keeps playing and the next song change retries',
      () async {
        repository.batches
          ..add(_batch(1))
          ..add(const BiliApiException(code: -1, message: '网络异常'))
          ..add(_batch(4));
        final container = await createContainer();
        await container.read(personalFmProvider.notifier).start();

        player.advance();
        await Future<void>.delayed(Duration.zero);
        await Future<void>.delayed(Duration.zero);
        expect(repository.fetchCalls, 2);
        expect(player.appended, isEmpty);
        expect(container.read(playerStateProvider).queue, hasLength(3));
        expect(container.read(playerStateProvider).currentTrack?.songId, 2);

        player.advance();
        await Future<void>.delayed(Duration.zero);
        await Future<void>.delayed(Duration.zero);
        expect(repository.fetchCalls, 3);
        expect(player.appended.single.map((t) => t.songId), [4, 5, 6]);
      },
    );

    test(
      'a refill in flight does not touch a queue the user replaced',
      () async {
        final gate = Completer<void>();
        repository.batches
          ..add(_batch(1))
          ..add(_batch(4));
        final container = await createContainer();
        await container.read(personalFmProvider.notifier).start();

        repository.gate = gate;
        player.advance();
        await Future<void>.delayed(Duration.zero);
        expect(repository.fetchCalls, 2);

        // The user starts another playlist while the radio refill is pending.
        await player.playTracks([_song(99)]);
        gate.complete();
        await Future<void>.delayed(Duration.zero);
        await Future<void>.delayed(Duration.zero);

        expect(player.appended, isEmpty);
        expect(container.read(playerStateProvider).queue.map((t) => t.songId), [
          99,
        ]);

        // Moving within the new queue must not resurrect the old session.
        await Future<void>.delayed(Duration.zero);
        expect(player.appended, isEmpty);
      },
    );

    test('signing out while a start is in flight drops its result', () async {
      final gate = Completer<void>();
      repository.gate = gate;
      repository.batches.add(_batch(1));
      final auth = _SwitchableAuth();
      final container = await createContainer(auth: auth);
      final controller = container.read(personalFmProvider.notifier);

      final pending = controller.start();
      await Future<void>.delayed(Duration.zero);
      auth.signOut();
      gate.complete();

      expect(await pending, isFalse);
      expect(player.played, isEmpty);
      expect(container.read(personalFmProvider).starting, isFalse);
    });

    test('starting a new session replaces the previous radio', () async {
      repository.batches
        ..add(_batch(1))
        ..add(_batch(10));
      final container = await createContainer();
      final controller = container.read(personalFmProvider.notifier);

      await controller.start();
      await controller.start();

      expect(player.played, hasLength(2));
      expect(player.played.last.map((t) => t.songId), [10, 11, 12]);
      expect(container.read(playerStateProvider).queue, hasLength(3));
    });
  });
}
