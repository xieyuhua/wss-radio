import 'package:flutter/material.dart';

import 'agent_composer_sheet.dart';

/// Left-side history drawer, opened from the top-left menu button (Yuanbao
/// style). Lists sessions grouped by day with search, delete and clear-all.
///
/// It is hosted by the page's [Scaffold.drawer] rather than a dialog: a dialog
/// needs an explicit opaque Material, and a transparent one renders the black
/// barrier behind an otherwise empty box (the "black screen" bug).
class SessionDrawer extends StatefulWidget {
  const SessionDrawer({
    super.key,
    required this.sessions,
    required this.currentId,
    required this.onNewChat,
    required this.onOpenSession,
    required this.onDeleteSession,
    required this.onDeleteAll,
    this.hasMore = false,
    this.loadingMore = false,
    this.onLoadMore,
  });

  final List<Map<String, dynamic>> sessions;
  final int currentId;
  final VoidCallback onNewChat;
  final ValueChanged<int> onOpenSession;
  final Future<void> Function(int id) onDeleteSession;
  final Future<void> Function() onDeleteAll;
  // Paging: shows a "load more" row that fetches older sessions.
  final bool hasMore;
  final bool loadingMore;
  final Future<void> Function()? onLoadMore;

  @override
  State<SessionDrawer> createState() => _SessionDrawerState();
}

class _SessionDrawerState extends State<SessionDrawer> {
  late List<Map<String, dynamic>> _items = List.of(widget.sessions);
  String _query = '';
  final _search = TextEditingController();

  @override
  void didUpdateWidget(covariant SessionDrawer old) {
    super.didUpdateWidget(old);
    if (!identical(old.sessions, widget.sessions)) {
      _items = List.of(widget.sessions);
    }
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  static DateTime _updatedAt(Map<String, dynamic> s) {
    final raw = s['updated_at'] as String?;
    return DateTime.tryParse(raw ?? '')?.toLocal() ??
        DateTime.tryParse(s['created_at'] as String? ?? '')?.toLocal() ??
        DateTime.fromMillisecondsSinceEpoch(0);
  }

  static String _groupLabel(DateTime t) {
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
    setState(() => _items.removeWhere((x) => x['id'] == id));
    try {
      await widget.onDeleteSession(id);
    } catch (_) {}
  }

  Future<void> _confirmClearAll() async {
    if (_items.isEmpty) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('清空全部会话'),
        content: Text('将删除全部 ${_items.length} 个会话及其消息，此操作不可恢复。'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(
                backgroundColor: Theme.of(ctx).colorScheme.error),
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
    final q = _query.toLowerCase();
    final filtered = q.isEmpty
        ? _items
        : _items.where((s) {
            final title = (s['title'] as String? ?? '').toLowerCase();
            final preview = (s['preview'] as String? ?? '').toLowerCase();
            return title.contains(q) || preview.contains(q);
          }).toList();

    // Group while preserving the updated_at DESC order.
    final groups = <String, List<Map<String, dynamic>>>{};
    for (final s in filtered) {
      groups.putIfAbsent(_groupLabel(_updatedAt(s)), () => []).add(s);
    }

    return Drawer(
      backgroundColor: Colors.white,
      width: MediaQuery.sizeOf(context).width * 0.82,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.only(
          topRight: Radius.circular(20),
          bottomRight: Radius.circular(20),
        ),
      ),
      child: SafeArea(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Header: brand + new chat, mirroring Yuanbao's drawer top.
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
              child: Row(
                children: [
                  const Icon(Icons.auto_awesome,
                      size: 20, color: Color(0xFF2563EB)),
                  const SizedBox(width: 8),
                  const Expanded(
                    child: Text('智能助手',
                        style: TextStyle(
                            fontSize: 16, fontWeight: FontWeight.w700)),
                  ),
                  IconButton(
                    tooltip: '新建对话',
                    icon: const Icon(Icons.add_comment_outlined, size: 20),
                    onPressed: () {
                      Navigator.pop(context);
                      widget.onNewChat();
                    },
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
              child: TextField(
                controller: _search,
                style: const TextStyle(fontSize: 13.5),
                decoration: InputDecoration(
                  hintText: '搜索会话…',
                  hintStyle: TextStyle(
                      fontSize: 13.5, color: Colors.grey.shade500),
                  isDense: true,
                  prefixIcon: const Icon(Icons.search, size: 18),
                  filled: true,
                  fillColor: const Color(0xFFF4F6F9),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide.none,
                  ),
                  contentPadding: const EdgeInsets.symmetric(vertical: 10),
                ),
                onChanged: (v) => setState(() => _query = v.trim()),
              ),
            ),
            Expanded(
              child: filtered.isEmpty
                  ? Center(
                      child: Text(
                        _items.isEmpty ? '还没有会话，点右上角开始吧' : '没有匹配的会话',
                        style: TextStyle(
                            fontSize: 12.5, color: Colors.grey.shade600),
                      ),
                    )
                  : ListView(
                      padding: const EdgeInsets.fromLTRB(8, 2, 8, 20),
                      children: [
                        for (final entry in groups.entries) ...[
                          Padding(
                            padding:
                                const EdgeInsets.fromLTRB(8, 12, 8, 4),
                            child: Text(entry.key,
                                style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.grey.shade500)),
                          ),
                          ...entry.value.map(_sessionTile),
                        ],
                        if (widget.hasMore)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 10),
                            child: Center(
                              child: widget.loadingMore
                                  ? const SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(
                                          strokeWidth: 2))
                                  : TextButton(
                                      onPressed: widget.onLoadMore == null
                                          ? null
                                          : () => widget.onLoadMore!(),
                                      child: const Text('加载更多会话',
                                          style: TextStyle(fontSize: 12)),
                                    ),
                            ),
                          ),
                      ],
                    ),
            ),
            // Footer: clear-all action.
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
              child: SizedBox(
                width: double.infinity,
                child: TextButton.icon(
                  onPressed: _items.isEmpty ? null : _confirmClearAll,
                  icon: const Icon(Icons.delete_sweep_outlined, size: 18),
                  label: const Text('清空全部会话',
                      style: TextStyle(fontSize: 12.5)),
                  style: TextButton.styleFrom(
                    foregroundColor: Colors.grey.shade600,
                    alignment: Alignment.centerLeft,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _sessionTile(Map<String, dynamic> s) {
    final id = (s['id'] as num).toInt();
    final title = (s['title'] as String?)?.trim();
    final preview = (s['preview'] as String?)?.trim() ?? '';
    final role = agentRoleOf(s['role_key'] as String? ?? '');
    final isCurrent = id == widget.currentId;
    const accent = Color(0xFF2563EB);

    return Container(
      margin: const EdgeInsets.only(bottom: 2),
      decoration: BoxDecoration(
        color: isCurrent ? accent.withOpacity(0.06) : Colors.transparent,
        borderRadius: BorderRadius.circular(12),
      ),
      child: ListTile(
        dense: true,
        shape:
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        contentPadding: const EdgeInsets.symmetric(horizontal: 8),
        leading: CircleAvatar(
          radius: 16,
          backgroundColor: const Color(0xFFEFF6FF),
          child: Icon(role?.icon ?? Icons.chat_bubble_outline,
              size: 16, color: accent),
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
                  fontWeight:
                      isCurrent ? FontWeight.w600 : FontWeight.w400,
                  color: isCurrent ? accent : const Color(0xFF1F2937),
                ),
              ),
            ),
            const SizedBox(width: 6),
            Text(_timeLabel(_updatedAt(s)),
                style: TextStyle(fontSize: 10.5, color: Colors.grey.shade500)),
          ],
        ),
        subtitle: Text(
          preview.isNotEmpty ? preview : (role?.name ?? '暂无内容'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(fontSize: 11.5, color: Colors.grey.shade600),
        ),
        trailing: IconButton(
          tooltip: '删除',
          visualDensity: VisualDensity.compact,
          icon: Icon(Icons.delete_outline,
              size: 17, color: Colors.grey.shade400),
          onPressed: () => _confirmDelete(s),
        ),
        onTap: () {
          Navigator.pop(context);
          widget.onOpenSession(id);
        },
      ),
    );
  }
}
