import 'package:flowingpod/core/models/app_update.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

/// Announces [update] and offers to open its download link in the browser.
Future<void> showUpdateDialog(
  BuildContext context, {
  required AppUpdate update,
  required String currentVersion,
}) => showDialog<void>(
  context: context,
  builder: (context) {
    final hasDownload = update.downloadUrl != null;
    return AlertDialog(
      title: Text('发现新版本 ${update.version}'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('当前版本 $currentVersion'),
          if (update.notes.isNotEmpty) ...[
            const SizedBox(height: 12),
            Flexible(
              child: SingleChildScrollView(
                child: Text(
                  update.notes,
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ),
            ),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('稍后'),
        ),
        FilledButton(
          onPressed: () async {
            final messenger = ScaffoldMessenger.of(context);
            Navigator.of(context).pop();
            await _open(
              messenger,
              update.actionUri,
              hasDownload ? '无法打开下载链接' : '无法打开更新页面',
            );
          },
          child: Text(hasDownload ? '下载更新' : '查看详情'),
        ),
      ],
    );
  },
);

Future<void> _open(
  ScaffoldMessengerState messenger,
  Uri uri,
  String failureMessage,
) async {
  var launched = false;
  try {
    launched = await launchUrl(uri, mode: LaunchMode.externalApplication);
  } on Exception {
    launched = false;
  }
  if (!launched) {
    messenger.showSnackBar(SnackBar(content: Text('$failureMessage：$uri')));
  }
}
