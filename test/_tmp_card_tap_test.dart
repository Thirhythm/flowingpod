import 'package:flowingpod/core/api/netease_client.dart';
import 'package:flowingpod/core/models/media_track.dart';
import 'package:flowingpod/core/models/netease_user.dart';
import 'package:flowingpod/core/models/player_state.dart';
import 'package:flowingpod/core/models/track_source.dart';
import 'package:flowingpod/data/repositories/netease_repository.dart';
import 'package:flowingpod/features/home/home_page.dart';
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
    user: NeteaseUser(userId: 7, nickname: 'u'),
  );
}

class _FakeFmRepository extends NeteaseRepository {
  _FakeFmRepository(super.client);
  int calls = 0;
  @override
  Future<List<MediaTrack>> fetchPersonalFm() {
    calls++;
    return Future.value([
      for (var i = 1; i <= 10; i++)
        MediaTrack(
          source: TrackSource.netease,
          songId: i,
          title: 's$i',
          artist: 'a',
          cover: '',
          duration: const Duration(minutes: 3),
        ),
    ]);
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final name in ['blank-top-right', 'blank-bottom-left']) {
    testWidgets('tap on $name', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final client = await NeteaseClient.create(prefs);
      final repo = _FakeFmRepository(client);
      final player = _RecordingPlayer();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(prefs),
            authControllerProvider.overrideWith(_SignedOutAuth.new),
            neteaseAuthProvider.overrideWith(_SignedInNeteaseAuth.new),
            neteaseRepositoryProvider.overrideWithValue(repo),
            playerStateProvider.overrideWith(() => player),
          ],
          child: const MaterialApp(home: HomePage()),
        ),
      );
      await tester.pumpAndSettle();
      final title = find.text('私人漫游');
      final tl = tester.getTopLeft(title);
      // Card spans full width minus 16 margins; title top-left at (36, ~).
      final Offset point = name == 'blank-top-right'
          ? Offset(300, tl.dy - 8)
          : Offset(40, tl.dy + 80);
      await tester.tapAt(point);
      await tester.pumpAndSettle();
      expect(repo.calls, 1, reason: 'tap at $point should start radio');
      expect(player.played, isNotNull);
    });
  }
}
