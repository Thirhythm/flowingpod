import 'package:flowingpod/core/api/api_exception.dart';
import 'package:flowingpod/core/models/app_update.dart';
import 'package:flowingpod/core/models/update_check_frequency.dart';
import 'package:flowingpod/state/providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// How often the app looks for a newer release, adjustable in 关于.
final NotifierProvider<UpdateFrequencyController, UpdateCheckFrequency>
updateFrequencyProvider =
    NotifierProvider<UpdateFrequencyController, UpdateCheckFrequency>(
      UpdateFrequencyController.new,
    );

class UpdateFrequencyController extends Notifier<UpdateCheckFrequency> {
  @override
  UpdateCheckFrequency build() =>
      ref.watch(settingsRepositoryProvider).loadUpdateFrequency();

  Future<void> setFrequency(UpdateCheckFrequency frequency) async {
    await ref.read(settingsRepositoryProvider).setUpdateFrequency(frequency);
    if (ref.mounted) state = frequency;
  }
}

/// Outcome of the most recent update check.
enum UpdateCheckStatus { idle, checking, upToDate, available, failed }

class UpdateState {
  const UpdateState({
    this.status = UpdateCheckStatus.idle,
    this.update,
    this.error,
  });

  final UpdateCheckStatus status;
  final AppUpdate? update;
  final String? error;
}

final NotifierProvider<UpdateController, UpdateState> updateControllerProvider =
    NotifierProvider<UpdateController, UpdateState>(UpdateController.new);

class UpdateController extends Notifier<UpdateState> {
  @override
  UpdateState build() => const UpdateState();

  /// Queries the release feed once and stores the outcome. Running while a
  /// check is already in flight is a no-op.
  Future<void> checkNow() async {
    if (state.status == UpdateCheckStatus.checking) return;
    state = const UpdateState(status: UpdateCheckStatus.checking);

    final settings = ref.read(settingsRepositoryProvider);
    try {
      final currentVersion = ref.read(packageInfoProvider).version;
      final update = await ref
          .read(updateRepositoryProvider)
          .checkForUpdate(currentVersion: currentVersion);
      await settings.setLastUpdateCheck(DateTime.now());
      if (!ref.mounted) return;
      state = UpdateState(
        status: update == null
            ? UpdateCheckStatus.upToDate
            : UpdateCheckStatus.available,
        update: update,
      );
    } on BiliApiException catch (error) {
      if (!ref.mounted) return;
      state = UpdateState(
        status: UpdateCheckStatus.failed,
        error: error.message,
      );
    }
  }
}
