import 'dart:async';

import 'package:flowingpod/core/models/bili_audio_quality.dart';
import 'package:flowingpod/state/player_controller.dart';
import 'package:flowingpod/state/settings_controller.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Bottom sheet listing the fixed Bilibili sound qualities.
///
/// Unlike NetEase, Bilibili streams expose a predictable set of levels, so
/// nothing has to be probed. Choosing a level reloads the playing track at the
/// same position, and weak-network automatic downgrades start again from it.
class BiliQualitySheet extends ConsumerWidget {
  const BiliQualitySheet({super.key});

  static Future<void> show(BuildContext context) => showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    useSafeArea: true,
    builder: (_) => const BiliQualitySheet(),
  );

  Future<void> _select(
    BuildContext context,
    WidgetRef ref,
    BiliAudioQuality quality,
  ) async {
    final previous = ref.read(biliQualityProvider);
    await ref.read(biliQualityProvider.notifier).setQuality(quality);
    if (quality != previous) {
      unawaited(ref.read(playerStateProvider.notifier).reloadForQuality());
    }
    if (context.mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final selected = ref.watch(biliQualityProvider);
    return SafeArea(
      top: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListTile(title: Text('音质', style: theme.textTheme.titleSmall)),
          const Divider(height: 1),
          for (final quality in BiliAudioQuality.values.reversed)
            ListTile(
              title: Text(quality.label),
              trailing: quality == selected
                  ? Icon(Icons.check_rounded, color: theme.colorScheme.primary)
                  : null,
              onTap: () => _select(context, ref, quality),
            ),
        ],
      ),
    );
  }
}
