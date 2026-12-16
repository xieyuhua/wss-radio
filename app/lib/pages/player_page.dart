
import 'dart:async';

import 'package:flutter/material.dart';
import 'package:just_audio/just_audio.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';

import '../api/api_client.dart';
import '../models/recording.dart';
import '../services/session_store.dart';

class PlayerPage extends StatefulWidget {
  const PlayerPage({
    super.key,
    required this.recording,
    required this.url,
    this.autoDownload = false,
  });

  final Recording recording;
  final String url;
  final bool autoDownload;

  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> {
  final _player = AudioPlayer();
  bool _loading = true;
  bool _downloading = false;
  String? _error;
  Duration _position = Duration.zero;
  Duration? _duration;

  @override
  void initState() {
    super.initState();
    _setup();
    if (widget.autoDownload) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _download());
    }
  }

  Future<void> _setup() async {
    _player.positionStream.listen((p) {
      if (mounted) setState(() => _position = p);
    });
    _player.durationStream.listen((d) {
      if (mounted) setState(() => _duration = d);
    });
    _player.playerStateStream.listen((s) {
      if (s.processingState == ProcessingState.completed) {
        _player.pause();
        _player.seek(Duration.zero);
      }
    });
    try {
      await _player.setUrl(widget.url);
      if (!mounted) return;
      setState(() {
        _loading = false;
        _duration = _player.duration ?? Duration(milliseconds: widget.recording.durationMs);
      });
      // Firing play() immediately after setUrl can be dropped on Android
      // (first-play-silent). Wait for the player to reach `ready`, then start.
      if (_player.processingState != ProcessingState.ready) {
        await _player.playerStateStream
            .firstWhere((s) => s.processingState == ProcessingState.ready)
            .timeout(const Duration(seconds: 8), onTimeout: () => _player.playerState);
      }
      if (!mounted) return;
      await _player.play();
    } catch (e) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = '加载音频失败: $e';
        });
      }
    }
  }

  Future<void> _download() async {
    setState(() => _downloading = true);
    try {
      final api = context.read<ApiClient>();
      final session = context.read<SessionStore>();
      api.baseUrl = session.baseUrl;
      api.token = session.token;

      final dir = await getApplicationDocumentsDirectory();
      final safeTitle = widget.recording.title.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
      final path = '${dir.path}/$safeTitle.mp3';
      await api.downloadToFile(widget.url, path);

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('已保存: $path'),
          action: SnackBarAction(
            label: '打开',
            onPressed: () => OpenFilex.open(path),
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('下载失败: $e')));
    } finally {
      if (mounted) setState(() => _downloading = false);
    }
  }

  String _fmt(Duration d) {
    final m = d.inMinutes.toString().padLeft(2, '0');
    final s = (d.inSeconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  void dispose() {
    _player.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final rec = widget.recording;
    final total = _duration ?? Duration(milliseconds: rec.durationMs);
    final maxMs = total.inMilliseconds == 0 ? 1.0 : total.inMilliseconds.toDouble();

    return Scaffold(
      appBar: AppBar(title: Text(rec.title, maxLines: 1, overflow: TextOverflow.ellipsis)),
      body: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          children: [
            const Spacer(),
            Container(
              width: 180,
              height: 180,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: LinearGradient(
                  colors: [
                    Theme.of(context).colorScheme.primary,
                    Theme.of(context).colorScheme.tertiary,
                  ],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
              ),
              child: const Icon(Icons.graphic_eq, size: 72, color: Colors.white),
            ),
            const SizedBox(height: 28),
            Text(rec.title,
                style: Theme.of(context).textTheme.titleLarge, textAlign: TextAlign.center),
            const SizedBox(height: 6),
            Text('时长 ${rec.durationLabel} · ${_fmtSize(rec.sizeBytes)}',
                style: TextStyle(color: Colors.grey.shade600)),
            const SizedBox(height: 32),
            if (_loading)
              const CircularProgressIndicator()
            else if (_error != null)
              Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error))
            else ...[
              Slider(
                value: _position.inMilliseconds.clamp(0, maxMs.toInt()).toDouble(),
                max: maxMs,
                onChanged: (v) => _player.seek(Duration(milliseconds: v.toInt())),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(_fmt(_position), style: const TextStyle(fontSize: 12)),
                    Text(_fmt(total), style: const TextStyle(fontSize: 12)),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  IconButton(
                    iconSize: 40,
                    icon: const Icon(Icons.replay_10),
                    onPressed: () =>
                        _player.seek(_position - const Duration(seconds: 10)),
                  ),
                  const SizedBox(width: 20),
                  StreamBuilder<PlayerState>(
                    stream: _player.playerStateStream,
                    builder: (context, snap) {
                      final playing = snap.data?.playing ?? false;
                      final ready = snap.data?.processingState == ProcessingState.ready;
                      return FilledButton(
                        style: FilledButton.styleFrom(
                          shape: const CircleBorder(),
                          padding: const EdgeInsets.all(22),
                        ),
                        onPressed: !ready
                            ? null
                            : () => playing ? _player.pause() : _player.play(),
                        child: Icon(playing ? Icons.pause : Icons.play_arrow, size: 36),
                      );
                    },
                  ),
                  const SizedBox(width: 20),
                  IconButton(
                    iconSize: 40,
                    icon: const Icon(Icons.forward_10),
                    onPressed: () =>
                        _player.seek(_position + const Duration(seconds: 10)),
                  ),
                ],
              ),
            ],
            if (rec.transcript.isNotEmpty) ...[
              const SizedBox(height: 16),
              Container(
                width: double.infinity,
                constraints: const BoxConstraints(maxHeight: 180),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: const Color(0xFFEDF0F5)),
                ),
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('转写内容',
                          style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
                      const SizedBox(height: 6),
                      SelectableText(rec.transcript,
                          style: const TextStyle(fontSize: 13, height: 1.55)),
                    ],
                  ),
                ),
              ),
            ],
            const Spacer(),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: _downloading ? null : _download,
                icon: _downloading
                    ? const SizedBox(
                        width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.download),
                label: Text(_downloading ? '下载中…' : '下载 MP3'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  static String _fmtSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  }
}
