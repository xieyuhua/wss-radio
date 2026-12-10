import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/push_service.dart';

/// Shows the full push content (title + body), with jump-to-target and copy.
/// List rows are truncated, so this is where the complete text lives.
class MessageDetailPage extends StatelessWidget {
  const MessageDetailPage({super.key, required this.message});

  final PushMessage message;

  @override
  Widget build(BuildContext context) {
    final t = message.createdAt;
    final time =
        '${t.year}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')} '
        '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

    return Scaffold(
      appBar: AppBar(
        title: const Text('消息详情'),
        actions: [
          IconButton(
            tooltip: '复制内容',
            icon: const Icon(Icons.copy),
            onPressed: () {
              Clipboard.setData(ClipboardData(text: '${message.title}\n\n${message.body}'));
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('已复制到剪贴板')),
              );
            },
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          Text(
            message.title,
            style: Theme.of(context)
                .textTheme
                .titleLarge
                ?.copyWith(fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          Text(time, style: TextStyle(fontSize: 12, color: Colors.grey.shade500)),
          const SizedBox(height: 20),
          if (message.body.isNotEmpty)
            SelectableText(
              message.body,
              style: const TextStyle(fontSize: 15, height: 1.6),
            )
          else
            Text('（无正文）', style: TextStyle(color: Colors.grey.shade500)),
          const SizedBox(height: 32),
          if (message.targetScreen == 'player' && message.targetId.isNotEmpty)
            FilledButton.icon(
              onPressed: () => Navigator.of(context).pop('player'),
              icon: const Icon(Icons.play_arrow),
              label: const Text('打开对应录音'),
            ),
          if (message.targetScreen == 'recordings')
            OutlinedButton.icon(
              onPressed: () => Navigator.of(context).pop('recordings'),
              icon: const Icon(Icons.mic),
              label: const Text('去我的录音'),
            ),
        ],
      ),
    );
  }
}
