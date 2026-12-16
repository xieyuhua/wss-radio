import 'dart:async';


import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/recording.dart';
import '../services/recorder_service.dart';

class RecordPage extends StatefulWidget {
  const RecordPage({super.key});

  @override
  State<RecordPage> createState() => _RecordPageState();
}

class _RecordPageState extends State<RecordPage> {
  Timer? _ticker;
  bool _starting = false;
  bool _resuming = false;
  String? _error;

  bool _confirmed = false;

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(const Duration(milliseconds: 300), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_confirmed) {
      _confirmed = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _checkPendingThenStart());
    }
  }

  Future<bool> _confirmDialog(String title, String content,
      {String confirmText = '确定', bool danger = false}) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(content),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(
            style: danger
                ? FilledButton.styleFrom(backgroundColor: Theme.of(ctx).colorScheme.error)
                : null,
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(confirmText),
          ),
        ],
      ),
    );
    return ok == true;
  }

  /// If an unfinished upload was persisted from a previous run, offer to resume
  /// it instead of starting a fresh recording.
  Future<void> _checkPendingThenStart() async {
    final svc = context.read<RecorderService>();
    final pending = await svc.restorePendingSession();
    if (pending == null) {
      if (mounted) await _confirmAndStart();
      return;
    }
    if (!mounted) return;
    final resume = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('发现未完成的上传'),
        content: Text(
            '「${pending.title}」还有分片未上传（已传 ${(pending.uploadedBytes / 1024).toStringAsFixed(0)} KB）。\n是否继续上传？'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('放弃'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('继续上传'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (resume == true) {
      setState(() => _resuming = true);
      try {
        await svc.retryPendingUpload();
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('补传完成，服务端正在转码')),
        );
        svc.clearSession();
        Navigator.of(context).pop(true);
      } catch (e) {
        if (!mounted) return;
        setState(() {
          _resuming = false;
          _error = '续传失败: $e';
        });
      }
    } else {
      // User discarded it: delete the server session and clear local state.
      await svc.abortRecording();
      if (mounted) await _confirmAndStart();
    }
  }

  Future<void> _confirmAndStart() async {
    final ok = await _confirmDialog('开始录音', '确定要开始录音吗？');
    if (!ok) {
      if (mounted) Navigator.of(context).pop();
      return;
    }
    await _start();
  }

  Future<void> _start() async {
    setState(() {
      _starting = true;
      _error = null;
    });
    try {
      await context.read<RecorderService>().startRecording();
    } catch (e) {
      setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  Future<void> _stop() async {
    final svc = context.read<RecorderService>();
    final ok = await _confirmDialog('停止录音', '停止并上传这段录音？');
    if (!ok) return;
    try {
      await svc.stopAndFinish();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('上传完成，服务端正在转码')),
      );
      svc.clearSession();
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString());
    }
  }

  /// Abort without uploading. Confirmation guards against accidental taps.
  Future<void> _cancelRecording() async {
    final svc = context.read<RecorderService>();
    final ok = await _confirmDialog(
      '取消录音',
      '确定要取消吗？本次录音将不会上传。',
      confirmText: '取消录音',
      danger: true,
    );
    if (!ok) return;
    await svc.abortRecording();
    if (mounted) Navigator.of(context).pop(false);
  }

  Future<void> _retry() async {
    final svc = context.read<RecorderService>();
    setState(() => _error = null);
    try {
      await svc.retryPendingUpload();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('补传完成，服务端正在转码')),
      );
      svc.clearSession();
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = '重试失败: $e');
    }
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  String _fmt(Duration d) {
    final m = (d.inMinutes % 60).toString().padLeft(2, '0');
    final s = (d.inSeconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final svc = context.watch<RecorderService>();
    final session = svc.session;
    final recording = svc.isRecording;

    // Block back navigation while recording is in flight.
    return PopScope(
      canPop: !recording,
      onPopInvoked: (didPop) {
        if (!didPop) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('请先停止录音')),
          );
        }
      },
      child: Scaffold(
        appBar: AppBar(title: const Text('录音')),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _PulseCircle(active: recording),
                const SizedBox(height: 28),
                Text(
                  _fmt(svc.elapsed),
                  style: Theme.of(context).textTheme.displaySmall?.copyWith(
                        fontFeatures: const [FontFeature.tabularFigures()],
                        fontWeight: FontWeight.w600,
                      ),
                ),
                const SizedBox(height: 8),
                Text(
                  recording
                      ? '正在录音 · 实时上传中'
                      : (_resuming
                          ? '正在续传未完成的分片…'
                          : (_starting ? '准备中…' : '已停止')),
                  style: TextStyle(color: Colors.grey.shade600),
                ),
                if (session != null) ...[
                  const SizedBox(height: 20),
                  _UploadStats(session: session),
                ],
                // Live transcription: text appears while recording continues.
                if (recording || svc.transcript.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  _LiveTranscript(transcript: svc.transcript, live: recording),
                ],
                if (_error != null) ...[
                  const SizedBox(height: 20),
                  Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                ],
                const SizedBox(height: 40),
                if (recording) ...[
                  SizedBox(
                    width: 200,
                    height: 56,
                    child: FilledButton.icon(
                      onPressed: _starting ? null : _stop,
                      icon: const Icon(Icons.stop),
                      label: const Text('停止并上传'),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextButton.icon(
                    onPressed: _starting ? null : _cancelRecording,
                    style: TextButton.styleFrom(
                      foregroundColor: Theme.of(context).colorScheme.error,
                    ),
                    icon: const Icon(Icons.delete_outline),
                    label: const Text('取消录音'),
                  ),
                ] else if (session?.error != null)
                  SizedBox(
                    width: 200,
                    height: 56,
                    child: FilledButton.icon(
                      onPressed: _retry,
                      icon: const Icon(Icons.refresh),
                      label: const Text('重试上传'),
                    ),
                  ),
                const SizedBox(height: 12),
                Text(
                  '分片大小约 ${RecorderService.chunkSeconds} 秒，弱网自动重试',
                  style: TextStyle(color: Colors.grey.shade500, fontSize: 12),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _UploadStats extends StatelessWidget {
  const _UploadStats({required this.session});

  final LocalSession session;

  @override
  Widget build(BuildContext context) {
    final uploaded = session.uploadedBytes / 1024;
    final chunks = session.nextSeq;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest.withOpacity(0.5),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.cloud_upload_outlined, size: 18),
          const SizedBox(width: 8),
          Text('已上传 $chunks 片 · ${uploaded.toStringAsFixed(0)} KB'),
          if (session.error != null) ...[
            const SizedBox(width: 8),
            Icon(Icons.error, size: 16, color: Theme.of(context).colorScheme.error),
          ],
        ],
      ),
    );
  }
}

/// Live transcript card shown while recording: the recognized text appears
/// and refines in place as the user speaks (same PCM stream as the upload).
class _LiveTranscript extends StatelessWidget {
  const _LiveTranscript({required this.transcript, required this.live});

  final String transcript;
  final bool live;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final primary = theme.colorScheme.primary;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFEDF0F5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (live)
                SizedBox(
                  width: 12,
                  height: 12,
                  child: CircularProgressIndicator(strokeWidth: 2, color: primary),
                )
              else
                Icon(Icons.subtitles_outlined, size: 16, color: primary),
              const SizedBox(width: 6),
              Text(live ? '实时转文字' : '转写内容',
                  style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: primary)),
            ],
          ),
          const SizedBox(height: 6),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 180),
            child: SingleChildScrollView(
              reverse: true,
              child: Text(
                transcript.isEmpty ? '开始说话后，这里会实时显示文字…' : transcript,
                style: TextStyle(
                  fontSize: 13.5,
                  height: 1.55,
                  color: transcript.isEmpty ? Colors.grey.shade500 : Colors.black87,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PulseCircle extends StatefulWidget {
  const _PulseCircle({required this.active});

  final bool active;

  @override
  State<_PulseCircle> createState() => _PulseCircleState();
}

class _PulseCircleState extends State<_PulseCircle> with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1200),
  );

  @override
  void initState() {
    super.initState();
    if (widget.active) _controller.repeat(reverse: true);
  }

  @override
  void didUpdateWidget(covariant _PulseCircle oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !_controller.isAnimating) {
      _controller.repeat(reverse: true);
    } else if (!widget.active && _controller.isAnimating) {
      _controller.stop();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.error;
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final scale = 1.0 + _controller.value * 0.12;
        return Transform.scale(
          scale: widget.active ? scale : 1.0,
          child: Container(
            width: 140,
            height: 140,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: color.withOpacity(widget.active ? 0.15 : 0.08),
              border: Border.all(color: color.withOpacity(0.5), width: 2),
            ),
            child: Icon(Icons.mic, size: 56, color: color),
          ),
        );
      },
    );
  }
}
