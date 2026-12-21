import 'package:flowingpod/core/api/bili_client.dart';
import 'package:flowingpod/core/api/netease_client.dart';
import 'package:flowingpod/data/repositories/auth_repository.dart';
import 'package:flowingpod/data/repositories/fav_repository.dart';
import 'package:flowingpod/data/repositories/history_repository.dart';
import 'package:flowingpod/data/repositories/local_history_repository.dart';
import 'package:flowingpod/data/repositories/local_playlist_repository.dart';
import 'package:flowingpod/data/repositories/local_recent_playlists_repository.dart';
import 'package:flowingpod/data/repositories/local_search_history_repository.dart';
import 'package:flowingpod/data/repositories/netease_repository.dart';
import 'package:flowingpod/data/repositories/search_repository.dart';
import 'package:flowingpod/data/repositories/settings_repository.dart';
import 'package:flowingpod/data/repositories/update_repository.dart';
import 'package:flowingpod/data/repositories/video_repository.dart';
import 'package:flowingpod/data/services/audio_cache.dart';
import 'package:flowingpod/data/services/audio_effects.dart';
import 'package:flowingpod/data/services/download_service.dart';
import 'package:flowingpod/data/services/player_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The three providers below are overridden in `main()` once the asynchronous
/// bootstrap (cookie jar, audio service) has finished.

final Provider<BiliClient> biliClientProvider = Provider<BiliClient>(
  (ref) => throw StateError('biliClientProvider must be overridden in main()'),
);

/// NetEase API client; created in `main()` after the encrypted cookie jar has
/// been loaded, so the audio service and the UI share the same session.
final Provider<NeteaseClient> neteaseClientProvider = Provider<NeteaseClient>(
  (ref) => throw StateError('neteaseClientProvider must be overridden in main()'),
);

final Provider<SharedPreferences> sharedPreferencesProvider =
    Provider<SharedPreferences>(
      (ref) => throw StateError(
        'sharedPreferencesProvider must be overridden in main()',
      ),
    );

final Provider<BiliAudioService> audioServiceProvider =
    Provider<BiliAudioService>(
      (ref) => throw StateError('audioServiceProvider must be overridden'),
    );

/// Installed package metadata; loaded in `main()` so the version is available
/// synchronously to the UI and the update check.
final Provider<PackageInfo> packageInfoProvider = Provider<PackageInfo>(
  (ref) => throw StateError('packageInfoProvider must be overridden in main()'),
);

/// Sound-effect surface of the audio service, split out so tests can fake the
/// engine without constructing a real [BiliAudioService].
final Provider<AudioEffects> audioEffectsProvider = Provider<AudioEffects>(
  (ref) => ref.watch(audioServiceProvider),
);

// --- Repositories ---------------------------------------------------------

final Provider<AuthRepository> authRepositoryProvider =
    Provider<AuthRepository>(
      (ref) => AuthRepository(ref.watch(biliClientProvider)),
    );

final Provider<VideoRepository> videoRepositoryProvider =
    Provider<VideoRepository>(
      (ref) => VideoRepository(ref.watch(biliClientProvider)),
    );

final Provider<SearchRepository> searchRepositoryProvider =
    Provider<SearchRepository>(
      (ref) => SearchRepository(ref.watch(biliClientProvider)),
    );

final Provider<FavRepository> favRepositoryProvider = Provider<FavRepository>(
  (ref) => FavRepository(ref.watch(biliClientProvider)),
);

final Provider<HistoryRepository> historyRepositoryProvider =
    Provider<HistoryRepository>(
      (ref) => HistoryRepository(ref.watch(biliClientProvider)),
    );

final Provider<NeteaseRepository> neteaseRepositoryProvider =
    Provider<NeteaseRepository>(
      (ref) => NeteaseRepository(ref.watch(neteaseClientProvider)),
    );

/// Resolves and saves downloadable audio files.
final Provider<DownloadService> downloadServiceProvider =
    Provider<DownloadService>(
      (ref) => DownloadService(
        ref.watch(videoRepositoryProvider),
        ref.watch(neteaseRepositoryProvider),
      ),
    );

/// Playback cache shared by the audio service and the settings page.
final Provider<AudioCache> audioCacheProvider = Provider<AudioCache>(
  (ref) => AudioCache(ref.watch(sharedPreferencesProvider)),
);

/// On-device play history, used while no Bilibili session is active.
final Provider<LocalHistoryRepository> localHistoryRepositoryProvider =
    Provider<LocalHistoryRepository>(
      (ref) => LocalHistoryRepository(ref.watch(sharedPreferencesProvider)),
    );

/// On-device record of the playlists played from.
final Provider<LocalRecentPlaylistsRepository>
localRecentPlaylistsRepositoryProvider =
    Provider<LocalRecentPlaylistsRepository>(
      (ref) => LocalRecentPlaylistsRepository(
        ref.watch(sharedPreferencesProvider),
      ),
    );

/// On-device search keywords submitted from the search page.
final Provider<LocalSearchHistoryRepository>
localSearchHistoryRepositoryProvider =
    Provider<LocalSearchHistoryRepository>(
      (ref) => LocalSearchHistoryRepository(
        ref.watch(sharedPreferencesProvider),
      ),
    );

/// On-device playlists, including the built-in 我喜欢的音乐.
final Provider<LocalPlaylistRepository> localPlaylistRepositoryProvider =
    Provider<LocalPlaylistRepository>(
      (ref) => LocalPlaylistRepository(ref.watch(sharedPreferencesProvider)),
    );

/// On-device app preferences.
final Provider<SettingsRepository> settingsRepositoryProvider =
    Provider<SettingsRepository>(
      (ref) => SettingsRepository(ref.watch(sharedPreferencesProvider)),
    );

/// Reads the project's GitCode release feed for update checks.
final Provider<UpdateRepository> updateRepositoryProvider =
    Provider<UpdateRepository>((ref) => UpdateRepository());
