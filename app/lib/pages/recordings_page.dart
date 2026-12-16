import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../api/api_client.dart';
import '../models/recording.dart';
import '../services/session_store.dart';
import 'player_page.dart';
import 'record_page.dart';

class RecordingsPage extends StatefulWidget {
  const RecordingsPage({super.key});

  @override
  State<RecordingsPage> createState() => _RecordingsPageState();
}

class _RecordingsPageState extends State<RecordingsPage> {
  final _api = ApiClient(baseUrl: '');
  final _scroll = ScrollController();
  final List<Recording> _items = [];
  static const _pageSize = 20;
  int _page = 1;
  int _total = 0;
  bool _initialized = false;
  bool _loadingFirst = true;
  bool _loadingMore = false;
  String? _error;

  bool get _hasMore => _items.length < _total;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_onScroll);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initialized) {
      _initialized = true;
      _api.baseUrl = context.read<SessionStore>().baseUrl;
      _api.token = context.read<SessionStore>().token;
      _loadFirst();
    }
  }

  void _onScroll() {
    if (!_scroll.hasClients || _loadingMore || _loadingFirst) return;
    if (_scroll.position.pixels >= _scroll.position.maxScrollExtent - 200 && _hasMore) {
      _loadMore();
    }
  }

  Future<void> _loadFirst() async {
    setState(() {
      _loadingFirst = true;
      _error = null;
    });
    try {
      final page = await _api.listRecordings(page: 1, size: _pageSize);
      if (!mounted) return;
      setState(() {
        _items
          ..clear()
          ..addAll(page.items);
        _page = 1;
        _total = page.total;
        _loadingFirst = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _loadingFirst = false;
          _error = e.toString();
        });
      }
    }
  }

  Future<void> _loadMore() async {
    setState(() => _loadingMore = true);
    try {
      final page = await _api.listRecordings(page: _page + 1, size: _pageSize);
      if (!mounted) return;
      setState(() {
        _items.addAll(page.items);
        _page = page.page;
        _total = page.total;
        _loadingMore = false;
      });
    } catch (_) {
      if (mounted) setState(() => _loadingMore = false);
    }
  }

  Future<void> _refresh() async {
    _api.baseUrl = context.read<SessionStore>().baseUrl;
    _api.token = context.read<SessionStore>().token;
    await _loadFirst();
  }

  Future<void> _togglePlay(Recording rec) async {
    if (!rec.isReady) {
      _showSnack('录音${rec.statusLabel}，暂不可播放');
      return;
    }
    try {
      final url = await _api.playbackUrl(rec.id);
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => PlayerPage(recording: rec, url: url)),
      );
    } catch (e) {
      _showSnack('获取播放地址失败: $e');
    }
  }

  Future<void> _download(Recording rec) async {
    if (!rec.isReady) {
      _showSnack('录音${rec.statusLabel}，暂不可下载');
      return;
    }
    try {
      final url = await _api.downloadUrl(rec.id);
      if (!mounted) return;
      await Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => PlayerPage(recording: rec, url: url, autoDownload: true)),
      );
    } catch (e) {
      _showSnack('获取下载地址失败: $e');
    }
  }

  Future<void> _delete(Recording rec) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('删除录音'),
        content: Text('确定删除「${rec.title}」？此操作不可恢复。'),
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
    if (ok != true) return;
    try {
      await _api.deleteRecording(rec.id);
      _refresh();
    } catch (e) {
      _showSnack('删除失败: $e');
    }
  }

  void _showSnack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('我的录音'),
        actions: [
          IconButton(
            tooltip: '退出登录',
            icon: const Icon(Icons.logout),
            onPressed: () => context.read<SessionStore>().logout(),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        icon: const Icon(Icons.mic),
        label: const Text('录音'),
        onPressed: () async {
          await Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => const RecordPage()),
          );
          _refresh();
        },
      ),
      body: RefreshIndicator(
        onRefresh: () async => _refresh(),
        child: _buildBody(),
      ),
    );
  }

  Widget _buildBody() {
    if (_loadingFirst) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null && _items.isEmpty) {
      return _ErrorView(message: _error!, onRetry: _refresh);
    }
    if (_items.isEmpty) {
      return ListView(
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(),
        children: const [
          SizedBox(height: 160),
          Icon(Icons.mic_none, size: 64, color: Colors.grey),
          SizedBox(height: 12),
          Center(child: Text('还没有录音，点右下角开始')),
        ],
      );
    }
    return ListView.separated(
      controller: _scroll,
      physics: const AlwaysScrollableScrollPhysics(),
      itemCount: _items.length + 1,
      separatorBuilder: (_, __) => const Divider(height: 1),
      itemBuilder: (context, i) {
        if (i == _items.length) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 18),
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
        final rec = _items[i];
        return _RecordingTile(
          recording: rec,
          onTap: () => _togglePlay(rec),
          onDownload: () => _download(rec),
          onDelete: () => _delete(rec),
        );
      },
    );
  }
}

class _RecordingTile extends StatelessWidget {
  const _RecordingTile({
    required this.recording,
    required this.onTap,
    required this.onDownload,
    required this.onDelete,
  });

  final Recording recording;
  final VoidCallback onTap;
  final VoidCallback onDownload;
  final VoidCallback onDelete;

  Color _statusColor(BuildContext context) => switch (recording.status) {
        RecordingStatus.ready => Colors.green,
        RecordingStatus.transcoding => Colors.orange,
        RecordingStatus.uploading => Colors.blue,
        RecordingStatus.failed => Theme.of(context).colorScheme.error,
        RecordingStatus.unknown => Colors.grey,
      };

  @override
  Widget build(BuildContext context) {
    final time = recording.createdAt;
    final timeLabel = '${time.month}-${time.day} ${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';
    return ListTile(
      leading: CircleAvatar(
        backgroundColor: _statusColor(context).withOpacity(0.15),
        child: Icon(
          recording.isReady ? Icons.play_arrow : Icons.hourglass_bottom,
          color: _statusColor(context),
        ),
      ),
      title: Text(recording.title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (recording.transcript.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2, bottom: 2),
              child: Text(recording.transcript,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11.5, color: Colors.grey.shade600)),
            ),
          Row(
            children: [
              Text(timeLabel),
              const SizedBox(width: 8),
              if (recording.isReady) Text(recording.durationLabel),
              const SizedBox(width: 8),
              Text(recording.statusLabel,
                  style: TextStyle(color: _statusColor(context), fontSize: 12)),
              if (recording.status == RecordingStatus.failed &&
                  recording.errorMessage.isNotEmpty)
                const Padding(
                  padding: EdgeInsets.only(left: 4),
                  child: Icon(Icons.info_outline, size: 14, color: Colors.grey),
                ),
            ],
          ),
        ],
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: '下载',
            icon: const Icon(Icons.download),
            onPressed: recording.isReady ? onDownload : null,
          ),
          PopupMenuButton<String>(
            onSelected: (v) {
              if (v == 'delete') onDelete();
              if (v == 'play') onTap();
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'play', child: Text('播放')),
              PopupMenuItem(value: 'delete', child: Text('删除')),
            ],
          ),
        ],
      ),
      onTap: onTap,
    );
  }
}

class _ErrorView extends StatelessWidget {
  const _ErrorView({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off, size: 56, color: Colors.grey),
            const SizedBox(height: 12),
            Text(message, textAlign: TextAlign.center),
            const SizedBox(height: 16),
            FilledButton(onPressed: onRetry, child: const Text('重试')),
          ],
        ),
      ),
    );
  }
}
