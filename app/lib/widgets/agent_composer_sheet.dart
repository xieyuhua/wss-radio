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

/// Bottom sheet opened from the leftmost pill above the composer. Merges
/// 新建对话 / 历史会话 / 专家角色 / 模型选择 into one panel, mirroring the
/// Yuanbao composer entry.
class ComposerSheet extends StatefulWidget {
  const ComposerSheet({
    super.key,
    required this.roleKey,
    required this.models,
    required this.profileId,
    required this.sessions,
    required this.currentSessionId,
    required this.onRoleChanged,
    required this.onModelChanged,
    required this.onNewChat,
    required this.onOpenSession,
    required this.onOpenAllSessions,
    required this.onDeleteSession,
    required this.onOpenRecorder,
    required this.onOpenSkills,
  });

  final String roleKey;
  final List<Map<String, dynamic>> models;
  final int profileId;
  final List<Map<String, dynamic>> sessions;
  final int currentSessionId;
  final ValueChanged<String> onRoleChanged;
  final ValueChanged<int> onModelChanged;
  final VoidCallback onNewChat;
  final ValueChanged<int> onOpenSession;
  final VoidCallback onOpenAllSessions;
  final Future<void> Function(int id) onDeleteSession;
  final VoidCallback onOpenRecorder;
  final VoidCallback onOpenSkills;

  @override
  State<ComposerSheet> createState() => _ComposerSheetState();
}

class _ComposerSheetState extends State<ComposerSheet> {
  late String _role = widget.roleKey;
  late int _profile = widget.profileId;
  late final List<Map<String, dynamic>> _sessions = List.of(widget.sessions);

  static DateTime _updatedAt(Map<String, dynamic> s) {
    final raw = s['updated_at'] as String?;
    return DateTime.tryParse(raw ?? '')?.toLocal() ??
        DateTime.tryParse(s['created_at'] as String? ?? '')?.toLocal() ??
        DateTime.fromMillisecondsSinceEpoch(0);
  }

  static String _timeLabel(DateTime t) {
    final now = DateTime.now();
    if (t.year == now.year && t.month == now.month && t.day == now.day) {
      return '${t.hour.toString().padLeft(2, '0')}:'
          '${t.minute.toString().padLeft(2, '0')}';
    }
    return '${t.month}-${t.day}';
  }

  Future<void> _confirmDelete(Map<String, dynamic> s) async {
    final id = (s['id'] as num).toInt();
    final title = (s['title'] as String?)?.trim();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除会话'),
        content: Text('确定删除「${title?.isNotEmpty == true ? title : '新会话'}」？'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(
                backgroundColor: Theme.of(ctx).colorScheme.error),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _sessions.removeWhere((x) => x['id'] == id));
    try {
      await widget.onDeleteSession(id);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;
    final height = MediaQuery.sizeOf(context).height * 0.74;

    return SizedBox(
      height: height,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton.tonalIcon(
                onPressed: widget.onNewChat,
                icon: const Icon(Icons.add_comment_outlined, size: 18),
                label: const Text('新建对话'),
              ),
            ),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 28),
              children: [
                _sectionTitle('专家'),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: agentRoles
                      .map((r) => ChoiceChip(
                            avatar: Icon(r.icon,
                                size: 16,
                                color: _role == r.key
                                    ? primary
                                    : const Color(0xFF64748B)),
                            label: Text(r.name),
                            selected: _role == r.key,
                            showCheckmark: false,
                            onSelected: (_) {
                              setState(() => _role = r.key);
                              widget.onRoleChanged(r.key);
                            },
                          ))
                      .toList(),
                ),
                const SizedBox(height: 20),
                _sectionTitle('模型'),
                const SizedBox(height: 8),
                if (widget.models.isEmpty)
                  Text('暂无可用模型',
                      style: TextStyle(
                          fontSize: 12.5, color: Colors.grey.shade600))
                else
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: widget.models.map((m) {
                      final id = (m['id'] as num).toInt();
                      return ChoiceChip(
                        avatar: Icon(Icons.memory,
                            size: 16,
                            color: _profile == id
                                ? primary
                                : const Color(0xFF64748B)),
                        label: Text('${m['name']}'),
                        selected: _profile == id,
                        showCheckmark: false,
                        onSelected: (_) {
                          setState(() => _profile = id);
                          widget.onModelChanged(id);
                        },
                      );
                    }).toList(),
                  ),
                const SizedBox(height: 20),
                Row(
                  children: [
                    Expanded(child: _sectionTitle('历史会话')),
                    TextButton(
                      style: TextButton.styleFrom(
                          minimumSize: const Size(0, 30),
                          visualDensity: VisualDensity.compact),
                      onPressed: widget.onOpenAllSessions,
                      child: const Text('查看全部', style: TextStyle(fontSize: 12)),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Row(
                  children: [
                    Expanded(
                      child: _actionTile(
                        icon: Icons.mic_none_outlined,
                        label: 'AI 录音笔',
                        onTap: widget.onOpenRecorder,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _actionTile(
                        icon: Icons.extension_outlined,
                        label: '技能',
                        onTap: widget.onOpenSkills,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                if (_sessions.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 24),
                    child: Center(
                      child: Text('还没有会话，直接输入问题开始吧',
                          style: TextStyle(
                              fontSize: 12.5, color: Colors.grey.shade600)),
                    ),
                  )
                else
                  ..._sessions.take(12).map(_sessionTile),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _sectionTitle(String text) => Text(text,
      style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600));

  Widget _actionTile({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    return Material(
      color: const Color(0xFFF4F6F9),
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 18, color: const Color(0xFF475569)),
              const SizedBox(width: 6),
              Text(label,
                  style: const TextStyle(
                      fontSize: 13, color: Color(0xFF334155))),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sessionTile(Map<String, dynamic> s) {
    final theme = Theme.of(context);
    final id = (s['id'] as num).toInt();
    final title = (s['title'] as String?)?.trim();
    final preview = (s['preview'] as String?)?.trim() ?? '';
    final role = agentRoleOf(s['role_key'] as String? ?? '');
    final isCurrent = id == widget.currentSessionId;
    final color = theme.colorScheme.primary;

    return ListTile(
      dense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
      selected: isCurrent,
      selectedTileColor: color.withOpacity(0.06),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      leading: CircleAvatar(
        radius: 16,
        backgroundColor: const Color(0xFFEFF6FF),
        child: Icon(role?.icon ?? Icons.chat_bubble_outline,
            size: 16, color: const Color(0xFF2563EB)),
      ),
      title: Row(
        children: [
          Expanded(
            child: Text(
              title?.isNotEmpty == true ? title! : '新会话',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13.5,
                fontWeight: isCurrent ? FontWeight.w600 : FontWeight.normal,
              ),
            ),
          ),
          const SizedBox(width: 6),
          Text(_timeLabel(_updatedAt(s)),
              style: TextStyle(fontSize: 11, color: Colors.grey.shade500)),
        ],
      ),
      subtitle: Text(
        preview.isNotEmpty ? preview : (role?.name ?? '暂无内容'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(fontSize: 11.5, color: Colors.grey.shade600),
      ),
      trailing: isCurrent
          ? Icon(Icons.check, size: 18, color: color)
          : IconButton(
              tooltip: '删除',
              icon: Icon(Icons.delete_outline,
                  size: 18, color: Colors.grey.shade500),
              onPressed: () => _confirmDelete(s),
            ),
      onTap: () => widget.onOpenSession(id),
    );
  }
}
