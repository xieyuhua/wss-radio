import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../api/api_client.dart';
import '../main.dart';
import '../services/push_service.dart';
import 'home_page.dart';
import 'message_detail_page.dart';

class MessagesPage extends StatefulWidget {
  const MessagesPage({super.key});

  @override
  State<MessagesPage> createState() => _MessagesPageState();
}

class _MessagesPageState extends State<MessagesPage> {
  final _scroll = ScrollController();
  bool _loadingHistory = false;
  bool _loadingMore = false;
  int _page = 0;
  int _total = 0;
  // Multi-select mode (entered by long-press).
  bool _selecting = false;
  final Set<int> _selected = {};

  bool get _hasMore => _total == 0 || _page * 20 < _total;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadHistory());
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scroll.hasClients || _loadingMore || _loadingHistory) return;
    if (_scroll.position.pixels >= _scroll.position.maxScrollExtent - 160 && _hasMore) {
      _loadHistory();
    }
  }

  Future<void> _loadHistory() async {
    if (_loadingHistory || _loadingMore) return;
    setState(() => _page == 0 ? _loadingHistory = true : _loadingMore = true);
    try {
      final api = context.read<ApiClient>();
      final next = _page + 1;
      final items = await api.listMessages(page: next, size: 20);
      if (mounted) {
        context.read<PushService>().mergeHistory(items, replace: next == 1);
        _page = next;
        // The page total is not returned by listMessages; infer end-of-list.
        _total = items.length < 20 ? _page * 20 : (_page + 1) * 20;
      }
    } catch (_) {
      // Offline is fine; live pushes still populate the list.
    } finally {
      if (mounted) {
        setState(() {
          _loadingHistory = false;
          _loadingMore = false;
        });
      }
    }
  }

  void _enterSelect(PushMessage m) {
    setState(() {
      _selecting = true;
      _selected
        ..clear()
        ..add(m.messageId);
    });
  }

  void _exitSelect() {
    setState(() {
      _selecting = false;
      _selected.clear();
    });
  }

  void _toggleSelect(PushMessage m) {
    setState(() {
      if (_selected.contains(m.messageId)) {
        _selected.remove(m.messageId);
        if (_selected.isEmpty) _selecting = false;
      } else {
        _selected.add(m.messageId);
      }
    });
  }

  void _selectAll(List<PushMessage> items) {
    setState(() {
      if (_selected.length == items.length) {
        _selected.clear();
      } else {
        _selected
          ..clear()
          ..addAll(items.map((e) => e.messageId));
      }
    });
  }

  Future<void> _deleteSelected() async {
    if (_selected.isEmpty) return;
    final ids = _selected.toList();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除消息'),
        content: Text('确定删除选中的 ${ids.length} 条消息？'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Theme.of(ctx).colorScheme.error),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final api = context.read<ApiClient>();
    final push = context.read<PushService>();
    try {
      await api.hideMessages(ids);
      push.removeLocal(ids);
      _exitSelect();
    } catch (e) {
      _snack('删除失败: $e');
    }
  }

  Future<void> _deleteOne(PushMessage m) async {
    if (!mounted) return;
    final api = context.read<ApiClient>();
    final push = context.read<PushService>();
    try {
      await api.deleteMessage(m.messageId);
      push.removeLocal([m.messageId]);
    } catch (e) {
      _snack('删除失败: $e');
    }
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _refreshAll() async {
    _page = 0;
    final push = context.read<PushService>();
    push.clearHistory();
    await _loadHistory();
  }

  @override
  Widget build(BuildContext context) {
    final push = context.watch<PushService>();
    final items = push.messages;

    return Scaffold(
      appBar: AppBar(
        leading: _selecting
            ? IconButton(icon: const Icon(Icons.close), onPressed: _exitSelect)
            : null,
        title: _selecting
            ? Text('已选 ${_selected.length} 条')
            : const Text('消息'),
        actions: _selecting
            ? [
                TextButton(
                  onPressed: () => _selectAll(items),
                  child: Text(_selected.length == items.length ? '取消全选' : '全选'),
                ),
                IconButton(
                  tooltip: '删除选中',
                  icon: const Icon(Icons.delete_outline),
                  onPressed: _selected.isEmpty ? null : _deleteSelected,
                ),
              ]
            : [
                if (push.unreadCount > 0)
                  TextButton(
                    onPressed: push.markAllRead,
                    child: const Text('全部已读'),
                  ),
                IconButton(
                  tooltip: push.connected
                      ? '实时推送已连接（$push.brokerHost）'
                      : (push.connecting ? '推送连接中…' : '推送未连接'),
                  icon: Icon(
                    push.connected
                        ? Icons.cloud_done
                        : (push.connecting ? Icons.cloud_sync : Icons.cloud_off),
                    color: push.connected
                        ? Colors.green
                        : (push.connecting ? Colors.orange : Colors.grey),
                  ),
                  onPressed: null,
                ),
              ],
      ),
      body: RefreshIndicator(
        onRefresh: _refreshAll,
        child: Column(
          children: [
            // Surface MQTT connection failures instead of silently showing
            // REST history that never receives live pushes.
            if (!push.connected && push.lastError != null)
              Container(
                width: double.infinity,
                color: Colors.orange.withOpacity(0.12),
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                child: Row(
                  children: [
                    const Icon(Icons.warning_amber_rounded, size: 18, color: Colors.orange),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(push.lastError!,
                          style: const TextStyle(fontSize: 12, color: Colors.black87)),
                    ),
                  ],
                ),
              ),
            Expanded(child: _buildList(push, items)),
          ],
        ),
      ),
    );
  }

  Widget _buildList(PushService push, List<PushMessage> items) {
    if (items.isEmpty) {
      return ListView(
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(),
        children: const [
          SizedBox(height: 160),
          Icon(Icons.notifications_none, size: 64, color: Colors.grey),
          SizedBox(height: 12),
          Center(child: Text('暂无消息')),
        ],
      );
    }

    return ListView.separated(
      controller: _scroll,
      physics: const AlwaysScrollableScrollPhysics(),
      itemCount: items.length + 1,
      separatorBuilder: (_, __) => const Divider(height: 1),
      itemBuilder: (context, i) {
        if (i == items.length) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Center(
              child: _loadingMore
                  ? const SizedBox(
                      width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                  : Text(
                      _hasMore ? '上滑加载更多' : '— 已经到底了 —',
                      style: TextStyle(fontSize: 12, color: Colors.grey.shade500),
                    ),
            ),
          );
        }
        final m = items[i];
        final read = push.isRead(m);
        final t = m.createdAt;
        final time =
            '${t.month}-${t.day} ${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
        final primary = Theme.of(context).colorScheme.primary;
        final grey = Colors.grey.shade500;

        final tile = ListTile(
          selected: _selecting && _selected.contains(m.messageId),
          selectedTileColor: primary.withOpacity(0.08),
          onLongPress: _selecting ? null : () => _enterSelect(m),
          // Unread: solid avatar + accent title; read: greyed out.
          leading: _selecting
              ? Checkbox(
                  value: _selected.contains(m.messageId),
                  onChanged: (_) => _toggleSelect(m),
                )
              : Stack(
            clipBehavior: Clip.none,
            children: [
              CircleAvatar(
                backgroundColor: read
                    ? Colors.grey.shade200
                    : Theme.of(context).colorScheme.primaryContainer,
                child: Icon(_iconFor(m.targetScreen), color: read ? grey : primary),
              ),
              if (!read)
                Positioned(
                  right: -1,
                  top: -1,
                  child: Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: Colors.red,
                      shape: BoxShape.circle,
                      border: Border.all(color: Colors.white, width: 1.5),
                    ),
                  ),
                ),
            ],
          ),
          title: Row(
            children: [
              Expanded(
                child: Text(
                  m.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontWeight: read ? FontWeight.normal : FontWeight.bold,
                    color: read ? grey : null,
                  ),
                ),
              ),
              if (!read)
                Container(
                  margin: const EdgeInsets.only(left: 6),
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                  decoration: BoxDecoration(
                    color: Colors.red,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: const Text('未读',
                      style: TextStyle(color: Colors.white, fontSize: 10)),
                ),
            ],
          ),
          subtitle: Text(
            m.body,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: read ? grey : Colors.black54),
          ),
          trailing: Text(time, style: TextStyle(fontSize: 11, color: grey)),
          onTap: () async {
            if (_selecting) {
              _toggleSelect(m);
              return;
            }
            push.markRead(m);
            // Open the detail view to show the full (untruncated) content.
            final action = await Navigator.of(context).push<String>(
              MaterialPageRoute(builder: (_) => MessageDetailPage(message: m)),
            );
            if (!context.mounted) return;
            if (action == 'player' && m.targetId.isNotEmpty) {
              await openPlayerById(m.targetId);
            } else if (action == 'recordings') {
              // Switch the bottom tab instead of popping the shell, which
              // would leave an empty (black) screen.
              HomeTabController.maybeOf(context)?.selectTab(HomePage.recordingsTab);
            }
          },
        );
        if (_selecting) return tile;
        return Dismissible(
          key: ValueKey('msg-${m.messageId}'),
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
                    title: const Text('删除消息'),
                    content: Text('确定删除「${m.title}」？'),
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
          onDismissed: (_) => _deleteOne(m),
          child: tile,
        );
      },
    );
  }

  static IconData _iconFor(String screen) => switch (screen) {
        'recordings' => Icons.mic,
        'player' => Icons.play_circle_outline,
        _ => Icons.notifications,
      };
}

/// Navigates to the page a push points at.
Future<void> openPushTarget(BuildContext context, PushMessage m) async {
  if (m.targetScreen == 'player' && m.targetId.isNotEmpty) {
    await openPlayerById(m.targetId);
    return;
  }
  // 'recordings' / 'message': already in the shell; nothing to push.
}
