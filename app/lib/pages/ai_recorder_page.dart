import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:record/record.dart';

import '../services/agent_service.dart';
import '../services/asr_stream_service.dart';

/// AI 录音笔：录音 → 服务端转写 → AI 生成摘要/待办 → 保存为笔记。
class AiRecorderPage extends StatefulWidget {
  const AiRecorderPage({super.key});

  @override
  State<AiRecorderPage> createState() => _AiRecorderPageState();
}

class _AiRecorderPageState extends State<AiRecorderPage> {
  final _recorder = AudioRecorder();
  final _title = TextEditingController();
  final _transcript = TextEditingController();
  final _scroll = ScrollController();

  bool _recording = false;
  bool _busy = false;
  String _status = '';
  // Live streaming transcription while recording (边录边转文字).
  AsrStreamService? _asr;
  StreamSubscription<Uint8List>? _pcmSub;
  String _committed = '';
  String _interim = '';
  DateTime? _startedAt;
  List<Map<String, dynamic>> _notes = const [];
  final int _profileId = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadNotes());
  }

  @override
  void dispose() {
    _pcmSub?.cancel();
    _asr?.close();
    _recorder.dispose();
    _title.dispose();
    _transcript.dispose();
    _scroll.dispose();
    super.dispose();
  }

  Future<void> _loadNotes() async {
    try {
      final items = await context.read<AgentService>().notes();
      if (mounted) setState(() => _notes = items);
    } catch (_) {}
  }

  static String _join(String a, String b) {
    if (a.isEmpty) return b;
    if (b.isEmpty) return a;
    return '$a$b';
  }

  void _applyTranscript() {
    _transcript.text = _join(_committed, _interim).trim();
  }

  Future<void> _toggleRecord() async {
    final svc = context.read<AgentService>();
    if (_recording) {
      setState(() => _recording = false);
      await _pcmSub?.cancel();
      _pcmSub = null;
      try {
        final path = await _recorder.stop();
        // The WebSocket stream already transcribed most of the clip; flush
        // the tail and use that text when available.
        final asr = _asr;
        _asr = null;
        if (asr != null) {
          setState(() {
            _busy = true;
            _status = '转写中…';
          });
          await asr.close();
        }
        if (path != null) {
          final tail = await File(path).readAsBytes();
          if (tail.isNotEmpty && _committed.isEmpty && _interim.isEmpty) {
            // Stream unavailable: fall back to one-shot transcription of the
            // recorded clip so the user still gets the text.
            final text = await svc.transcribe(_pcmToWav(tail), filename: 'note.wav');
            if (mounted) _committed = text.trim();
          }
          try {
            await File(path).delete();
          } catch (_) {}
        }
        if (!mounted) return;
        _applyTranscript();
        setState(() {
          _status = _transcript.text.isEmpty ? '未识别到内容' : '转写完成，可生成纪要';
        });
      } catch (e) {
        if (mounted) setState(() => _status = '转写失败: $e');
      } finally {
        if (mounted) setState(() => _busy = false);
      }
      return;
    }

    try {
      if (!await _recorder.hasPermission()) {
        setState(() => _status = '需要麦克风权限');
        return;
      }
      _committed = '';
      _interim = '';
      _transcript.clear();
      // Connect the streaming transcriber first, then pipe every PCM frame
      // both into the legacy file sink and the WebSocket.
      final asr = AsrStreamService(() => svc.asrStreamUri());
      asr.onText = (text, isFinal) {
        if (!mounted) return;
        if (isFinal) {
          if (_interim.isNotEmpty) _committed = _join(_committed, _interim);
          _interim = '';
        } else {
          _interim = text;
        }
        _applyTranscript();
        setState(() {});
      };
      asr.onError = (_) {};
      try {
        await asr.connect();
        _asr = asr;
      } catch (_) {
        _asr = null;
      }
      final stream = await _recorder.startStream(const RecordConfig(
        encoder: AudioEncoder.pcm16bits,
        sampleRate: 16000,
        numChannels: 1,
      ));
      _pcmSub = stream.listen((data) {
        _asr?.addPcm(data);
      }, onError: (Object e) {
        if (mounted) setState(() => _status = '录音错误: $e');
      });
      setState(() {
        _recording = true;
        _startedAt = DateTime.now();
        _status = '录音中，可在下方实时查看转写…';
      });
    } catch (e) {
      setState(() => _status = '无法开始录音: $e');
    }
  }

  Future<void> _saveWithSummary() async {
    final text = _transcript.text.trim();
    if (text.isEmpty) return;
    setState(() {
      _busy = true;
      _status = 'AI 生成纪要中…';
    });
    try {
      final note = await context.read<AgentService>().createNote(
            transcript: text,
            title: _title.text.trim(),
            durationMs: _startedAt == null
                ? 0
                : DateTime.now().difference(_startedAt!).inMilliseconds,
            generate: true,
            profileId: _profileId,
          );
      if (!mounted) return;
      setState(() {
        _status = '已保存笔记';
        _title.clear();
        _transcript.clear();
      });
      await _loadNotes();
      if (!mounted) return;
      await Navigator.of(context).push(MaterialPageRoute(
        builder: (_) => NoteDetailPage(note: note),
      ));
    } catch (e) {
      if (mounted) setState(() => _status = '保存失败: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  List<int> _pcmToWav(List<int> pcm) {
    const sr = 16000, ch = 1, bits = 16;
    const byteRate = sr * ch * bits ~/ 8;
    const blockAlign = ch * bits ~/ 8;
    final dataLen = pcm.length;
    return [
      ...'RIFF'.codeUnits, ..._le32(36 + dataLen), ...'WAVE'.codeUnits,
      ...'fmt '.codeUnits, ..._le32(16), ..._le16(1), ..._le16(ch),
      ..._le32(sr), ..._le32(byteRate), ..._le16(blockAlign), ..._le16(bits),
      ...'data'.codeUnits, ..._le32(dataLen),
      ...pcm,
    ];
  }

  static List<int> _le32(int v) =>
      [v & 0xff, (v >> 8) & 0xff, (v >> 16) & 0xff, (v >> 24) & 0xff];
  static List<int> _le16(int v) => [v & 0xff, (v >> 8) & 0xff];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('AI 录音笔')),
      body: ListView(
        controller: _scroll,
        padding: const EdgeInsets.all(14),
        children: [
          _recordCard(theme),
          const SizedBox(height: 14),
          if (_recording || _transcript.text.isNotEmpty) _transcriptCard(theme),
          if (_notes.isNotEmpty) ...[
            const SizedBox(height: 18),
            Text('历史笔记', style: theme.textTheme.titleSmall),
            const SizedBox(height: 8),
            ..._notes.map((n) => Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  child: ListTile(
                    leading: const Icon(Icons.description_outlined),
                    title: Text(n['title'] ?? '未命名',
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text(
                      (n['summary'] as String?)?.isNotEmpty == true
                          ? n['summary']
                          : (n['transcript'] as String? ?? ''),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 12),
                    ),
                    trailing: IconButton(
                      icon: const Icon(Icons.delete_outline, size: 18),
                      onPressed: () async {
                        await context
                            .read<AgentService>()
                            .deleteNote((n['id'] as num).toInt());
                        await _loadNotes();
                      },
                    ),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => NoteDetailPage(note: n)),
                    ),
                  ),
                )),
          ],
        ],
      ),
    );
  }

  Widget _recordCard(ThemeData theme) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFEDF0F5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextField(
            controller: _title,
            decoration: const InputDecoration(
              labelText: '标题（可选）',
              isDense: true,
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 16),
          Center(
            child: GestureDetector(
              onTap: _busy ? null : _toggleRecord,
              child: Container(
                width: 112,
                height: 112,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: (_recording ? theme.colorScheme.error : theme.colorScheme.primary)
                      .withOpacity(0.12),
                  border: Border.all(
                    color: _recording
                        ? theme.colorScheme.error
                        : theme.colorScheme.primary,
                    width: 2,
                  ),
                ),
                child: Icon(
                  _recording ? Icons.stop : Icons.mic,
                  size: 44,
                  color: _recording
                      ? theme.colorScheme.error
                      : theme.colorScheme.primary,
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),
          Center(
            child: Text(
              _recording ? '录音中，点击停止并转写' : '点击开始录音',
              style: TextStyle(fontSize: 13, color: Colors.grey.shade600),
            ),
          ),
          if (_status.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Center(
                child: Text(_status,
                    style: TextStyle(
                        fontSize: 12, color: theme.colorScheme.primary)),
              ),
            ),
        ],
      ),
    );
  }

  Widget _transcriptCard(ThemeData theme) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFEDF0F5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(_recording ? '实时转写' : '转写内容', style: theme.textTheme.titleSmall),
          const SizedBox(height: 8),
          TextField(
            controller: _transcript,
            minLines: 4,
            maxLines: 12,
            decoration: const InputDecoration(
              border: OutlineInputBorder(),
              isDense: true,
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: _busy ? null : _saveWithSummary,
              icon: _busy
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.auto_awesome),
              label: Text(_busy ? '处理中…' : 'AI 生成摘要与待办并保存'),
            ),
          ),
        ],
      ),
    );
  }
}

/// Shows a note's transcript, AI summary, action items, and a Q&A box.
class NoteDetailPage extends StatefulWidget {
  const NoteDetailPage({super.key, required this.note});
  final Map<String, dynamic> note;

  @override
  State<NoteDetailPage> createState() => _NoteDetailPageState();
}

class _NoteDetailPageState extends State<NoteDetailPage> {
  final _q = TextEditingController();
  final List<Map<String, String>> _qa = [];
  bool _asking = false;

  @override
  void initState() {
    super.initState();
    final raw = widget.note['qna'] as String?;
    if (raw != null && raw.isNotEmpty) {
      try {
        for (final e in (raw as dynamic)) {
          _qa.add({'q': '${e['q']}', 'a': '${e['a']}'});
        }
      } catch (_) {}
    }
  }

  @override
  void dispose() {
    _q.dispose();
    super.dispose();
  }

  Future<void> _ask() async {
    final q = _q.text.trim();
    if (q.isEmpty || _asking) return;
    setState(() {
      _asking = true;
      _qa.add({'q': q, 'a': ''});
      _q.clear();
    });
    try {
      final a = await context
          .read<AgentService>()
          .askNote((widget.note['id'] as num).toInt(), q);
      if (mounted) setState(() => _qa.last['a'] = a);
    } catch (e) {
      if (mounted) setState(() => _qa.last['a'] = '失败: $e');
    } finally {
      if (mounted) setState(() => _asking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final n = widget.note;
    final summary = (n['summary'] as String?) ?? '';
    final actions = (n['actions'] as String?) ?? '';
    final transcript = (n['transcript'] as String?) ?? '';
    return Scaffold(
      appBar: AppBar(title: Text(n['title'] ?? '笔记')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (summary.isNotEmpty) _section('AI 摘要', summary),
          if (actions.isNotEmpty) _section('待办事项', actions),
          _section('转写全文', transcript),
          const Divider(height: 28),
          Text('向笔记提问', style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: 8),
          ..._qa.map((e) => Card(
                color: const Color(0xFFF7F8FA),
                child: Padding(
                  padding: const EdgeInsets.all(10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Q: ${e['q']}',
                          style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                      const SizedBox(height: 4),
                      Text(e['a']!.isEmpty ? '思考中…' : 'A: ${e['a']}',
                          style: const TextStyle(fontSize: 13)),
                    ],
                  ),
                ),
              )),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _q,
                  decoration: const InputDecoration(
                    hintText: '问关于这段录音的问题…',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                  onSubmitted: (_) => _ask(),
                ),
              ),
              const SizedBox(width: 8),
              IconButton.filled(
                onPressed: _asking ? null : _ask,
                icon: _asking
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.send),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _section(String title, String body) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFEDF0F5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          SelectableText(body, style: const TextStyle(fontSize: 13.5, height: 1.55)),
        ],
      ),
    );
  }
}
