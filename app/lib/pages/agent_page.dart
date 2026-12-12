import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:provider/provider.dart';
import 'package:record/record.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/agent_service.dart';
import '../services/session_store.dart';
import 'agent_sessions_page.dart';
import 'ai_recorder_page.dart';
import 'skills_page.dart';

/// A lightweight message shown in the agent chat.
class _Msg {
  _Msg({required this.role, this.content = '', this.reasoning = ''});
  final String role; // user | assistant
  String content;
  String reasoning;
  List<Map<String, dynamic>>? attachments;
  final List<Map<String, dynamic>> tools = [];
  Map<String, dynamic>? stats; // elapsed/tokens/tools from server
  Map<String, dynamic>? plan; // proposed execution plan
}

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
  final List<_Msg> _msgs = [];
  int _sessionId = 0;
  String _roleKey = 'analyst';
  int _profileId = 0;
  List<Map<String, dynamic>> _models = const [];
  bool _streaming = false;
  Map<String, dynamic>? _clarify;
  Map<String, dynamic>? _pendingPlan;
  String _pendingPlanInput = '';
  final _input = TextEditingController();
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
            final msg = _Msg(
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
      _msgs.add(_Msg(role: 'user', content: shown));
      _streaming = true;
    });

    final assistant = _Msg(role: 'assistant');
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
      _msgs.add(_Msg(role: 'user', content: '（确认条件）$extra'));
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
    _scroll.dispose();
    _voiceRecorder.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!_ready) return _LoginView(onLogin: _login, error: _error);
    return Scaffold(
      appBar: AppBar(
        title: const Text('智能助手'),
        actions: [
          DropdownButton<String>(
            value: _roleKey,
            underline: const SizedBox(),
            items: const [
              DropdownMenuItem(value: 'analyst', child: Text('数据分析')),
              DropdownMenuItem(value: 'ops', child: Text('运维')),
              DropdownMenuItem(value: 'admin', child: Text('管理员')),
              DropdownMenuItem(value: 'viewer', child: Text('访客')),
            ],
            onChanged: (v) => setState(() => _roleKey = v ?? 'analyst'),
          ),
          _ModelSelector(
            models: _models,
            value: _profileId,
            onChanged: (id) => setState(() => _profileId = id),
          ),
          PopupMenuButton<String>(
            tooltip: '更多',
            icon: const Icon(Icons.apps),
            onSelected: (v) {
              if (v == 'recorder') {
                Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => const AiRecorderPage()));
              } else if (v == 'skills') {
                Navigator.of(context).push(MaterialPageRoute(
                    builder: (_) => const SkillsPage()));
              }
            },
            itemBuilder: (_) => const [
              PopupMenuItem(value: 'recorder', child: Text('AI 录音笔')),
              PopupMenuItem(value: 'skills', child: Text('技能')),
            ],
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
                ? _EmptyView(
                    hot: _hot,
                    onPick: (q) {
                      _input.text = q;
                      _send();
                    })
                : ListView.builder(
                    controller: _scroll,
                    padding: const EdgeInsets.all(14),
                    itemCount: _msgs.length,
                    itemBuilder: (context, i) => _Bubble(msg: _msgs[i]),
                  ),
          ),
          // Inline confirmation panels stack above the input, full width.
          if (_pendingPlan != null)
            _InlinePlanPanel(
              plan: _pendingPlan!,
              onCancel: _cancelPlan,
              onApprove: _approvePlan,
            ),
          if (_clarify != null)
            _InlineClarifyPanel(
              clarify: _clarify!,
              onCancel: () => setState(() => _clarify = null),
              onSubmit: (answer) {
                setState(() => _clarify = null);
                _send(clarifyAnswer: answer);
              },
            ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 12, 10),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Expanded(
                    child: TextField(
                      controller: _input,
                      minLines: 1,
                      maxLines: 4,
                      decoration: InputDecoration(
                        hintText: '输入问题…',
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
                    color: _recording ? Theme.of(context).colorScheme.error : null,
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
        builder: (_) => _ModelConfigDialog(svc: _svc, initial: cfg),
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

class _LoginView extends StatefulWidget {
  const _LoginView({required this.onLogin, this.error});
  final Future<void> Function(String, String) onLogin;
  final String? error;

  @override
  State<_LoginView> createState() => _LoginViewState();
}

class _LoginViewState extends State<_LoginView> {
  final _u = TextEditingController();
  final _p = TextEditingController();
  bool _busy = false;

  @override
  void dispose() {
    _u.dispose();
    _p.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('智能助手 · 登录')),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Icon(Icons.psychology, size: 56),
              const SizedBox(height: 12),
              TextField(
                controller: _u,
                decoration: const InputDecoration(
                    labelText: '用户名', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _p,
                obscureText: true,
                decoration: const InputDecoration(
                    labelText: '密码', border: OutlineInputBorder()),
                onSubmitted: (_) => _submit(),
              ),
              if (widget.error != null) ...[
                const SizedBox(height: 10),
                Text(widget.error!,
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error)),
              ],
              const SizedBox(height: 18),
              FilledButton(
                onPressed: _busy ? null : _submit,
                child: _busy
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Text('登录'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _submit() async {
    if (_busy) return;
    setState(() => _busy = true);
    await widget.onLogin(_u.text.trim(), _p.text);
    if (mounted) setState(() => _busy = false);
  }
}

class _EmptyView extends StatelessWidget {
  const _EmptyView({required this.hot, required this.onPick});
  final List<String> hot;
  final ValueChanged<String> onPick;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 48, 20, 20),
      children: [
        // Icon must be centered and size-bounded, otherwise it stretches to
        // fill the row width and renders as a large grey block.
        Center(
          child: Container(
            width: 72,
            height: 72,
            decoration: BoxDecoration(
              color: theme.colorScheme.primaryContainer.withOpacity(0.6),
              shape: BoxShape.circle,
            ),
            child: Icon(Icons.auto_awesome,
                size: 36, color: theme.colorScheme.primary),
          ),
        ),
        const SizedBox(height: 16),
        Text('智能助手',
            textAlign: TextAlign.center,
            style: theme.textTheme.titleMedium
                ?.copyWith(fontWeight: FontWeight.w600)),
        const SizedBox(height: 6),
        Text('可以问知识库，也可以直接分析业务数据',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 13, color: Colors.grey.shade600)),
        if (hot.isNotEmpty) ...[
          const SizedBox(height: 32),
          Text('热门问题', style: theme.textTheme.titleSmall),
          const SizedBox(height: 10),
          ...hot.map((q) => Card(
                margin: const EdgeInsets.only(bottom: 8),
                child: ListTile(
                  dense: true,
                  leading: const Icon(Icons.north_east, size: 16),
                  title: Text(q, style: const TextStyle(fontSize: 13)),
                  onTap: () => onPick(q),
                ),
              )),
        ] else ...[
          const SizedBox(height: 32),
          _HintChip(
            text: '试试：帮我看下最近的录音统计，用柱状图',
            onTap: () => onPick('帮我看下最近的录音统计，用柱状图'),
          ),
          _HintChip(
            text: '试试：知识库里录音怎么用',
            onTap: () => onPick('知识库里录音怎么用'),
          ),
        ],
      ],
    );
  }
}

/// A tappable example prompt shown when there are no hot questions.
class _HintChip extends StatelessWidget {
  const _HintChip({required this.text, required this.onTap});
  final String text;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: const Color(0xFFF1F5F9),
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                const Icon(Icons.lightbulb_outline, size: 16, color: Colors.amber),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(text,
                      style: TextStyle(
                          fontSize: 12.5, color: Colors.grey.shade700)),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Compact Markdown style tuned for chat bubbles.
MarkdownStyleSheet _mdStyle(BuildContext context) {
  const base = TextStyle(fontSize: 14, height: 1.55, color: Colors.black87);
  return MarkdownStyleSheet(
    p: base,
    h1: base.copyWith(fontSize: 19, fontWeight: FontWeight.bold, height: 1.4),
    h2: base.copyWith(fontSize: 17, fontWeight: FontWeight.bold, height: 1.4),
    h3: base.copyWith(fontSize: 15.5, fontWeight: FontWeight.w600),
    listBullet: base,
    strong: base.copyWith(fontWeight: FontWeight.bold),
    em: base.copyWith(fontStyle: FontStyle.italic),
    blockquote: base.copyWith(color: Colors.black54),
    blockquoteDecoration: const BoxDecoration(
      color: Color(0xFFF8FAFC),
      border: Border(left: BorderSide(color: Color(0xFFCBD5E1), width: 3)),
    ),
    code: const TextStyle(
      fontFamily: 'monospace',
      fontSize: 12.5,
      backgroundColor: Color(0xFFF1F5F9),
      color: Color(0xFF0F172A),
    ),
    codeblockDecoration: BoxDecoration(
      color: const Color(0xFFF1F5F9),
      borderRadius: BorderRadius.circular(8),
    ),
    codeblockPadding: const EdgeInsets.all(10),
    tableHead: base.copyWith(fontWeight: FontWeight.bold, fontSize: 12.5),
    tableBody: base.copyWith(fontSize: 12.5),
    tableBorder: TableBorder.all(color: const Color(0xFFE5E7EB), width: 1),
    horizontalRuleDecoration: const BoxDecoration(
      border: Border(top: BorderSide(color: Color(0xFFE5E7EB))),
    ),
    blockSpacing: 8,
    listIndent: 18,
  );
}

class _Bubble extends StatelessWidget {
  const _Bubble({required this.msg});
  final _Msg msg;

  @override
  Widget build(BuildContext context) {
    final isUser = msg.role == 'user';
    final primary = Theme.of(context).colorScheme.primary;
    if (isUser) {
      return Align(
        alignment: Alignment.centerRight,
        child: GestureDetector(
          onLongPress: () {
            Clipboard.setData(ClipboardData(text: msg.content));
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('已复制'), duration: Duration(seconds: 1)),
            );
          },
          child: Container(
            constraints: BoxConstraints(
              maxWidth: MediaQuery.of(context).size.width * 0.78,
            ),
            margin: const EdgeInsets.fromLTRB(40, 6, 0, 6),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: primary,
              borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(14),
                topRight: Radius.circular(14),
                bottomLeft: Radius.circular(14),
                bottomRight: Radius.circular(4),
              ),
            ),
            child: SelectableText(
              msg.content,
              style: const TextStyle(
                  fontSize: 14.5, height: 1.5, color: Colors.white),
            ),
          ),
        ),
      );
    }
    // Assistant message: a large rounded white card (Yuanbao-style) that holds
    // reasoning, plan, markdown, attachments (tables/charts) and a collapsible
    // tool-call row, with a muted stats footer.
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 8),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFEDF0F5)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.04),
            blurRadius: 12,
            offset: const Offset(0, 2),
          )
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (msg.reasoning.isNotEmpty) _ReasoningRow(reasoning: msg.reasoning),
          if (msg.plan != null) _PlanBox(plan: msg.plan!),
          if (msg.content.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: MarkdownBody(
                data: msg.content,
                selectable: true,
                styleSheet: _mdStyle(context),
              ),
            ),
          if (msg.attachments != null) _Attachments(atts: msg.attachments!),
          if (msg.tools.isNotEmpty) _ToolPanel(tools: msg.tools),
          if (msg.stats != null) _StatsLine(stats: msg.stats!),
        ],
      ),
    );
  }
}

/// Yuanbao-style "思考过程" row: label + chevron, expands to show the reasoning.
class _ReasoningRow extends StatefulWidget {
  const _ReasoningRow({required this.reasoning});
  final String reasoning;

  @override
  State<_ReasoningRow> createState() => _ReasoningRowState();
}

class _ReasoningRowState extends State<_ReasoningRow> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => setState(() => _open = !_open),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(
              children: [
                Text('思考过程',
                    style: TextStyle(
                        fontSize: 13, color: Colors.grey.shade600)),
                const Spacer(),
                AnimatedRotation(
                  turns: _open ? 0.5 : 0,
                  duration: const Duration(milliseconds: 150),
                  child: Icon(Icons.keyboard_arrow_down,
                      size: 20, color: Colors.grey.shade500),
                ),
              ],
            ),
          ),
        ),
        if (_open)
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 6),
            child: Text(
              widget.reasoning,
              style: TextStyle(
                  fontSize: 12.5, height: 1.55, color: Colors.grey.shade700),
            ),
          ),
        const Divider(height: 14, color: Color(0xFFF1F5F9)),
      ],
    );
  }
}

class _Attachments extends StatelessWidget {
  const _Attachments({required this.atts});
  final List<Map<String, dynamic>> atts;

  @override
  Widget build(BuildContext context) {
    final widgets = <Widget>[];
    for (final a in atts) {
      if (a['kind'] == 'table') {
        final cols = (a['columns'] as List).cast<String>();
        final rows = (a['rows'] as List).cast<List>();
        widgets.add(Padding(
          padding: const EdgeInsets.only(top: 8),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: DataTable(
              columnSpacing: 16,
              headingRowHeight: 34,
              dataRowMinHeight: 30,
              dataRowMaxHeight: 34,
              columns: cols
                  .map((c) => DataColumn(
                      label: Text(c, style: const TextStyle(fontSize: 12))))
                  .toList(),
              rows: rows
                  .take(12)
                  .map((r) => DataRow(
                        cells: r
                            .map((c) => DataCell(Text('$c',
                                style: const TextStyle(fontSize: 12))))
                            .toList(),
                      ))
                  .toList(),
            ),
          ),
        ));
        if (rows.length > 12) {
          widgets.add(Text('共 ${rows.length} 行，仅显示前 12 行',
              style: const TextStyle(fontSize: 11, color: Colors.grey)));
        }
      } else if (a['kind'] == 'sources') {
        final items = (a['items'] as List).cast<Map>();
        widgets.add(Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('引用来源',
                  style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      color: Colors.grey)),
              ...items.map((s) => Text('· ${s['title']}',
                  style: const TextStyle(fontSize: 11, color: Colors.grey))),
            ],
          ),
        ));
      } else if (a['kind'] == 'chart') {
        final spec = (a['spec'] as Map?)?.cast<String, dynamic>();
        if (spec != null) {
          widgets.add(Padding(
            padding: const EdgeInsets.only(top: 8),
            child: _ChartView(spec: spec),
          ));
        }
      }
    }
    return Column(
        crossAxisAlignment: CrossAxisAlignment.start, children: widgets);
  }
}

class _ModelConfigDialog extends StatefulWidget {
  const _ModelConfigDialog({required this.svc, required this.initial});
  final AgentService svc;
  final Map<String, dynamic> initial;

  @override
  State<_ModelConfigDialog> createState() => _ModelConfigDialogState();
}

class _ModelConfigDialogState extends State<_ModelConfigDialog> {
  late final TextEditingController _base =
      TextEditingController(text: '${widget.initial['base_url'] ?? ''}');
  late final TextEditingController _model =
      TextEditingController(text: '${widget.initial['model'] ?? ''}');
  late final TextEditingController _key =
      TextEditingController(text: '${widget.initial['api_key'] ?? ''}');
  late final TextEditingController _ebase =
      TextEditingController(text: '${widget.initial['embed_base_url'] ?? ''}');
  late final TextEditingController _emodel =
      TextEditingController(text: '${widget.initial['embed_model'] ?? ''}');
  late final TextEditingController _ekey =
      TextEditingController(text: '${widget.initial['embed_api_key'] ?? ''}');
  late final TextEditingController _edim =
      TextEditingController(text: '${widget.initial['embed_dim'] ?? 1024}');
  String _status = '';
  bool _busy = false;

  @override
  void dispose() {
    for (final c in [_base, _model, _key, _ebase, _emodel, _ekey, _edim]) {
      c.dispose();
    }
    super.dispose();
  }

  Map<String, dynamic> _collect() => {
        'base_url': _base.text.trim(),
        'api_key': _key.text.trim(),
        'model': _model.text.trim(),
        'embed_base_url': _ebase.text.trim(),
        'embed_api_key': _ekey.text.trim(),
        'embed_model': _emodel.text.trim(),
        'embed_dim': int.tryParse(_edim.text.trim()) ?? 1024,
      };

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _status = '保存中…';
    });
    try {
      await widget.svc.saveLLM(_collect());
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) setState(() => _status = '失败: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _test() async {
    setState(() {
      _busy = true;
      _status = '测试中…';
    });
    try {
      final r = await widget.svc.testLLM(_collect());
      final chat =
          r['chat_ok'] == true ? '对话 OK' : '对话失败 ${r['chat_error'] ?? ''}';
      final embed = (r['embed_ok'] == true)
          ? ' · 向量 OK'
          : (r['embed_error'] != null ? ' · 向量失败 ${r['embed_error']}' : '');
      if (mounted) setState(() => _status = chat + embed);
    } catch (e) {
      if (mounted) setState(() => _status = '失败: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _field(TextEditingController c, String label, {bool secret = false}) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: TextField(
          controller: c,
          obscureText: secret,
          decoration: InputDecoration(
              labelText: label,
              isDense: true,
              border: const OutlineInputBorder()),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('模型配置'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _field(_base, '对话 Base URL'),
              _field(_model, '对话模型名'),
              _field(_key, '对话 API Key（掩码则保持不变）', secret: true),
              _field(_ebase, 'Embedding Base URL'),
              _field(_emodel, 'Embedding 模型名'),
              _field(_ekey, 'Embedding API Key', secret: true),
              _field(_edim, '向量维度'),
              if (_status.isNotEmpty)
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(_status,
                      style: const TextStyle(
                          fontSize: 12, color: Colors.blueGrey)),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
            onPressed: _busy ? null : () => Navigator.pop(context, false),
            child: const Text('取消')),
        TextButton(onPressed: _busy ? null : _test, child: const Text('测试')),
        FilledButton(onPressed: _busy ? null : _save, child: const Text('保存')),
      ],
    );
  }
}

/// Modal that renders the right input widget for a clarify request:
/// radio (single), checkbox (multiple), text field, or yes/no buttons.
class _ClarifyDialog extends StatefulWidget {
  const _ClarifyDialog({required this.clarify});
  final Map<String, dynamic> clarify;

  @override
  State<_ClarifyDialog> createState() => _ClarifyDialogState();
}

class _ClarifyDialogState extends State<_ClarifyDialog> {
  String? _single;
  final Set<String> _multi = {};
  final _text = TextEditingController();

  @override
  void initState() {
    super.initState();
    final opts = (widget.clarify['options'] as List?)?.cast<String>() ?? [];
    if (_type == 'single' && opts.isNotEmpty) _single = opts.first;
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  String get _type {
    final t = widget.clarify['type'] as String?;
    if (t != null && t.isNotEmpty) return t;
    final opts = widget.clarify['options'] as List?;
    return (opts != null && opts.isNotEmpty) ? 'single' : 'text';
  }

  bool get _allowCustom => widget.clarify['allow_custom'] == true;

  String _collect() {
    switch (_type) {
      case 'single':
        return _single ?? _text.text.trim();
      case 'multiple':
        final parts = [..._multi];
        if (_allowCustom && _text.text.trim().isNotEmpty) {
          parts.add(_text.text.trim());
        }
        return parts.join('、');
      case 'text':
        return _text.text.trim();
      default:
        return '';
    }
  }

  @override
  Widget build(BuildContext context) {
    final opts = (widget.clarify['options'] as List?)?.cast<String>() ?? [];
    final type = _type;
    final q = widget.clarify['question'] as String? ?? '';

    Widget body;
    switch (type) {
      case 'single':
        body = Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ...opts.map((o) => RadioListTile<String>(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(o),
                  value: o,
                  groupValue: _single,
                  onChanged: (v) => setState(() => _single = v),
                )),
            if (_allowCustom)
              TextField(
                controller: _text,
                decoration:
                    const InputDecoration(hintText: '或自定义输入', isDense: true),
              ),
          ],
        );
        break;
      case 'multiple':
        body = Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ...opts.map((o) => CheckboxListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(o),
                  value: _multi.contains(o),
                  onChanged: (v) => setState(() {
                    if (v == true) {
                      _multi.add(o);
                    } else {
                      _multi.remove(o);
                    }
                  }),
                )),
            if (_allowCustom)
              TextField(
                controller: _text,
                decoration:
                    const InputDecoration(hintText: '补充其他（可选）', isDense: true),
              ),
          ],
        );
        break;
      case 'confirm':
        body = Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: (opts.isEmpty ? ['是', '否'] : opts)
              .map((o) => Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    child: FilledButton.tonal(
                      onPressed: () => Navigator.of(context).pop(o),
                      child: Text(o),
                    ),
                  ))
              .toList(),
        );
        break;
      default:
        body = TextField(
          controller: _text,
          autofocus: true,
          minLines: 1,
          maxLines: 4,
          decoration: InputDecoration(
            hintText: widget.clarify['placeholder'] as String? ?? '请输入',
            isDense: true,
            border: const OutlineInputBorder(),
          ),
          onSubmitted: (v) => Navigator.of(context).pop(v.trim()),
        );
    }

    return AlertDialog(
      title: const Text('需要确认'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(q, style: const TextStyle(fontSize: 14, height: 1.5)),
            const SizedBox(height: 12),
            body,
          ],
        ),
      ),
      actions: type == 'confirm'
          ? [
              TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('取消')),
            ]
          : [
              TextButton(
                  onPressed: () => Navigator.of(context).pop(),
                  child: const Text('取消')),
              FilledButton(
                onPressed: () {
                  final v = _collect();
                  if (v.isNotEmpty) Navigator.of(context).pop(v);
                },
                child: const Text('确认'),
              ),
            ],
    );
  }
}


/// Inline plan confirmation panel shown above the input, full width.
class _InlinePlanPanel extends StatefulWidget {
  const _InlinePlanPanel({required this.plan, required this.onApprove, required this.onCancel});
  final Map<String, dynamic> plan;
  final Future<void> Function(String extra) onApprove;
  final VoidCallback onCancel;

  @override
  State<_InlinePlanPanel> createState() => _InlinePlanPanelState();
}

class _InlinePlanPanelState extends State<_InlinePlanPanel> {
  final _text = TextEditingController();
  String? _single;
  final Set<String> _multi = {};
  bool _expanded = true;

  Map<String, dynamic>? get _clarify =>
      (widget.plan['clarify'] as Map?)?.cast<String, dynamic>();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  String _extra() {
    final cl = _clarify;
    final type = cl?['type'] as String? ?? 'text';
    if (type == 'single') return _single ?? _text.text.trim();
    if (type == 'multiple') {
      final parts = [..._multi];
      if (_text.text.trim().isNotEmpty) parts.add(_text.text.trim());
      return parts.join('\u3001');
    }
    return _text.text.trim();
  }

  @override
  Widget build(BuildContext context) {
    final pl = widget.plan;
    final needs = pl['needs_input'] == true;
    final cl = _clarify;
    final steps = (pl['steps'] as List?) ?? [];
    final opts = (cl?['options'] as List?)?.cast<String>() ?? [];
    final primary = Theme.of(context).colorScheme.primary;

    Widget input = const SizedBox.shrink();
    if (needs) {
      if (cl != null &&
          (cl['type'] == 'single' || cl['type'] == 'multiple') &&
          opts.isNotEmpty) {
        final isSingle = cl['type'] == 'single';
        input = Wrap(
          spacing: 8,
          runSpacing: 8,
          children: opts.map((o) {
            final selected = isSingle ? _single == o : _multi.contains(o);
            return ChoiceChip(
              label: Text(o),
              selected: selected,
              onSelected: (_) => setState(() {
                if (isSingle) {
                  _single = o;
                } else {
                  if (_multi.contains(o)) {
                    _multi.remove(o);
                  } else {
                    _multi.add(o);
                  }
                }
              }),
            );
          }).toList(),
        );
      } else if (cl != null && cl['type'] == 'confirm') {
        input = const Text('\u8bf7\u786e\u8ba4\u662f\u5426\u6309\u6b64\u8ba1\u5212\u6267\u884c',
            style: TextStyle(fontSize: 12.5, color: Color(0xFF92400E)));
      } else {
        input = TextField(
          controller: _text,
          minLines: 1,
          maxLines: 2,
          style: const TextStyle(fontSize: 13),
          decoration: InputDecoration(
            hintText: (cl?['placeholder'] as String?) ?? '\u8865\u5145\u6761\u4ef6',
            isDense: true,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
          ),
        );
      }
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
      decoration: const BoxDecoration(
        color: Color(0xFFEFF6FF),
        border: Border(top: BorderSide(color: Color(0xFFBFDBFE))),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.account_tree_outlined, size: 16, color: Color(0xFF1D4ED8)),
              const SizedBox(width: 6),
              const Expanded(
                child: Text('\u6267\u884c\u8ba1\u5212',
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFF1D4ED8))),
              ),
              TextButton(
                style: TextButton.styleFrom(
                    minimumSize: const Size(0, 28),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    visualDensity: VisualDensity.compact),
                onPressed: () => setState(() => _expanded = !_expanded),
                child: Text(_expanded ? '\u6536\u8d77' : '\u5c55\u5f00',
                    style: const TextStyle(fontSize: 12)),
              ),
              TextButton(
                style: TextButton.styleFrom(
                    minimumSize: const Size(0, 28),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    visualDensity: VisualDensity.compact),
                onPressed: widget.onCancel,
                child: const Text('\u53d6\u6d88', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
          if (_expanded) ...[
            if ((pl['summary'] as String?)?.isNotEmpty == true)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(pl['summary'] as String,
                    style: const TextStyle(fontSize: 12.5, color: Color(0xFF334155))),
              ),
            ...steps.asMap().entries.map((e) {
              final st = (e.value as Map).cast<String, dynamic>();
              return Padding(
                padding: const EdgeInsets.only(bottom: 2),
                child: Text('${e.key + 1}. ${st['step']}',
                    style: const TextStyle(fontSize: 12.5, color: Color(0xFF374151))),
              );
            }),
            if (needs) ...[
              const SizedBox(height: 8),
              Text((pl['question'] as String?) ?? '\u8bf7\u8865\u5145\u6761\u4ef6',
                  style: const TextStyle(fontSize: 12.5, color: Color(0xFF92400E))),
              const SizedBox(height: 6),
              input,
            ],
            const SizedBox(height: 10),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                style: FilledButton.styleFrom(backgroundColor: primary),
                onPressed: () => widget.onApprove(_extra()),
                child: Text(needs ? '\u786e\u8ba4\u5e76\u6267\u884c' : '\u5f00\u59cb\u6267\u884c'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Inline clarification panel shown above the input, full width.
class _InlineClarifyPanel extends StatefulWidget {
  const _InlineClarifyPanel({
    required this.clarify,
    required this.onSubmit,
    required this.onCancel,
  });
  final Map<String, dynamic> clarify;
  final ValueChanged<String> onSubmit;
  final VoidCallback onCancel;

  @override
  State<_InlineClarifyPanel> createState() => _InlineClarifyPanelState();
}

class _InlineClarifyPanelState extends State<_InlineClarifyPanel> {
  final _text = TextEditingController();
  String? _single;
  final Set<String> _multi = {};

  String get _type {
    final t = widget.clarify['type'] as String?;
    if (t != null && t.isNotEmpty) return t;
    final opts = widget.clarify['options'] as List?;
    return (opts != null && opts.isNotEmpty) ? 'single' : 'text';
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  String _collect() {
    switch (_type) {
      case 'single':
        return _single ?? _text.text.trim();
      case 'multiple':
        final parts = [..._multi];
        if (_text.text.trim().isNotEmpty) {
          parts.add(_text.text.trim());
        }
        return parts.join('\u3001');
      case 'confirm':
        return '';
      default:
        return _text.text.trim();
    }
  }

  @override
  Widget build(BuildContext context) {
    final opts = (widget.clarify['options'] as List?)?.cast<String>() ?? [];
    final q = widget.clarify['question'] as String? ?? '';
    final type = _type;

    Widget input;
    switch (type) {
      case 'single':
      case 'multiple':
        final isSingle = type == 'single';
        input = Wrap(
          spacing: 8,
          runSpacing: 8,
          children: opts.map((o) {
            final selected = isSingle ? _single == o : _multi.contains(o);
            return ChoiceChip(
              label: Text(o),
              selected: selected,
              onSelected: (_) => setState(() {
                if (isSingle) {
                  _single = o;
                } else {
                  if (_multi.contains(o)) {
                    _multi.remove(o);
                  } else {
                    _multi.add(o);
                  }
                }
              }),
            );
          }).toList(),
        );
        break;
      case 'confirm':
        input = Row(
          children: (opts.isEmpty ? ['\u662f', '\u5426'] : opts)
              .map((o) => Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: OutlinedButton(
                      onPressed: () => widget.onSubmit(o),
                      child: Text(o),
                    ),
                  ))
              .toList(),
        );
        break;
      default:
        input = TextField(
          controller: _text,
          minLines: 1,
          maxLines: 2,
          style: const TextStyle(fontSize: 13),
          decoration: InputDecoration(
            hintText: widget.clarify['placeholder'] as String? ?? '\u8bf7\u8f93\u5165',
            isDense: true,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
          ),
          onSubmitted: (v) => widget.onSubmit(v.trim()),
        );
    }

    final showConfirmBtn = type == 'text';
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
      decoration: const BoxDecoration(
        color: Color(0xFFFFFBEB),
        border: Border(top: BorderSide(color: Color(0xFFFDE68A))),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.help_outline, size: 16, color: Color(0xFF92400E)),
              const SizedBox(width: 6),
              Expanded(
                child: Text('\u9700\u8981\u786e\u8ba4\uff1a$q',
                    style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF92400E))),
              ),
              TextButton(
                style: TextButton.styleFrom(
                    minimumSize: const Size(0, 28),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    visualDensity: VisualDensity.compact),
                onPressed: widget.onCancel,
                child: const Text('\u53d6\u6d88', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
          const SizedBox(height: 6),
          input,
          if (showConfirmBtn) ...[
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: () => widget.onSubmit(_collect()),
                child: const Text('\u786e\u8ba4'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Result of the plan confirmation dialog.
class _PlanResult {
  _PlanResult({required this.approved, this.extra = ''});
  final bool approved;
  final String extra;
}

class _PlanDialog extends StatefulWidget {
  const _PlanDialog({required this.plan});
  final Map<String, dynamic> plan;
  @override
  State<_PlanDialog> createState() => _PlanDialogState();
}

class _PlanDialogState extends State<_PlanDialog> {
  final _text = TextEditingController();
  String? _single;
  final Set<String> _multi = {};

  Map<String, dynamic>? get _clarify =>
      (widget.plan['clarify'] as Map?)?.cast<String, dynamic>();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  String _extra() {
    final cl = _clarify;
    final type = cl?['type'] as String? ?? 'text';
    if (type == 'single') return _single ?? _text.text.trim();
    if (type == 'multiple') {
      final parts = [..._multi];
      if (_text.text.trim().isNotEmpty) parts.add(_text.text.trim());
      return parts.join('、');
    }
    return _text.text.trim();
  }

  @override
  Widget build(BuildContext context) {
    final pl = widget.plan;
    final needs = pl['needs_input'] == true;
    final cl = _clarify;
    final steps = (pl['steps'] as List?) ?? [];
    final opts = (cl?['options'] as List?)?.cast<String>() ?? [];

    Widget input;
    if (!needs) {
      input = const SizedBox.shrink();
    } else if (cl != null &&
        (cl['type'] == 'single' || cl['type'] == 'multiple') &&
        opts.isNotEmpty) {
      final isSingle = cl['type'] == 'single';
      input = Column(
        mainAxisSize: MainAxisSize.min,
        children: opts.map((o) {
          if (isSingle) {
            return RadioListTile<String>(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text(o),
              value: o,
              groupValue: _single,
              onChanged: (v) => setState(() => _single = v),
            );
          }
          return CheckboxListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            title: Text(o),
            value: _multi.contains(o),
            onChanged: (v) => setState(() {
              if (v == true) {
                _multi.add(o);
              } else {
                _multi.remove(o);
              }
            }),
          );
        }).toList(),
      );
    } else if (cl != null && cl['type'] == 'confirm') {
      input = const Padding(
        padding: EdgeInsets.symmetric(vertical: 6),
        child: Text('请确认是否按此计划执行', style: TextStyle(fontSize: 13)),
      );
    } else {
      input = TextField(
        controller: _text,
        minLines: 1,
        maxLines: 3,
        decoration: InputDecoration(
          hintText: (cl?['placeholder'] as String?) ?? '补充条件',
          isDense: true,
          border: const OutlineInputBorder(),
        ),
      );
    }

    return AlertDialog(
      title: const Text('执行计划'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if ((pl['summary'] as String?)?.isNotEmpty == true)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Text(pl['summary'] as String,
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                ),
              ...steps.asMap().entries.map((e) {
                final s = (e.value as Map).cast<String, dynamic>();
                final detail = (s['detail'] as String?) ?? '';
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Text(
                    '${e.key + 1}. ${s['step']}${detail.isNotEmpty ? '\n   $detail' : ''}',
                    style: const TextStyle(fontSize: 13, height: 1.5),
                  ),
                );
              }),
              if (needs) ...[
                const Divider(height: 22),
                Text((pl['question'] as String?) ?? '请补充条件',
                    style: const TextStyle(
                        fontSize: 13, color: Colors.deepOrange)),
                const SizedBox(height: 8),
                input,
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, _PlanResult(approved: false)),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(
              context, _PlanResult(approved: true, extra: _extra())),
          child: Text(needs ? '确认并执行' : '开始执行'),
        ),
      ],
    );
  }
}

class _PlanBox extends StatelessWidget {
  const _PlanBox({required this.plan});
  final Map<String, dynamic> plan;

  @override
  Widget build(BuildContext context) {
    final steps = (plan['steps'] as List?) ?? [];
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: const Color(0xFFEFF6FF),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFBFDBFE)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('执行计划',
              style: TextStyle(
                  fontWeight: FontWeight.bold,
                  color: Color(0xFF1D4ED8),
                  fontSize: 13)),
          if ((plan['summary'] as String?)?.isNotEmpty == true)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(plan['summary'] as String,
                  style: const TextStyle(fontSize: 12.5)),
            ),
          ...steps.asMap().entries.map((e) {
            final s = (e.value as Map).cast<String, dynamic>();
            return Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Text('${e.key + 1}. ${s['step']}',
                  style: const TextStyle(
                      fontSize: 12.5, color: Color(0xFF374151))),
            );
          }),
          if (plan['needs_input'] == true)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text('需要确认：${plan['question'] ?? ''}',
                  style:
                      const TextStyle(fontSize: 12, color: Color(0xFF92400E))),
            ),
        ],
      ),
    );
  }
}

/// Yuanbao-style collapsed row: "工具调用 N 次 · 共 Xms" with a chevron.
class _ToolPanel extends StatefulWidget {
  const _ToolPanel({required this.tools});
  final List<Map<String, dynamic>> tools;

  @override
  State<_ToolPanel> createState() => _ToolPanelState();
}

class _ToolPanelState extends State<_ToolPanel> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final tools = widget.tools;
    final totalMs = tools.fold<int>(
        0, (a, t) => a + ((t['elapsed_ms'] as num?)?.toInt() ?? 0));
    return Container(
      margin: const EdgeInsets.only(top: 10),
      decoration: BoxDecoration(
        color: const Color(0xFFF7F8FA),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFEEF0F4)),
      ),
      child: Column(
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => setState(() => _open = !_open),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
              child: Row(
                children: [
                  Icon(Icons.build_circle_outlined,
                      size: 16, color: Colors.grey.shade500),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text('工具调用 ${tools.length} 次 · 共 ${totalMs}ms',
                        style: const TextStyle(
                            fontSize: 12.5, color: Color(0xFF6B7280))),
                  ),
                  AnimatedRotation(
                    turns: _open ? 0.5 : 0,
                    duration: const Duration(milliseconds: 150),
                    child: Icon(Icons.keyboard_arrow_down,
                        size: 20, color: Colors.grey.shade500),
                  ),
                ],
              ),
            ),
          ),
          if (_open)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
              child: Column(
                children: tools.map((t) {
                  final ms = (t['elapsed_ms'] as num?)?.toInt();
                  final preview = t['preview'];
                  return Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text('${t['name']}',
                                  style: const TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: Color(0xFF334155))),
                            ),
                            if (ms != null)
                              Text('${ms}ms',
                                  style: const TextStyle(
                                      fontSize: 11, color: Colors.grey)),
                          ],
                        ),
                        if (preview != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text('$preview',
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    fontSize: 11, color: Color(0xFF64748B))),
                          ),
                      ],
                    ),
                  );
                }).toList(),
              ),
            ),
        ],
      ),
    );
  }
}

/// Formats token counts with thousands separators (1234 -> 1,234).
String _fmtNum(int n) {
  final s = n.abs().toString();
  final buf = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) buf.write(',');
    buf.write(s[i]);
  }
  return (n < 0 ? '-' : '') + buf.toString();
}

/// Formats a duration compactly: 850ms / 3.9s / 1m 12s.
String _fmtDuration(int ms) {
  if (ms < 1000) return '${ms}ms';
  if (ms < 60000) return '${(ms / 1000).toStringAsFixed(1)}s';
  final m = ms ~/ 60000;
  final sec = (ms % 60000) ~/ 1000;
  return '${m}m ${sec}s';
}

class _StatsLine extends StatelessWidget {
  const _StatsLine({required this.stats});
  final Map<String, dynamic> stats;

  @override
  Widget build(BuildContext context) {
    final ms = (stats['elapsed_ms'] as num?)?.toInt() ?? 0;
    final total = (stats['total_tokens'] as num?)?.toInt() ?? 0;
    final prompt = (stats['prompt_tokens'] as num?)?.toInt() ?? 0;
    final completion = (stats['completion_tokens'] as num?)?.toInt() ?? 0;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Text(
          '耗时 ${_fmtDuration(ms)}  ·  token ${_fmtNum(total)}（输入 ${_fmtNum(prompt)} / 输出 ${_fmtNum(completion)}）',
          style: const TextStyle(fontSize: 10.5, color: Color(0xFF94A3B8))),
    );
  }
}

/// Renders a chart spec from the server ({type,title,labels,series}).
/// Types: bar | line | pie. Drawn with CustomPainter so no extra deps.
class _ChartView extends StatelessWidget {
  const _ChartView({required this.spec});
  final Map<String, dynamic> spec;

  static const _colors = [
    Color(0xFF2563EB),
    Color(0xFF16A34A),
    Color(0xFFF59E0B),
    Color(0xFFEF4444),
    Color(0xFF8B5CF6),
  ];

  List<String> get _labels =>
      (spec['labels'] as List?)?.map((e) => '$e').toList() ?? const [];

  Map<String, List<double>> get _series {
    final raw = spec['series'] as Map?;
    if (raw == null) return {};
    return raw.map((k, v) => MapEntry('$k',
        (v as List).map((e) => (e as num).toDouble()).toList()));
  }

  @override
  Widget build(BuildContext context) {
    final labels = _labels;
    final series = _series;
    if (labels.isEmpty || series.isEmpty) {
      return const Text('（无图表数据）',
          style: TextStyle(fontSize: 11, color: Colors.grey));
    }
    final type = (spec['type'] as String?) ?? 'bar';
    final title = (spec['title'] as String?) ?? '';
    final height = (type == 'pie' || type == 'donut') ? 220.0 : 240.0;

    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: const Color(0xFFFCFCFD),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFEEF2F7)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (title.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(title,
                  style: const TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w600)),
            ),
          // Pinch-to-zoom and pan the plot area; the title/legend stay fixed.
          ClipRect(
            child: InteractiveViewer(
              minScale: 1.0,
              maxScale: 6.0,
              // Allow one-finger pan of the chart and two-finger zoom. When the
              // chart is at 1x the list scroll still wins because there is
              // nothing to pan horizontally.
              panEnabled: true,
              scaleEnabled: true,
              boundaryMargin: const EdgeInsets.all(24),
              clipBehavior: Clip.hardEdge,
              child: type == 'pie' || type == 'donut'
                  ? _PieChart(
                      labels: labels,
                      values: series.values.first,
                      colors: _colors,
                      donut: type == 'donut',
                    )
                  : SizedBox(
                      height: height,
                      width: double.infinity,
                      child: CustomPaint(
                        painter: _CartesianPainter(
                          labels: labels,
                          series: series,
                          colors: _colors,
                          chartType: type,
                        ),
                        child: const SizedBox.expand(),
                      ),
                    ),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 12,
            runSpacing: 4,
            children: [
              for (var i = 0; i < series.keys.length; i++)
                Row(mainAxisSize: MainAxisSize.min, children: [
                  Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: _colors[i % _colors.length],
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  const SizedBox(width: 5),
                  Text(series.keys.elementAt(i),
                      style: const TextStyle(fontSize: 11, color: Colors.black54)),
                ]),
            ],
          ),
        ],
      ),
    );
  }
}

/// Cartesian charts: bar, horizontal_bar, stacked_bar, line, area, scatter.
class _CartesianPainter extends CustomPainter {
  _CartesianPainter({
    required this.labels,
    required this.series,
    required this.colors,
    required this.chartType,
  });

  final List<String> labels;
  final Map<String, List<double>> series;
  final List<Color> colors;
  final String chartType;

  @override
  void paint(Canvas canvas, Size size) {
    if (chartType == 'horizontal_bar') {
      _paintHorizontalBars(canvas, size);
    } else {
      _paintVertical(canvas, size);
    }
  }

  double _maxValue({bool stacked = false}) {
    var maxV = 0.0;
    final n = labels.length;
    if (stacked) {
      for (var i = 0; i < n; i++) {
        var sum = 0.0;
        for (final v in series.values) {
          if (i < v.length) sum += v[i];
        }
        if (sum > maxV) maxV = sum;
      }
    } else {
      for (final v in series.values) {
        for (final x in v) {
          if (x > maxV) maxV = x;
        }
      }
    }
    return maxV <= 0 ? 1 : maxV;
  }

  void _drawGrid(Canvas canvas, double padL, double padT, double w, double h,
      double maxV, List<TextPainter> labelsOut) {
    final gridPaint = Paint()
      ..color = const Color(0xFFEEF2F7)
      ..strokeWidth = 1;
    final tp = TextPainter(textDirection: TextDirection.ltr);
    const ticks = 4;
    for (var i = 0; i <= ticks; i++) {
      final y = padT + h * (1 - i / ticks);
      canvas.drawLine(Offset(padL, y), Offset(padL + w, y), gridPaint);
      tp.text = TextSpan(
        text: _fmt(maxV * i / ticks),
        style: const TextStyle(fontSize: 9, color: Color(0xFF94A3B8)),
      );
      tp.layout();
      tp.paint(canvas, Offset(padL - tp.width - 5, y - tp.height / 2));
    }
  }

  void _paintVertical(Canvas canvas, Size size) {
    const padL = 42.0, padR = 8.0, padT = 8.0, padB = 26.0;
    final w = size.width - padL - padR;
    final h = size.height - padT - padB;
    if (w <= 0 || h <= 0) return;

    final stacked = chartType == 'stacked_bar';
    final maxV = _maxValue(stacked: stacked);
    _drawGrid(canvas, padL, padT, w, h, maxV, const []);

    final n = labels.length;
    final slot = w / n;
    final tp = TextPainter(textDirection: TextDirection.ltr);

    if (chartType == 'line' || chartType == 'area') {
      final isArea = chartType == 'area';
      for (var si = 0; si < series.length; si++) {
        final vals = series.values.elementAt(si);
        final color = colors[si % colors.length];
        final linePaint = Paint()
          ..color = color
          ..strokeWidth = 2
          ..style = PaintingStyle.stroke;
        final path = Path();
        final pts = <Offset>[];
        for (var i = 0; i < vals.length && i < n; i++) {
          final x = padL + slot * i + slot / 2;
          final y = padT + h * (1 - vals[i] / maxV);
          pts.add(Offset(x, y));
          if (i == 0) {
            path.moveTo(x, y);
          } else {
            path.lineTo(x, y);
          }
        }
        if (isArea && pts.isNotEmpty) {
          final area = Path.from(path)
            ..lineTo(pts.last.dx, padT + h)
            ..lineTo(pts.first.dx, padT + h)
            ..close();
          canvas.drawPath(area, Paint()..color = color.withOpacity(0.18));
        }
        canvas.drawPath(path, linePaint);
        final dot = Paint()..color = color;
        for (final p in pts) {
          canvas.drawCircle(p, 2.5, dot);
        }
      }
    } else if (chartType == 'scatter') {
      for (var si = 0; si < series.length; si++) {
        final vals = series.values.elementAt(si);
        final color = colors[si % colors.length];
        final dot = Paint()..color = color.withOpacity(0.85);
        for (var i = 0; i < vals.length && i < n; i++) {
          final x = padL + slot * i + slot / 2;
          final y = padT + h * (1 - vals[i] / maxV);
          canvas.drawCircle(Offset(x, y), 4, dot);
          canvas.drawCircle(Offset(x, y), 4,
              Paint()..color = color..style = PaintingStyle.stroke..strokeWidth = 1);
        }
      }
    } else if (stacked) {
      final barW = math.max(3.0, slot * 0.55);
      for (var i = 0; i < n; i++) {
        var bottom = padT + h;
        for (var si = 0; si < series.length; si++) {
          final vals = series.values.elementAt(si);
          if (i >= vals.length) continue;
          final bh = h * (vals[i] / maxV);
          final left = padL + slot * i + (slot - barW) / 2;
          final rect = RRect.fromRectAndRadius(
            Rect.fromLTWH(left, bottom - bh, barW, bh),
            const Radius.circular(2),
          );
          canvas.drawRRect(rect, Paint()..color = colors[si % colors.length].withOpacity(0.9));
          bottom -= bh;
        }
      }
    } else {
      // grouped bar
      final groupW = slot / series.length;
      final barW = math.max(2.0, groupW * 0.62);
      for (var si = 0; si < series.length; si++) {
        final vals = series.values.elementAt(si);
        final color = colors[si % colors.length].withOpacity(0.85);
        for (var i = 0; i < vals.length && i < n; i++) {
          final bh = h * (vals[i] / maxV);
          final left = padL + slot * i + groupW * si + (groupW - barW) / 2;
          final rect = RRect.fromRectAndRadius(
            Rect.fromLTWH(left, padT + h - bh, barW, bh),
            const Radius.circular(2),
          );
          canvas.drawRRect(rect, Paint()..color = color);
        }
      }
    }

    // x labels
    for (var i = 0; i < n; i++) {
      tp.text = TextSpan(
        text: labels[i].length > 6 ? labels[i].substring(0, 6) : labels[i],
        style: const TextStyle(fontSize: 9, color: Color(0xFF64748B)),
      );
      tp.layout();
      final x = padL + slot * i + slot / 2 - tp.width / 2;
      tp.paint(canvas, Offset(x, padT + h + 6));
    }
  }

  void _paintHorizontalBars(Canvas canvas, Size size) {
    const padL = 70.0, padR = 12.0, padT = 6.0, padB = 6.0;
    final w = size.width - padL - padR;
    final h = size.height - padT - padB;
    if (w <= 0 || h <= 0) return;

    // Use the first series for a ranking bar chart.
    final vals = series.values.first;
    final n = math.min(labels.length, vals.length);
    if (n == 0) return;
    final maxV = vals.reduce(math.max);
    final rowH = h / n;
    final barH = math.min(rowH * 0.62, 26.0);
    final tp = TextPainter(textDirection: TextDirection.ltr);
    final color = colors[0];

    for (var i = 0; i < n; i++) {
      final y = padT + rowH * i + (rowH - barH) / 2;
      final bw = w * ((maxV <= 0 ? 0 : vals[i] / maxV));
      final rect = RRect.fromRectAndRadius(
        Rect.fromLTWH(padL, y, math.max(2, bw), barH),
        const Radius.circular(3),
      );
      canvas.drawRRect(rect, Paint()..color = color.withOpacity(0.85));

      // label
      tp.text = TextSpan(
        text: labels[i].length > 8 ? '${labels[i].substring(0, 8)}…' : labels[i],
        style: const TextStyle(fontSize: 10, color: Color(0xFF475569)),
      );
      tp.layout(maxWidth: padL - 8);
      tp.paint(canvas, Offset(padL - tp.width - 6, y + barH / 2 - tp.height / 2));

      // value at bar end
      tp.text = TextSpan(
        text: _fmt(vals[i]),
        style: const TextStyle(fontSize: 9, color: Color(0xFF64748B)),
      );
      tp.layout();
      tp.paint(canvas, Offset(padL + math.max(2, bw) + 4, y + barH / 2 - tp.height / 2));
    }
  }

  static String _fmt(double v) {
    if (v.abs() >= 10000) return '${(v / 1000).toStringAsFixed(0)}k';
    if (v == v.roundToDouble()) return v.toStringAsFixed(0);
    return v.toStringAsFixed(1);
  }

  @override
  bool shouldRepaint(covariant _CartesianPainter old) => true;
}

/// Pie chart with a legend-friendly layout.
class _PieChart extends StatelessWidget {
  const _PieChart({
    required this.labels,
    required this.values,
    required this.colors,
    this.donut = false,
  });
  final List<String> labels;
  final List<double> values;
  final List<Color> colors;
  final bool donut;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 200,
      child: Row(
        children: [
          Expanded(
            child: CustomPaint(
              painter: _PiePainter(values: values, colors: colors, donut: donut),
              child: const SizedBox.expand(),
            ),
          ),
          const SizedBox(width: 12),
          Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var i = 0; i < labels.length && i < values.length; i++)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        color: colors[i % colors.length],
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(labels[i],
                        style: const TextStyle(fontSize: 11, color: Colors.black54)),
                  ]),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _PiePainter extends CustomPainter {
  _PiePainter({required this.values, required this.colors, this.donut = false});
  final List<double> values;
  final List<Color> colors;
  final bool donut;

  @override
  void paint(Canvas canvas, Size size) {
    final total = values.fold<double>(0, (a, b) => a + b);
    if (total <= 0) return;
    final center = Offset(size.width / 2, size.height / 2);
    final radius = math.min(size.width, size.height) / 2 - 8;
    var start = -math.pi / 2;
    for (var i = 0; i < values.length; i++) {
      final sweep = values[i] / total * 2 * math.pi;
      final paint = Paint()
        ..color = colors[i % colors.length].withOpacity(0.9)
        ..style = PaintingStyle.fill;
      canvas.drawArc(
          Rect.fromCircle(center: center, radius: radius), start, sweep, true, paint);
      start += sweep;
    }
    // Donut hole (always drawn for pie too, but smaller, to keep a clean look;
    // for donut make it larger).
    if (donut) {
      final hole = Paint()
        ..color = Colors.white
        ..style = PaintingStyle.fill;
      canvas.drawCircle(center, radius * 0.55, hole);
    }
  }

  @override
  bool shouldRepaint(covariant _PiePainter old) => true;
}

/// Compact model dropdown in the app bar; switches the chat model profile.
class _ModelSelector extends StatelessWidget {
  const _ModelSelector({
    required this.models,
    required this.value,
    required this.onChanged,
  });
  final List<Map<String, dynamic>> models;
  final int value;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    if (models.length <= 1) {
      return IconButton(
        tooltip: '模型',
        icon: const Icon(Icons.memory, size: 20),
        onPressed: () => _showPicker(context),
      );
    }
    return PopupMenuButton<int>(
      tooltip: '切换模型',
      icon: const Icon(Icons.memory, size: 20),
      onSelected: onChanged,
      itemBuilder: (_) => models
          .map((m) => PopupMenuItem<int>(
                value: (m['id'] as num).toInt(),
                child: Row(
                  children: [
                    if ((m['id'] as num).toInt() == value)
                      const Icon(Icons.check, size: 16)
                    else
                      const SizedBox(width: 16),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text('${m['name']}',
                          maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
                  ],
                ),
              ))
          .toList(),
    );
  }

  void _showPicker(BuildContext context) {
    showModalBottomSheet(
      context: context,
      builder: (ctx) => ListView(
        shrinkWrap: true,
        children: [
          const ListTile(title: Text('选择模型'), dense: true),
          ...models.map((m) => ListTile(
                title: Text('${m['name']}'),
                subtitle: Text('${m['model'] ?? ''}', style: const TextStyle(fontSize: 12)),
                trailing: (m['id'] as num).toInt() == value
                    ? const Icon(Icons.check, size: 18)
                    : null,
                onTap: () {
                  Navigator.pop(ctx);
                  onChanged((m['id'] as num).toInt());
                },
              )),
        ],
      ),
    );
  }
}
