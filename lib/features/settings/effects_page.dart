import 'dart:math' as math;

import 'package:flowingpod/core/models/equalizer_capabilities.dart';
import 'package:flowingpod/core/models/equalizer_preset.dart';
import 'package:flowingpod/core/utils/formatters.dart';
import 'package:flowingpod/state/effects_controller.dart';
import 'package:flowingpod/widgets/section_header.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Loudness enhancer gain offered by the UI, in decibels.
const double _maxLoudnessGain = 10.0;

/// 均衡器: equalizer presets, per-band gains and loudness enhancer.
class EffectsPage extends ConsumerWidget {
  const EffectsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(effectsControllerProvider);
    final controller = ref.read(effectsControllerProvider.notifier);
    final settings = state.settings;

    return Scaffold(
      appBar: AppBar(
        title: const Text('均衡器'),
        actions: [
          IconButton(
            tooltip: '恢复默认',
            icon: const Icon(Icons.restart_alt_rounded),
            onPressed: controller.reset,
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          SwitchListTile(
            secondary: const Icon(Icons.equalizer_rounded),
            title: const Text('启用均衡器'),
            value: settings.equalizerEnabled,
            onChanged: controller.setEqualizerEnabled,
          ),
          const Divider(height: 1),
          const SectionHeader(title: '预设', action: null),
          _PresetPicker(
            selectedId: settings.presetId,
            enabled: settings.equalizerEnabled,
            onSelected: controller.selectPreset,
          ),
          SectionHeader(title: '频段', action: null),
          _BandEditor(
            capabilities: state.bandLayout,
            gains: state.bandGains,
            enabled: settings.equalizerEnabled,
            onChanged: controller.setBandGain,
          ),
          SwitchListTile(
            secondary: const Icon(Icons.shield_outlined),
            title: const Text('自动预增益'),
            subtitle: Text(
              settings.headroomEnabled
                  ? '按曲线峰值自动衰减（当前 ${Formatters.decibels(state.preampDecibels)}），避免强增益造成失真'
                  : '已关闭，提升频段时可能出现削波失真',
            ),
            value: settings.headroomEnabled,
            onChanged: controller.setHeadroomEnabled,
          ),
          SwitchListTile(
            secondary: const Icon(Icons.volume_up_rounded),
            title: const Text('响度增强'),
            value: settings.loudnessEnabled,
            onChanged: controller.setLoudnessEnabled,
          ),
          _LoudnessSlider(
            gain: settings.loudnessGain.clamp(0.0, _maxLoudnessGain).toDouble(),
            enabled: settings.loudnessEnabled,
            onChanged: controller.setLoudnessGain,
          ),
        ],
      ),
    );
  }
}

class _PresetPicker extends StatelessWidget {
  const _PresetPicker({
    required this.selectedId,
    required this.enabled,
    required this.onSelected,
  });

  final String selectedId;
  final bool enabled;
  final ValueChanged<String> onSelected;

  @override
  Widget build(BuildContext context) {
    final presets = [...EqualizerPreset.values, EqualizerPreset.custom];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final preset in presets)
            ChoiceChip(
              label: Text(preset.label),
              selected: preset.id == selectedId,
              // `自定义` only reflects hand-edited bands, so it is never tappable.
              onSelected: !enabled || preset.isCustom
                  ? null
                  : (_) => onSelected(preset.id),
            ),
        ],
      ),
    );
  }
}

class _BandEditor extends StatelessWidget {
  const _BandEditor({
    required this.capabilities,
    required this.gains,
    required this.enabled,
    required this.onChanged,
  });

  final EqualizerCapabilities capabilities;
  final List<double> gains;
  final bool enabled;
  final void Function(int index, double gain) onChanged;

  @override
  Widget build(BuildContext context) {
    final labelStyle = Theme.of(context).textTheme.labelSmall
        ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant);
    // Five bands spread over the full width; a ten-band layout gets a
    // scrollable editor so each slider keeps a usable size.
    const minBandWidth = 48.0;
    const sliderGap = 8.0;
    return LayoutBuilder(
      builder: (context, constraints) {
        final bandWidth = math.max(
          minBandWidth,
          constraints.maxWidth / capabilities.bands.length,
        );
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SizedBox(
            width: bandWidth * capabilities.bands.length,
            height: 240,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (index, band) in capabilities.bands.indexed)
                  SizedBox(
                    width: bandWidth,
                    child: Column(
                      children: [
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: sliderGap / 2,
                            ),
                            child: RotatedBox(
                              quarterTurns: 3,
                              child: Slider(
                                min: capabilities.minDecibels,
                                max: capabilities.maxDecibels,
                                // Half-decibel steps keep the labels readable.
                                divisions:
                                    ((capabilities.maxDecibels -
                                                capabilities.minDecibels) *
                                            2)
                                        .round(),
                                label: Formatters.decibels(gains[index]),
                                value: gains[index],
                                onChanged: enabled
                                    ? (gain) => onChanged(index, gain)
                                    : null,
                              ),
                            ),
                          ),
                        ),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            Formatters.frequency(band.centerFrequency),
                            style: labelStyle,
                          ),
                        ),
                        FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Text(
                            Formatters.decibels(gains[index]),
                            style: labelStyle,
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _LoudnessSlider extends StatelessWidget {
  const _LoudnessSlider({
    required this.gain,
    required this.enabled,
    required this.onChanged,
  });

  final double gain;
  final bool enabled;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: [
          const Text('增益'),
          Expanded(
            child: Slider(
              min: 0,
              max: _maxLoudnessGain,
              divisions: (_maxLoudnessGain * 2).round(),
              label: Formatters.decibels(gain),
              value: gain,
              onChanged: enabled ? onChanged : null,
            ),
          ),
          SizedBox(
            width: 56,
            child: Text(
              Formatters.decibels(gain),
              textAlign: TextAlign.end,
              style: Theme.of(context).textTheme.labelSmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
