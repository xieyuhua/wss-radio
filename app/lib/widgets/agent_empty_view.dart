import 'package:flutter/material.dart';

class EmptyView extends StatelessWidget {
  const EmptyView({super.key, required this.hot, required this.onPick});
  final List<String> hot;
  final ValueChanged<String> onPick;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 48, 20, 20),
      children: [
        // Icon must be centered and size-bounded, otherwise it stretches to
        // fill the row width and renders as a large grey block.
        Center(
          child: Container(
            width: 72,
            height: 72,
            decoration: BoxDecoration(
              color: theme.colorScheme.primaryContainer.withOpacity(0.6),
              shape: BoxShape.circle,
            ),
            child: Icon(Icons.auto_awesome,
                size: 36, color: theme.colorScheme.primary),
          ),
        ),
        const SizedBox(height: 16),
        Text('智能助手',
            textAlign: TextAlign.center,
            style: theme.textTheme.titleMedium
                ?.copyWith(fontWeight: FontWeight.w600)),
        const SizedBox(height: 6),
        Text('可以问知识库，也可以直接分析业务数据',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: Colors.grey.shade600)),
        if (hot.isNotEmpty) ...[
          const SizedBox(height: 32),
          Text('热门问题', style: theme.textTheme.titleSmall),
          const SizedBox(height: 10),
          ...hot.map((q) => Card(
                margin: const EdgeInsets.only(bottom: 8),
                child: ListTile(
                  dense: true,
                  leading: const Icon(Icons.north_east, size: 16),
                  title: Text(q, style: const TextStyle(fontSize: 13)),
                  onTap: () => onPick(q),
                ),
              )),
        ] else ...[
          const SizedBox(height: 32),
          _HintChip(
            text: '试试：帮我看下最近的录音统计，用柱状图',
            onTap: () => onPick('帮我看下最近的录音统计，用柱状图'),
          ),
          _HintChip(
            text: '试试：知识库里录音怎么用',
            onTap: () => onPick('知识库里录音怎么用'),
          ),
        ],
      ],
    );
  }
}

/// A tappable example prompt shown when there are no hot questions.
class _HintChip extends StatelessWidget {
  const _HintChip({required this.text, required this.onTap});
  final String text;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: const Color(0xFFF1F5F9),
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                const Icon(Icons.lightbulb_outline, size: 16, color: Colors.amber),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(text,
                      style: TextStyle(
                          fontSize: 12.5, color: Colors.grey.shade700)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
