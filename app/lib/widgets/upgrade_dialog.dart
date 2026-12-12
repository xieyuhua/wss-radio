import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../services/upgrade_service.dart';

/// Shows the update prompt. Returns when dismissed. Force updates cannot be
/// dismissed except by updating.
Future<void> showUpgradeDialog(BuildContext context, UpgradeResult r) async {
  if (!r.hasUpdate) return;
  await showDialog<void>(
    context: context,
    barrierDismissible: !r.forceUpdate,
    builder: (ctx) => PopScope(
      canPop: !r.forceUpdate,
      child: AlertDialog(
        title: Text(r.forceUpdate ? '需要更新才能继续使用' : '发现新版本'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('当前版本：${r.currentVersion}'),
            const SizedBox(height: 4),
            Text('最新版本：${r.latestVersion}'),
            if (r.releaseNotes.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text('更新说明', style: Theme.of(ctx).textTheme.titleSmall),
              const SizedBox(height: 4),
              Text(r.releaseNotes),
            ],
          ],
        ),
        actions: [
          if (!r.forceUpdate)
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('稍后')),
          FilledButton(
            onPressed: () async {
              if (r.downloadUrl.isNotEmpty) {
                final uri = Uri.tryParse(r.downloadUrl);
                if (uri != null) {
                  await launchUrl(uri, mode: LaunchMode.externalApplication);
                }
              } else if (!r.forceUpdate) {
                Navigator.pop(ctx);
                return;
              }
              if (r.forceUpdate) return; // stay on dialog for force updates
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: const Text('立即更新'),
          ),
        ],
      ),
    ),
  );
}
