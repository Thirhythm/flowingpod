import 'package:flowingpod/core/models/update_check_frequency.dart';
import 'package:flowingpod/state/providers.dart';
import 'package:flowingpod/state/update_controller.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

/// App information, update checking and the open source repository.
class AboutPage extends ConsumerWidget {
  const AboutPage({super.key});

  static const String developerName = 'Thirhythm';
  static const String developerUrl = 'https://github.com/Thirhythm';
  static const String repositoryUrl = 'https://gitcode.com/Thirhythm/flowingpod';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final version = ref.watch(packageInfoProvider).version;
    final updateState = ref.watch(updateControllerProvider);
    final frequency = ref.watch(updateFrequencyProvider);
    final checking = updateState.status == UpdateCheckStatus.checking;

    return Scaffold(
      appBar: AppBar(title: const Text('关于')),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          ListTile(
            title: const Text('FlowingPod'),
            subtitle: Text('版本 $version'),
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.system_update_rounded),
            title: const Text('检查更新'),
            subtitle: Text(_checkSubtitle(updateState, version)),
            trailing: checking
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.chevron_right_rounded),
            onTap: checking
                ? null
                : () => _checkForUpdate(context, ref),
          ),
          const Divider(height: 1),
          ListTile(
            leading: const Icon(Icons.sync_rounded),
            title: const Text('自动检查更新'),
            trailing: DropdownButtonHideUnderline(
              child: DropdownButton<UpdateCheckFrequency>(
                value: frequency,
                borderRadius: BorderRadius.circular(12),
                onChanged: (value) {
                  if (value != null) {
                    ref
                        .read(updateFrequencyProvider.notifier)
                        .setFrequency(value);
                  }
                },
                items: [
                  for (final option in UpdateCheckFrequency.values)
                    DropdownMenuItem<UpdateCheckFrequency>(
                      value: option,
                      child: Text(option.label),
                    ),
                ],
              ),
            ),
          ),
          const Divider(height: 1),
          _LinkTile(
            icon: Icons.person_outline_rounded,
            title: '开发者',
            subtitle: developerName,
            url: developerUrl,
          ),
          const ListTile(
            leading: Icon(Icons.gavel_outlined),
            title: Text('开源协议'),
            subtitle: Text('GPLv3'),
          ),
          _LinkTile(
            icon: Icons.code_rounded,
            title: '开源仓库',
            subtitle: 'https://github.com/Thirhythm/flowingpod',
            url: 'https://github.com/Thirhythm/flowingpod',
          ),
        ],
      ),
    );
  }

  String _checkSubtitle(UpdateState state, String version) {
    switch (state.status) {
      case UpdateCheckStatus.checking:
        return '正在检查…';
      case UpdateCheckStatus.upToDate:
        return '已是最新版本';
      case UpdateCheckStatus.available:
        return '发现新版本 ${state.update?.version}';
      case UpdateCheckStatus.failed:
        return state.error ?? '检查更新失败';
      case UpdateCheckStatus.idle:
        return '检查应用是否有新版本';
    }
  }

  Future<void> _checkForUpdate(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.of(context);
    await ref.read(updateControllerProvider.notifier).checkNow();
    final result = ref.read(updateControllerProvider);
    switch (result.status) {
      case UpdateCheckStatus.upToDate:
        messenger.showSnackBar(const SnackBar(content: Text('已是最新版本')));
      case UpdateCheckStatus.failed:
        messenger.showSnackBar(
          SnackBar(content: Text(result.error ?? '检查更新失败')),
        );
      // A newer version is announced by the update prompt instead.
      case UpdateCheckStatus.available:
      case UpdateCheckStatus.checking:
      case UpdateCheckStatus.idle:
        break;
    }
  }
}

/// List row that hands its [url] to the system browser.
class _LinkTile extends StatelessWidget {
  const _LinkTile({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.url,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final String url;

  @override
  Widget build(BuildContext context) => ListTile(
    leading: Icon(icon),
    title: Text(title),
    subtitle: Text(subtitle, maxLines: 1, overflow: TextOverflow.ellipsis),
    trailing: const Icon(Icons.open_in_new_rounded, size: 18),
    onTap: () => _open(context, url),
  );

  Future<void> _open(BuildContext context, String url) async {
    final messenger = ScaffoldMessenger.of(context);
    var launched = false;
    try {
      launched = await launchUrl(
        Uri.parse(url),
        mode: LaunchMode.externalApplication,
      );
    } on Exception {
      launched = false;
    }
    if (!launched && context.mounted) {
      messenger.showSnackBar(SnackBar(content: Text('无法打开链接：$url')));
    }
  }
}
