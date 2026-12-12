import 'package:flutter/material.dart';

/// Yuanbao-style landing screen: greeting headline, subtitle and capability
/// cards that seed the composer. Hot questions from the server come first.
class EmptyView extends StatelessWidget {
  const EmptyView({
    super.key,
    required this.hot,
    required this.onPick,
    this.roleName = '智能助手',
  });
  final List<String> hot;
  final ValueChanged<String> onPick;
  final String roleName;

  static const _cards = [
    (
      '数据分析',
      '查录音、看统计，自动生成图表',
      '帮我看下最近的录音统计，用柱状图',
      Icons.bar_chart_outlined,
    ),
    (
      '知识问答',
      '基于知识库回答产品与业务问题',
      '知识库里录音怎么用',
      Icons.menu_book_outlined,
    ),
    (
      '智能总结',
      '长文提炼要点，输出结构化结论',
      '总结一下最近一周的录音内容要点',
      Icons.summarize_outlined,
    ),
    (
      '待办规划',
      '把目标拆成可执行的步骤',
      '帮我规划一下本周的运维检查任务',
      Icons.checklist_outlined,
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;

    return ListView(
      padding: const EdgeInsets.fromLTRB(18, 32, 18, 20),
      children: [
        // Greeting headline, centered like Yuanbao's landing page.
        Text('你好，我是$roleName',
            textAlign: TextAlign.center,
            style: theme.textTheme.headlineSmall
                ?.copyWith(fontWeight: FontWeight.w700)),
        const SizedBox(height: 8),
        Text('可以问知识库，也可以直接分析业务数据',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: Colors.grey.shade600)),
        const SizedBox(height: 28),
        if (hot.isNotEmpty) ...[
          Text('热门问题', style: theme.textTheme.titleSmall),
          const SizedBox(height: 10),
          ...hot.map((q) => _QuestionCard(text: q, onTap: () => onPick(q))),
        ] else
          GridView.count(
            crossAxisCount: 2,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            mainAxisSpacing: 10,
            crossAxisSpacing: 10,
            childAspectRatio: 1.45,
            children: _cards
                .map((c) => _CapabilityCard(
                      title: c.$1,
                      desc: c.$2,
                      icon: c.$4,
                      accent: primary,
                      onTap: () => onPick(c.$3),
                    ))
                .toList(),
          ),
      ],
    );
  }
}

/// White rounded card with an icon chip, title and description.
class _CapabilityCard extends StatelessWidget {
  const _CapabilityCard({
    required this.title,
    required this.desc,
    required this.icon,
    required this.accent,
    required this.onTap,
  });
  final String title;
  final String desc;
  final IconData icon;
  final Color accent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.white,
      borderRadius: BorderRadius.circular(16),
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: const Color(0xFFEDF0F5)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  color: accent.withOpacity(0.10),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(icon, size: 17, color: accent),
              ),
              const Spacer(),
              Text(title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 13.5, fontWeight: FontWeight.w600)),
              const SizedBox(height: 3),
              Text(desc,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                      fontSize: 11, height: 1.35, color: Colors.grey.shade600)),
            ],
          ),
        ),
      ),
    );
  }
}

/// Compact question row used when the server provides hot questions.
class _QuestionCard extends StatelessWidget {
  const _QuestionCard({required this.text, required this.onTap});
  final String text;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: onTap,
          child: Container(
            padding:
                const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: const Color(0xFFEDF0F5)),
            ),
            child: Row(
              children: [
                const Icon(Icons.north_east,
                    size: 16, color: Color(0xFF2563EB)),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(text,
                      style: const TextStyle(
                          fontSize: 13.5, color: Color(0xFF334155))),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
