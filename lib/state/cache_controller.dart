import 'package:flowingpod/data/repositories/settings_repository.dart';
import 'package:flowingpod/state/providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Playback cache usage and its configured limit.
class AudioCacheStatus {
  const AudioCacheStatus({required this.usedBytes, required this.limitMb});

  final int usedBytes;
  final int limitMb;
}

final AsyncNotifierProvider<AudioCacheController, AudioCacheStatus>
audioCacheStatusProvider =
    AsyncNotifierProvider.autoDispose<AudioCacheController, AudioCacheStatus>(
      AudioCacheController.new,
    );

class AudioCacheController extends AsyncNotifier<AudioCacheStatus> {
  @override
  Future<AudioCacheStatus> build() async {
    final cache = ref.watch(audioCacheProvider);
    final limitMb = ref
        .watch(settingsRepositoryProvider)
        .loadAudioCacheLimitMb();
    return AudioCacheStatus(usedBytes: await cache.usage(), limitMb: limitMb);
  }

  Future<void> setLimitMb(int limitMb) async {
    final value = limitMb.clamp(
      SettingsRepository.minAudioCacheLimitMb,
      SettingsRepository.maxAudioCacheLimitMb,
    );
    final repository = ref.read(settingsRepositoryProvider);
    final cache = ref.read(audioCacheProvider);
    await repository.setAudioCacheLimitMb(value);
    await cache.prune();
    if (!ref.mounted) return;
    state = AsyncData(
      AudioCacheStatus(usedBytes: await cache.usage(), limitMb: value),
    );
  }

  Future<void> clear() async {
    final cache = ref.read(audioCacheProvider);
    await cache.clear();
    if (!ref.mounted) return;
    state = AsyncData(
      AudioCacheStatus(
        usedBytes: await cache.usage(),
        limitMb: ref.read(settingsRepositoryProvider).loadAudioCacheLimitMb(),
      ),
    );
  }
}
