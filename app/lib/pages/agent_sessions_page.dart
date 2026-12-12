import 'package:flutter/material.dart';

/// Full-screen session browser: groups sessions by day, shows role badge,
/// preview text and message count, with swipe-to-delete.
class AgentSessionsPage extends StatefulWidget {
  const AgentSessionsPage({
    super.key,
    required this.sessions,
    required this.currentId,
    required this.onDelete,
    required this.onDeleteAll,
  });

  final List<Map<String, dynamic>> sessions;
  final int currentId;
  final Future<void> Function(int id) onDelete;
  final Future<void> Function() onDeleteAll;

  @override
  State<AgentSessionsPage> createState() => _AgentSessionsPageState();
}

class _AgentSessionsPageState extends State<AgentSessionsPage> {
  late List<Map<String, dynamic>> _items;
  String _query = '';

  @override
  void initState() {
    super.initState();
    _items = List.of(widget.sessions);
  }

  static const _roleNames = {
    'admin': '管理员',
    'analyst': '数据分析',
    'ops': '运维',
    'viewer': '访客',
  };

  static const _roleColors = {
    'admin': Color(0xFF7C3AED),
    'analyst': Color(0xFF2563EB),
    'ops': Color(0xFF059669),
    'viewer': Color(0xFF6B7280),
  };

  DateTime _updatedAt(Map<String, dynamic> s) {
    final raw = s['updated_at'] as String?;
    return DateTime.tryParse(raw ?? '')?.toLocal() ??
        DateTime.tryParse(s['created_at'] as String? ?? '')?.toLocal() ??
        DateTime.fromMillisecondsSinceEpoch(0);
  }

  String _groupLabel(DateTime t) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(t.year, t.month, t.day);
    final diff = today.difference(day).inDays;
    if (diff == 0) return '今天';
    if (diff == 1) return '昨天';
    if (diff < 7) return '最近 7 天';
    if (diff < 30) return '最近 30 天';
    return '${t.year} 年 ${t.month} 月';
  }

  String _timeLabel(DateTime t) {
    final now = DateTime.now();
    if (t.year == now.year && t.month == now.month && t.day == now.day) {
      return '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
    }
    return '${t.month}-${t.day}';
  }

  Future<void> _confirmClearAll() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清空全部会话'),
        content: Text('将删除全部 ${_items.length} 个会话及其消息，此操作不可恢复。'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Theme.of(ctx).colorScheme.error),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('全部删除'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    setState(() => _items.clear());
    try {
      await widget.onDeleteAll();
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final filtered = _query.isEmpty
        ? _items
        : _items.where((s) {
            final title = (s['title'] as String? ?? '').toLowerCase();
            final preview = (s['preview'] as String? ?? '').toLowerCase();
            return title.contains(_query) || preview.contains(_query);
          }).toList();

    // Group while preserving the updated_at DESC order.
    final groups = <String, List<Map<String, dynamic>>>{};
    for (final s in filtered) {
      final label = _groupLabel(_updatedAt(s));
      groups.putIfAbsent(label, () => []).add(s);
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('历史会话'),
        actions: [
          IconButton(
            tooltip: '清空全部',
            icon: const Icon(Icons.delete_sweep_outlined),
            onPressed: _items.isEmpty ? null : _confirmClearAll,
          ),
        ],
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(56),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
            child: TextField(
              decoration: InputDecoration(
                hintText: '搜索标题或内容…',
                isDense: true,
                prefixIcon: const Icon(Icons.search, size: 20),
                filled: true,
                fillColor: Theme.of(context).colorScheme.surfaceContainerHighest,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide.none,
                ),
                contentPadding: const EdgeInsets.symmetric(vertical: 10),
              ),
              onChanged: (v) => setState(() => _query = v.trim().toLowerCase()),
            ),
          ),
        ),
      ),
      body: filtered.isEmpty
          ? const Center(child: Text('没有匹配的会话'))
          : ListView(
              children: [
                for (final entry in groups.entries) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 16, 16, 6),
                    child: Text(entry.key,
                        style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: Colors.grey.shade600)),
                  ),
                  ...entry.value.map((s) => _tile(s)),
                ],
                const SizedBox(height: 24),
              ],
            ),
    );
  }

  Widget _tile(Map<String, dynamic> s) {
    final id = (s['id'] as num).toInt();
    final title = (s['title'] as String?)?.trim();
    final preview = (s['preview'] as String?)?.trim() ?? '';
    final role = s['role_key'] as String? ?? '';
    final count = (s['message_count'] as num?)?.toInt() ?? 0;
    final isCurrent = id == widget.currentId;
    final roleColor = _roleColors[role] ?? const Color(0xFF6B7280);

    return Dismissible(
      key: ValueKey('sess-$id'),
      direction: DismissDirection.endToStart,
      background: Container(
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.only(right: 20),
        color: Colors.red.shade400,
        child: const Icon(Icons.delete_outline, color: Colors.white),
      ),
      confirmDismiss: (_) async {
        return await showDialog<bool>(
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
            ) ??
            false;
      },
      onDismissed: (_) async {
        setState(() => _items.removeWhere((x) => x['id'] == id));
        try {
          await widget.onDelete(id);
        } catch (_) {}
      },
      child: ListTile(
        selected: isCurrent,
        selectedTileColor: Theme.of(context).colorScheme.primary.withOpacity(0.06),
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        leading: CircleAvatar(
          radius: 18,
          backgroundColor: roleColor.withOpacity(0.12),
          child: Icon(
            role == 'analyst'
                ? Icons.insights
                : role == 'ops'
                    ? Icons.settings_suggest
                    : role == 'admin'
                        ? Icons.admin_panel_settings
                        : Icons.chat_bubble_outline,
            size: 18,
            color: roleColor,
          ),
        ),
        title: Row(
          children: [
            Expanded(
              child: Text(
                title?.isNotEmpty == true ? title! : '新会话',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontWeight: isCurrent ? FontWeight.w600 : FontWeight.normal,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(_timeLabel(_updatedAt(s)),
                style: TextStyle(fontSize: 11, color: Colors.grey.shade500)),
          ],
        ),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 3),
          child: Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                decoration: BoxDecoration(
                  color: roleColor.withOpacity(0.1),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(_roleNames[role] ?? role,
                    style: TextStyle(fontSize: 10, color: roleColor)),
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  preview.isNotEmpty ? preview : '暂无内容',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: Colors.grey.shade600),
                ),
              ),
              if (count > 0) ...[
                const SizedBox(width: 6),
                Text('$count 条', style: TextStyle(fontSize: 11, color: Colors.grey.shade500)),
              ],
            ],
          ),
        ),
        onTap: () => Navigator.of(context).pop(id),
      ),
    );
  }
}
