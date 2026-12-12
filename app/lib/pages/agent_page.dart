import 'dart:io';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:record/record.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/agent_service.dart';
import '../services/session_store.dart';
import '../widgets/agent_empty_view.dart';
import '../widgets/agent_login_view.dart';
import '../widgets/agent_message.dart';
import '../widgets/agent_model_ui.dart';
import '../widgets/agent_panels.dart';
import 'agent_sessions_page.dart';
import 'ai_recorder_page.dart';
import 'skills_page.dart';

class AgentPage extends StatefulWidget {
  const AgentPage({super.key});

  @override
  State<AgentPage> createState() => _AgentPageState();
}

class _AgentPageState extends State<AgentPage> {
  late final AgentService _svc;
  bool _ready = false;
  String? _error;
  List<String> _hot = [];
  List<Map<String, dynamic>> _sessions = [];
  final List<Msg> _msgs = [];
  int _sessionId = 0;
  String _roleKey = 'analyst';
  int _profileId = 0;
  List<Map<String, dynamic>> _models = const [];
  bool _streaming = false;
  Map<String, dynamic>? _clarify;
  Map<String, dynamic>? _pendingPlan;
  String _pendingPlanInput = '';
  final _input = TextEditingController();
  final _inputFocus = FocusNode();
  // Voice dictation state.
  final AudioRecorder _voiceRecorder = AudioRecorder();
  bool _recording = false;
  bool _transcribing = false;
  final _scroll = ScrollController();

  static const _kAgentToken = 'agent_token';
  static const _kAgentUser = 'agent_user';

  @override
  void initState() {
    super.initState();
    final api = context.read<AgentService>();
    _svc = api;
    WidgetsBinding.instance.addPostFrameCallback((_) => _boot());
  }

  Future<void> _boot() async {
    final session = context.read<SessionStore>();
    _svc.baseUrl = session.baseUrl;
    final prefs = await SharedPreferences.getInstance();
    final token = prefs.getString(_kAgentToken);
    if (token != null && token.isNotEmpty) {
      _svc.token = token;
      try {
        final me = await _svc.me();
        _roleKey = me['user']['role'] as String? ?? 'analyst';
        _ready = true;
        await _loadMeta();
      } catch (_) {
        await prefs.remove(_kAgentToken);
      }
    }
    if (mounted) setState(() {});
  }

  Future<void> _loadMeta() async {
    final results = await Future.wait([
      _svc.hotQuestions(),
      _svc.sessions(),
      _svc.models(),
    ]);
    if (!mounted) return;
    setState(() {
      _hot = results[0] as List<String>;
      _sessions = results[1] as List<Map<String, dynamic>>;
      _models = results[2] as List<Map<String, dynamic>>;
    });
  }

  Future<void> _login(String username, String password) async {
    setState(() => _error = null);
    try {
      final (token, user) = await _svc.login(username, password);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kAgentToken, token);
      await prefs.setString(_kAgentUser, jsonEncode(user));
      _svc.token = token;
      _roleKey = user['role'] as String? ?? 'analyst';
      if (mounted) setState(() => _ready = true);
      await _loadMeta();
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    }
  }

  Future<void> _newChat() async {
    setState(() {
      _sessionId = 0;
      _msgs.clear();
      _clarify = null;
    });
  }

  Future<void> _openSession(int id) async {
    try {
      final msgs = await _svc.messages(id);
      if (!mounted) return;
      setState(() {
        _sessionId = id;
        _msgs
          ..clear()
          ..addAll(msgs.where((m) => m['role'] != 'tool').map((m) {
            final msg = Msg(
              role: m['role'] as String,
              content: m['content'] as String? ?? '',
              reasoning: m['reasoning'] as String? ?? '',
            );
            final att = m['attachments'] as String?;
            if (att != null && att.isNotEmpty) {
              msg.attachments =
                  (jsonDecode(att) as List).cast<Map<String, dynamic>>();
            }
            final plan = m['plan'] as String?;
            if (plan != null && plan.isNotEmpty) {
              msg.plan = (jsonDecode(plan) as Map).cast<String, dynamic>();
            }
            final stats = m['stats'] as String?;
            if (stats != null && stats.isNotEmpty) {
              msg.stats = (jsonDecode(stats) as Map).cast<String, dynamic>();
              final tools = msg.stats!['tools'];
              if (tools is List) {
                msg.tools.addAll(
                    tools.map((e) => (e as Map).cast<String, dynamic>()));
              }
            }
            return msg;
          }));
        _clarify = null;
      });
    } catch (e) {
      _snack(e.toString());
    }
  }

  /// Starts or stops voice recording. On stop, the clip is sent to the server
  /// for transcription and the recognized text is appended to the input box.
  Future<void> _toggleVoice() async {
    if (_transcribing) return;
    if (_recording) {
      setState(() => _recording = false);
      try {
        final path = await _voiceRecorder.stop();
        if (path == null) return;
        setState(() => _transcribing = true);
        final bytes = await File(path).readAsBytes();
        final wav = _pcmToWav(bytes);
        final text = await _svc.transcribe(wav, filename: 'clip.wav', lang: 'zh');
        if (!mounted) return;
        if (text.isNotEmpty) {
          final existing = _input.text.trim();
          setState(() {
            _input.text = existing.isEmpty ? text : '$existing $text';
            _input.selection =
                TextSelection.collapsed(offset: _input.text.length);
          });
        } else {
          _snack('未识别到语音内容');
        }
      } catch (e) {
        _snack('语音识别失败: $e');
      } finally {
        if (mounted) setState(() => _transcribing = false);
      }
      return;
    }

    // start
    try {
      if (!await _voiceRecorder.hasPermission()) {
        _snack('需要麦克风权限');
        return;
      }
      final dir = await getTemporaryDirectory();
      final path = '${dir.path}/agent_voice_${DateTime.now().millisecondsSinceEpoch}.pcm';
      await _voiceRecorder.start(const RecordConfig(
        encoder: AudioEncoder.pcm16bits,
        sampleRate: 16000,
        numChannels: 1,
      ), path: path);
      setState(() => _recording = true);
    } catch (e) {
      _snack('无法开始录音: $e');
    }
  }

  /// Wraps raw 16k/mono PCM16 in a WAV header so ASR servers can decode it.
  List<int> _pcmToWav(List<int> pcm) {
    const sr = 16000, ch = 1, bits = 16;
    const byteRate = sr * ch * bits ~/ 8;
    const blockAlign = ch * bits ~/ 8;
    final dataLen = pcm.length;
    final header = <int>[
      ...'RIFF'.codeUnits, ..._le32(36 + dataLen), ...'WAVE'.codeUnits,
      ...'fmt '.codeUnits, ..._le32(16), ..._le16(1), ..._le16(ch),
      ..._le32(sr), ..._le32(byteRate), ..._le16(blockAlign), ..._le16(bits),
      ...'data'.codeUnits, ..._le32(dataLen),
    ];
    return [...header, ...pcm];
  }

  static List<int> _le32(int v) => [v & 0xff, (v >> 8) & 0xff, (v >> 16) & 0xff, (v >> 24) & 0xff];
  static List<int> _le16(int v) => [v & 0xff, (v >> 8) & 0xff];

  Future<void> _send({String? clarifyAnswer}) async {
    final text = _input.text.trim();
    if (text.isEmpty || _streaming) return;
    _input.clear();
    await _runTurn(text, clarifyAnswer: clarifyAnswer);
  }

  /// Runs one turn. When [planApproved] the server skips the plan gate.
  Future<void> _runTurn(String text,
      {String? clarifyAnswer,
      bool planApproved = false,
      String extra = ''}) async {
    if (_streaming) return;
    final isClarify = clarifyAnswer != null && _clarify != null;
    _clarify = null;
    final shown = isClarify
        ? '（补充）$clarifyAnswer'
        : (extra.isNotEmpty ? '$text （已确认：$extra）' : text);
    setState(() {
      _msgs.add(Msg(role: 'user', content: shown));
      _streaming = true;
    });

    final assistant = Msg(role: 'assistant');
    setState(() => _msgs.add(assistant));
    _scrollDown();

    try {
      if (_sessionId == 0) {
        _sessionId = await _svc.createSession(_roleKey);
      }
      final sendInput = extra.isNotEmpty ? '$text （用户确认：$extra）' : text;
      Map<String, dynamic>? pendingClarify;
      await for (final ev in _svc.chat(
        sessionId: _sessionId,
        roleKey: _roleKey,
        input: isClarify ? clarifyAnswer : sendInput,
        clarifyAnswer: isClarify ? clarifyAnswer : '',
        planApproved: planApproved,
        profileId: _profileId,
      )) {
        if (!mounted) continue;
        switch (ev.type) {
          case 'text':
            assistant.content += (ev.data as String? ?? '');
          case 'reasoning':
            assistant.reasoning += (ev.data as String? ?? '');
          case 'plan':
            assistant.plan = (ev.data as Map).cast<String, dynamic>();
          case 'stats':
            assistant.stats = (ev.data as Map).cast<String, dynamic>();
            final st = ev.data['tools'];
            if (st is List) {
              assistant.tools
                ..clear()
                ..addAll(st.map((e) => (e as Map).cast<String, dynamic>()));
            }
          case 'tool_start':
            assistant.tools.add({'name': ev.data['name'], 'preview': '调用中…'});
          case 'tool_result':
            final r = (ev.data['result'] as String? ?? '');
            final preview = r.length > 100 ? '${r.substring(0, 100)}…' : r;
            final existing = assistant.tools
                .where((t) => t['name'] == ev.data['name'])
                .toList();
            if (existing.isNotEmpty) {
              existing.first['preview'] = preview;
              existing.first['elapsed_ms'] = ev.data['elapsed_ms'];
            } else {
              assistant.tools.add({
                'name': ev.data['name'],
                'preview': preview,
                'elapsed_ms': ev.data['elapsed_ms'],
              });
            }
          case 'clarify':
            pendingClarify = (ev.data as Map).cast<String, dynamic>();
          case 'error':
            assistant.content += ' [错误] ${ev.data}';
        }
        setState(() {});
        _scrollDown();
      }
      final pending = pendingClarify;
      final plan = assistant.plan;
      if (plan != null &&
          plan['needs_input'] == true &&
          !planApproved &&
          mounted) {
        if (assistant.content.isEmpty) {
          assistant.content = plan['summary'] as String? ?? '';
        }
        // Show the inline confirmation panel above the input instead of a modal.
        setState(() {
          _pendingPlan = plan;
          _pendingPlanInput = text;
        });
        _scrollDown();
      } else if (pending != null && mounted) {
        setState(() {
          _clarify = pending;
          if (assistant.content.isEmpty) {
            assistant.content = (pending['question'] as String?) ?? '';
          }
        });
      }
    } catch (e) {
      assistant.content += ' [错误] $e';
    } finally {
      if (mounted) {
        setState(() => _streaming = false);
        _loadMeta();
      }
    }
  }

  /// Called by the inline plan panel when the user confirms.
  Future<void> _approvePlan(String extra) async {
    final input = _pendingPlanInput;
    setState(() => _pendingPlan = null);
    if (extra.isNotEmpty) {
      _msgs.add(Msg(role: 'user', content: '（确认条件）$extra'));
    }
    await _runTurn(input, planApproved: true, extra: extra);
  }

  void _cancelPlan() => setState(() => _pendingPlan = null);

  void _scrollDown() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.animateTo(_scroll.position.maxScrollExtent,
            duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
      }
    });
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  void dispose() {
    _input.dispose();
    _inputFocus.dispose();
    _scroll.dispose();
    _voiceRecorder.dispose();
    super.dispose();
  }

  /// Opens the full-screen recorder page, then refreshes the session list
  /// because a new note may have been created.
  Future<void> _openRecorder() async {
    await Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => const AiRecorderPage()));
    if (mounted) await _loadMeta();
  }

  Future<void> _openSkills() async {
    await Navigator.of(context).push(
        MaterialPageRoute(builder: (_) => const SkillsPage()));
    if (mounted) await _loadMeta();
  }

  static const _roles = [
    ('analyst', '数据分析专家', '擅长业务数据查询、统计与图表解读'),
    ('ops', '运维专家', '擅长设备、录音与系统运行状态排查'),
    ('admin', '管理专家', '可访问全部工具与知识库的管理视角'),
    ('viewer', '访客模式', '只读问答，不执行敏感操作'),
  ];

  /// Expert picker opened from the shortcut bar, mirroring Yuanbao's 专家 entry.
  void _showExperts() {
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text('选择专家',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
            ),
            for (final (key, name, desc) in _roles)
              ListTile(
                leading: CircleAvatar(
                  radius: 18,
                  backgroundColor: const Color(0xFFEFF6FF),
                  child: Icon(
                    key == 'analyst'
                        ? Icons.insights_outlined
                        : key == 'ops'
                            ? Icons.settings_suggest_outlined
                            : key == 'admin'
                                ? Icons.verified_user_outlined
                                : Icons.person_outline,
                    size: 18,
                    color: const Color(0xFF2563EB),
                  ),
                ),
                title: Text(name, style: const TextStyle(fontSize: 14)),
                subtitle: Text(desc,
                    style: const TextStyle(fontSize: 12, color: Color(0xFF64748B))),
                trailing: key == _roleKey
                    ? const Icon(Icons.check, size: 18, color: Color(0xFF2563EB))
                    : null,
                onTap: () {
                  Navigator.pop(ctx);
                  setState(() => _roleKey = key);
                  _inputFocus.requestFocus();
                },
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  /// Horizontal shortcut bar directly above the composer: 对话 / 专家 / 录音笔 / 技能.
  Widget _shortcutBar() {
    final primary = Theme.of(context).colorScheme.primary;
    Widget item(IconData icon, String label, bool active, VoidCallback onTap) {
      return InkWell(
        borderRadius: BorderRadius.circular(18),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: active ? primary.withOpacity(0.10) : Colors.transparent,
            borderRadius: BorderRadius.circular(18),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon,
                size: 16,
                color: active ? primary : const Color(0xFF64748B)),
            const SizedBox(width: 4),
            Text(label,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                  color: active ? primary : const Color(0xFF475569),
                )),
          ]),
        ),
      );
    }

    return SizedBox(
      height: 36,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        children: [
          item(Icons.chat_bubble_outline, '对话', true, () {
            _newChat();
            _inputFocus.requestFocus();
          }),
          const SizedBox(width: 4),
          item(Icons.workspace_premium_outlined, '专家', _roleKey != 'analyst',
              _showExperts),
          const SizedBox(width: 4),
          item(Icons.mic_none_outlined, '录音笔', false, _openRecorder),
          const SizedBox(width: 4),
          item(Icons.extension_outlined, '技能', false, _openSkills),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_ready) return LoginView(onLogin: _login, error: _error);
    return Scaffold(
      appBar: AppBar(
        title: const Text('智能助手'),
        actions: [
          ModelSelector(
            models: _models,
            value: _profileId,
            onChanged: (id) => setState(() => _profileId = id),
          ),
          IconButton(
            tooltip: '历史会话',
            icon: const Icon(Icons.history),
            onPressed: _showSessions,
          ),
          IconButton(
              tooltip: '新会话',
              icon: const Icon(Icons.add_comment_outlined),
              onPressed: _newChat),
          IconButton(
              tooltip: '模型配置',
              icon: const Icon(Icons.tune),
              onPressed: _openModelConfig),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: _msgs.isEmpty
                ? EmptyView(
                    hot: _hot,
                    onPick: (q) {
                      _input.text = q;
                      _send();
                    })
                : ListView.builder(
                    controller: _scroll,
                    padding: const EdgeInsets.all(14),
                    itemCount: _msgs.length,
                    itemBuilder: (context, i) => Bubble(msg: _msgs[i]),
                  ),
          ),
          // Inline confirmation panels stack above the input, full width.
          if (_pendingPlan != null)
            InlinePlanPanel(
              plan: _pendingPlan!,
              onCancel: _cancelPlan,
              onApprove: _approvePlan,
            ),
          if (_clarify != null)
            InlineClarifyPanel(
              clarify: _clarify!,
              onCancel: () => setState(() => _clarify = null),
              onSubmit: (answer) {
                setState(() => _clarify = null);
                _send(clarifyAnswer: answer);
              },
            ),
          SafeArea(
            top: false,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Yuanbao-style shortcut bar sits directly above the composer.
                _shortcutBar(),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _input,
                          focusNode: _inputFocus,
                          minLines: 1,
                          maxLines: 4,
                          decoration: InputDecoration(
                            hintText: _recording
                                ? '录音中，点击麦克风停止并转写…'
                                : '输入问题…',
                            isDense: true,
                            border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(12)),
                            contentPadding: const EdgeInsets.symmetric(
                                horizontal: 14, vertical: 12),
                          ),
                          onSubmitted: (_) => _send(),
                        ),
                      ),
                      const SizedBox(width: 6),
                      // Voice input: tap to record, tap again to transcribe into the box.
                      IconButton.filledTonal(
                        tooltip: _recording ? '停止并转写' : '语音输入',
                        onPressed: _streaming ? null : _toggleVoice,
                        icon: _transcribing
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(strokeWidth: 2))
                            : Icon(_recording ? Icons.stop_circle : Icons.mic),
                        color: _recording
                            ? Theme.of(context).colorScheme.error
                            : null,
                      ),
                      const SizedBox(width: 6),
                      IconButton.filled(
                        onPressed: _streaming ? null : () => _send(),
                        icon: _streaming
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(strokeWidth: 2))
                            : const Icon(Icons.send),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _openModelConfig() async {
    try {
      final cfg = await _svc.getLLM();
      if (!mounted) return;
      final saved = await showDialog<bool>(
        context: context,
        builder: (_) => ModelConfigDialog(svc: _svc, initial: cfg),
      );
      if (saved == true) _snack('模型配置已保存，立即生效');
    } catch (e) {
      _snack('无法读取配置（需要管理员权限）');
    }
  }

  Future<void> _showSessions() async {
    await _loadMeta();
    if (!mounted) return;
    final picked = await Navigator.of(context).push<int>(
      MaterialPageRoute(
        builder: (_) => AgentSessionsPage(
          sessions: _sessions,
          currentId: _sessionId,
          onDelete: (id) async {
            await _svc.deleteSession(id);
            if (id == _sessionId) {
              // Deleting the open session resets the chat view.
              setState(() {
                _sessionId = 0;
                _msgs.clear();
                _clarify = null;
                _pendingPlan = null;
              });
            }
          },
          onDeleteAll: () async {
            await _svc.deleteAllSessions();
            setState(() {
              _sessions = [];
              _sessionId = 0;
              _msgs.clear();
              _clarify = null;
              _pendingPlan = null;
            });
          },
        ),
      ),
    );
    if (picked != null && mounted) {
      await _openSession(picked);
    }
    if (mounted) await _loadMeta();
  }
}
