import 'package:flutter/material.dart';

/// One selectable expert persona.
class AgentRole {
  const AgentRole(this.key, this.name, this.desc, this.icon);
  final String key;
  final String name;
  final String desc;
  final IconData icon;
}

const agentRoles = <AgentRole>[
  AgentRole('analyst', '数据分析专家', '业务数据查询、统计与图表解读',
      Icons.insights_outlined),
  AgentRole('ops', '运维专家', '设备、录音与系统运行状态排查',
      Icons.settings_suggest_outlined),
  AgentRole('admin', '管理专家', '全部工具与知识库的管理视角',
      Icons.verified_user_outlined),
  AgentRole('report', '报告撰写专家', '把数据结论整理成结构清晰的报告',
      Icons.article_outlined),
  AgentRole('finance', '财务分析专家', '收入、成本与对账口径分析',
      Icons.account_balance_outlined),
  AgentRole('product', '产品助手', '产品功能答疑与需求梳理',
      Icons.widgets_outlined),
  AgentRole('support', '客服助手', '常见问题解答与话术建议',
      Icons.support_agent_outlined),
  AgentRole('viewer', '访客模式', '只读问答，不执行敏感操作', Icons.person_outline),
];

AgentRole? agentRoleOf(String key) {
  for (final r in agentRoles) {
    if (r.key == key) return r;
  }
  return null;
}

String agentRoleName(String key) => agentRoleOf(key)?.name ?? '智能助手';

/// Bottom sheet opened from the expert pill above the composer. Only chooses
/// the expert persona; the model is switched from its own pill in the bar.
/// Session creation/history live in the top bar (right "new" and left drawer).
class ComposerSheet extends StatefulWidget {
  const ComposerSheet({
    super.key,
    required this.roleKey,
    required this.onRoleChanged,
  });

  final String roleKey;
  final ValueChanged<String> onRoleChanged;

  @override
  State<ComposerSheet> createState() => _ComposerSheetState();
}

class _ComposerSheetState extends State<ComposerSheet> {
  late String _role = widget.roleKey;

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Yuanbao expert cards: icon chip, name and one-line description,
            // selected item tinted and check-marked.
            _sectionTitle('选择专家'),
            const SizedBox(height: 8),
            ...agentRoles.map((r) => _expertCard(r, primary)),
          ],
        ),
      ),
    );
  }

  Widget _sectionTitle(String text) => Text(text,
      style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600));

  Widget _expertCard(AgentRole r, Color primary) {
    final selected = _role == r.key;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: selected ? primary.withOpacity(0.06) : Colors.white,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () {
            setState(() => _role = r.key);
            widget.onRoleChanged(r.key);
          },
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                  color: selected
                      ? primary.withOpacity(0.35)
                      : const Color(0xFFEDF0F5)),
            ),
            child: Row(
              children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: primary.withOpacity(0.10),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(r.icon, size: 18, color: primary),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(r.name,
                          style: TextStyle(
                              fontSize: 14,
                              fontWeight: selected
                                  ? FontWeight.w600
                                  : FontWeight.w500,
                              color: selected
                                  ? primary
                                  : const Color(0xFF1F2937))),
                      const SizedBox(height: 2),
                      Text(r.desc,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 11.5, color: Colors.grey.shade600)),
                    ],
                  ),
                ),
                if (selected)
                  Icon(Icons.check_circle, size: 18, color: primary),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
