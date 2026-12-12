import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:record/record.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/agent_service.dart';
import '../services/session_store.dart';
import '../widgets/agent_composer_sheet.dart';
import '../widgets/agent_empty_view.dart';
import '../widgets/agent_login_view.dart';
import '../widgets/agent_message.dart';
import '../widgets/agent_model_ui.dart';
import '../widgets/agent_panels.dart';
import '../widgets/agent_session_drawer.dart';
import '../widgets/agent_skills_sheet.dart';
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
  // Session list paging (history drawer).
  bool _sessionsHasMore = false;
  bool _loadingMoreSessions = false;
  int _sessionsOffset = 0;
  final List<Msg> _msgs = [];
  int _sessionId = 0;
  String _roleKey = 'analyst';
  // The model profile is still tracked (default 0) but the user now picks a
  // concrete upstream model; keep it non-final for future profile switching.
  // ignore: prefer_final_fields
  int _profileId = 0;
  // Upstream model name chosen from the provider's /models list (empty = use
  // the selected profile's configured model).
  String _modelName = '';
  List<Map<String, dynamic>> _models = const [];
  bool _loadingModels = false;
  bool _streaming = false;
  // True while a history session's messages are loading.
  bool _openingSession = false;
  // History paging: newest page first, older pages loaded on scroll-up.
  bool _historyHasMore = false;
  bool _loadingOlder = false;
  int _historyBeforeId = 0;
  // Floating "jump to latest" button visibility.
  bool _showJumpLatest = false;
  Map<String, dynamic>? _clarify;
  Map<String, dynamic>? _pendingPlan;
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  String _pendingPlanInput = '';
  final _input = TextEditingController();
  final _inputFocus = FocusNode();
  // Files uploaded from the composer and waiting for the next turn.
  final List<Map<String, dynamic>> _pendingFiles = [];
  bool _uploading = false;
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
    final page = results[1] as ({bool hasMore, List<Map<String, dynamic>> items, int nextOffset});
    setState(() {
      _hot = results[0] as List<String>;
      _sessions = page.items;
      _sessionsHasMore = page.hasMore;
      _sessionsOffset = page.nextOffset;
      _models = results[2] as List<Map<String, dynamic>>;
    });
  }

  /// Appends the next page of sessions (used by the history drawer's
  /// "load more" action).
  Future<void> _loadMoreSessions() async {
    if (_loadingMoreSessions || !_sessionsHasMore) return;
    setState(() => _loadingMoreSessions = true);
    try {
      final page = await _svc.sessions(offset: _sessionsOffset);
      if (!mounted) return;
      setState(() {
        _sessions = [..._sessions, ...page.items];
        _sessionsHasMore = page.hasMore;
        _sessionsOffset = page.nextOffset;
      });
    } catch (e) {
      _snack('加载会话失败: $e');
    } finally {
      if (mounted) setState(() => _loadingMoreSessions = false);
    }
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
      _pendingPlan = null;
      _pendingFiles.clear();
      _input.clear();
      _openingSession = false;
      _historyHasMore = false;
      _historyBeforeId = 0;
      _loadingOlder = false;
      _showJumpLatest = false;
    });
    _inputFocus.requestFocus();
  }

  /// Converts one server message row into a UI [Msg].
  static Msg _msgFromRow(Map<String, dynamic> m) {
    final msg = Msg(
      role: m['role'] as String,
      content: m['content'] as String? ?? '',
      reasoning: m['reasoning'] as String? ?? '',
    );
    final att = m['attachments'] as String?;
    if (att != null && att.isNotEmpty) {
      try {
        final list = jsonDecode(att) as List;
        // User turns store uploaded file descriptors; other turns store
        // tables/charts/sources. File chips render only for the former.
        msg.attachments = list.cast<Map<String, dynamic>>();
      } catch (_) {}
    }
    final plan = m['plan'] as String?;
    if (plan != null && plan.isNotEmpty) {
      try {
        msg.plan = (jsonDecode(plan) as Map).cast<String, dynamic>();
      } catch (_) {}
    }
    final stats = m['stats'] as String?;
    if (stats != null && stats.isNotEmpty) {
      try {
        msg.stats = (jsonDecode(stats) as Map).cast<String, dynamic>();
        final tools = msg.stats!['tools'];
        if (tools is List) {
          msg.tools.addAll(tools.map((e) => (e as Map).cast<String, dynamic>()));
        }
      } catch (_) {}
    }
    return msg;
  }

  /// Loads the newest page of a history session, then scrolls to the bottom.
  Future<void> _openSession(int id) async {
    setState(() => _openingSession = true);
    try {
      final page = await _svc.messages(id);
      if (!mounted) return;
      setState(() {
        _openingSession = false;
        _sessionId = id;
        _historyHasMore = page.hasMore;
        _historyBeforeId = page.nextBeforeId;
        _loadingOlder = false;
        _clarify = null;
        _pendingPlan = null;
        _msgs
          ..clear()
          ..addAll(page.messages
              .where((m) => m['role'] != 'tool')
              .map(_msgFromRow));
      });
      _jumpToLatest();
    } catch (e) {
      if (mounted) setState(() => _openingSession = false);
      _snack(e.toString());
    }
  }

  /// Loads the previous page and prepends it, keeping the scroll position on
  /// the message the user was reading.
  Future<void> _loadOlder() async {
    if (_loadingOlder || !_historyHasMore || _historyBeforeId == 0) return;
    setState(() => _loadingOlder = true);
    final beforePixels = _scroll.hasClients ? _scroll.position.pixels : 0.0;
    final beforeMax =
        _scroll.hasClients ? _scroll.position.maxScrollExtent : 0.0;
    try {
      final page = await _svc.messages(_sessionId,
          beforeId: _historyBeforeId);
      if (!mounted) return;
      final older = page.messages
          .where((m) => m['role'] != 'tool')
          .map(_msgFromRow)
          .toList();
      setState(() {
        _historyHasMore = page.hasMore;
        _historyBeforeId = page.nextBeforeId;
        _msgs.insertAll(0, older);
      });
      // Preserve the viewport: content grew above, so shift by the delta.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_scroll.hasClients) return;
        final delta = _scroll.position.maxScrollExtent - beforeMax;
        _scroll.jumpTo(beforePixels + delta);
      });
    } catch (e) {
      _snack('加载历史失败: $e');
    } finally {
      if (mounted) setState(() => _loadingOlder = false);
    }
  }

  /// Jumps to the newest message and hides the floating button.
  void _jumpToLatest() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scroll.hasClients) return;
      _scroll.animateTo(
        _scroll.position.maxScrollExtent,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );
      if (mounted) setState(() => _showJumpLatest = false);
    });
  }

  // ---- realtime voice dictation ----
  // While recording, PCM is streamed and cut into ~3s windows. Each window is
  // sent to the server ASR as it completes, so text appears as you speak.
  StreamSubscription<Uint8List>? _voiceSub;
  final BytesBuilder _voiceBuf = BytesBuilder(copy: false);
  static const int _asrWindowBytes = 16000 * 2 * 3; // 3s of 16k mono PCM16
  bool _asrBusy = false;

  /// Starts or stops realtime voice dictation. Recognized text streams into the
  /// input box while recording; on stop the tail is flushed and transcribed.
  Future<void> _toggleVoice() async {
    if (_transcribing) return;
    if (_recording) {
      setState(() => _recording = false);
      await _voiceSub?.cancel();
      _voiceSub = null;
      try {
        final path = await _voiceRecorder.stop();
        setState(() => _transcribing = true);
        // Flush the tail that did not fill a full window.
        if (_voiceBuf.isNotEmpty) {
          final tail = _voiceBuf.takeBytes();
          await _sendVoiceWindow(tail, finalWindow: true);
        }
        if (path != null) {
          try {
            await File(path).delete();
          } catch (_) {}
        }
      } catch (e) {
        _snack('语音识别失败: $e');
      } finally {
        if (mounted) setState(() => _transcribing = false);
      }
      return;
    }

    // Start a streamed capture; a file sink is unnecessary for dictation.
    try {
      if (!await _voiceRecorder.hasPermission()) {
        _snack('需要麦克风权限');
        return;
      }
      _voiceBuf.clear();
      final stream = await _voiceRecorder.startStream(const RecordConfig(
        encoder: AudioEncoder.pcm16bits,
        sampleRate: 16000,
        numChannels: 1,
      ));
      _voiceSub = stream.listen((data) {
        _voiceBuf.add(data);
        if (_voiceBuf.length >= _asrWindowBytes) {
          _sendVoiceWindow(_voiceBuf.takeBytes());
        }
      }, onError: (Object e) {
        _snack('录音错误: $e');
        setState(() => _recording = false);
      });
      setState(() => _recording = true);
    } catch (e) {
      _snack('无法开始录音: $e');
    }
  }

  /// Transcribes one PCM window and appends the text to the input box.
  /// Windows are processed one at a time to preserve word order.
  Future<void> _sendVoiceWindow(List<int> pcm, {bool finalWindow = false}) async {
    if (pcm.length < 3200) return; // < 0.1s, skip noise
    // Serialize: wait for any in-flight request so text stays ordered.
    while (_asrBusy) {
      await Future<void>.delayed(const Duration(milliseconds: 60));
    }
    _asrBusy = true;
    try {
      final wav = _pcmToWav(pcm);
      final text = await _svc.transcribe(wav, filename: 'clip.wav', lang: 'zh');
      if (!mounted || text.isEmpty) return;
      final existing = _input.text;
      final joiner = existing.isEmpty
          ? ''
          : (existing.endsWith(' ') || existing.endsWith('\n') ? '' : ' ');
      setState(() {
        _input.text = '$existing$joiner$text';
        _input.selection = TextSelection.collapsed(offset: _input.text.length);
      });
    } catch (e) {
      if (finalWindow) _snack('语音识别失败: $e');
    } finally {
      _asrBusy = false;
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
    if ((text.isEmpty && _pendingFiles.isEmpty) || _streaming) return;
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
    // Files ride along with this turn only; keep a copy for the bubble.
    final files = isClarify ? const <Map<String, dynamic>>[] : [..._pendingFiles];
    setState(() {
      final um = Msg(role: 'user', content: shown);
      if (files.isNotEmpty) um.attachments = files;
      _msgs.add(um);
      _pendingFiles.clear();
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
        model: _modelName,
        files: files,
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
          case 'related':
            final list = ev.data;
            if (list is List) {
              assistant.related = list.map((e) => '$e').toList();
            }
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

  /// Tracks how far the user is from the newest message: shows the floating
  /// jump-to-latest button when scrolled up, and pulls the previous page when
  /// they reach the top of a paginated history session.
  bool _onScroll(ScrollNotification n) {
    if (n.metrics.axis != Axis.vertical) return false;
    final distanceToBottom = n.metrics.maxScrollExtent - n.metrics.pixels;
    final shouldShow = distanceToBottom > 240;
    if (shouldShow != _showJumpLatest) {
      setState(() => _showJumpLatest = shouldShow);
    }
    if (n.metrics.pixels < 60 && _historyHasMore && !_loadingOlder) {
      _loadOlder();
    }
    return false;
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
    _voiceSub?.cancel();
    _voiceRecorder.dispose();
    super.dispose();
  }

  /// Opens the full-screen recorder page, then refreshes the session list
  /// because a new note may have been created.
  /// Picks one document, uploads it for text extraction, and stages it for the
  /// next turn (shown as a removable chip above the composer).
  Future<void> _pickFile() async {
    if (_uploading) return;
    try {
      final res = await FilePicker.platform.pickFiles(
        allowMultiple: false,
        withData: false,
        type: FileType.custom,
        allowedExtensions: [
          'txt', 'md', 'csv', 'json', 'log', 'xml', 'html', 'yaml', 'yml',
          'sql', 'docx', 'pdf',
        ],
      );
      final f = res?.files.single;
      if (f == null || f.path == null) return;
      setState(() => _uploading = true);
      final data = await _svc.uploadFile(f.path!, f.name);
      if (!mounted) return;
      setState(() => _pendingFiles.add({
            'name': data['name'] ?? f.name,
            'size': data['size'] ?? f.size,
            'text': data['text'] ?? '',
          }));
    } catch (e) {
      _snack('上传失败: $e');
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  /// Yuanbao's "+" opens a small action panel; file upload lives here.
  void _showPlusSheet() {
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.upload_file_outlined),
              title: const Text('上传文件'),
              subtitle: const Text('支持 txt / md / csv / json / docx，≤10MB',
                  style: TextStyle(fontSize: 12)),
              onTap: () {
                Navigator.pop(ctx);
                _pickFile();
              },
            ),
            ListTile(
              leading: const Icon(Icons.mic_none_outlined),
              title: const Text('AI 录音笔'),
              onTap: () {
                Navigator.pop(ctx);
                _openRecorder();
              },
            ),
            ListTile(
              leading: const Icon(Icons.extension_outlined),
              title: const Text('技能'),
              subtitle: const Text('选择技能并填充到输入框',
                  style: TextStyle(fontSize: 12)),
              onTap: () {
                Navigator.pop(ctx);
                _showSkillsSheet();
              },
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }

  /// Staged-file chips shown inside the composer above the text field.
  Widget _pendingFileChips() {
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: _pendingFiles.asMap().entries.map((e) {
        final f = e.value;
        return Container(
          padding: const EdgeInsets.fromLTRB(10, 5, 4, 5),
          decoration: BoxDecoration(
            color: const Color(0xFFEFF6FF),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(color: const Color(0xFFBFDBFE)),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.description_outlined,
                size: 14, color: Color(0xFF2563EB)),
            const SizedBox(width: 5),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 160),
              child: Text('${f['name']}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                      fontSize: 11.5, color: Color(0xFF1D4ED8))),
            ),
            const SizedBox(width: 2),
            InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: () => setState(() => _pendingFiles.removeAt(e.key)),
              child: const Padding(
                padding: EdgeInsets.all(3),
                child: Icon(Icons.close,
                    size: 13, color: Color(0xFF60A5FA)),
              ),
            ),
          ]),
        );
      }).toList(),
    );
  }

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

  /// Refreshes the session list, then opens the left history drawer.
  Future<void> _openHistoryDrawer() async {
    await _loadMeta();
    if (!mounted) return;
    _scaffoldKey.currentState?.openDrawer();
  }

  Future<void> _deleteSession(int id) async {
    await _svc.deleteSession(id);
    if (id == _sessionId) {
      setState(() {
        _sessionId = 0;
        _msgs.clear();
        _clarify = null;
        _pendingPlan = null;
      });
    }
    await _loadMeta();
  }

  Future<void> _deleteAllSessions() async {
    await _svc.deleteAllSessions();
    setState(() {
      _sessions = [];
      _sessionId = 0;
      _msgs.clear();
      _clarify = null;
      _pendingPlan = null;
    });
    await _loadMeta();
  }

  /// Yuanbao-style skills sheet: pick a skill to seed the composer, with a
  /// shortcut to the full management page.
  void _showSkillsSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => SkillsSheet(
        onPickSkill: (name) {
          Navigator.pop(ctx);
          final existing = _input.text.trimRight();
          final joiner = existing.isEmpty ? '' : ' ';
          setState(() {
            _input.text = '$existing$joiner使用「$name」技能：';
            _input.selection =
                TextSelection.collapsed(offset: _input.text.length);
          });
          _inputFocus.requestFocus();
        },
        onManage: () {
          Navigator.pop(ctx);
          _openSkills();
        },
      ),
    );
  }

  /// Loads the model names the current provider actually serves, then shows
  /// the picker. Choosing one sets both the profile and the concrete model.
  Future<void> _showModelPicker() async {
    if (_loadingModels) return;
    setState(() => _loadingModels = true);
    final names = await _svc.remoteModels(profileId: _profileId);
    if (!mounted) return;
    setState(() => _loadingModels = false);

    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) {
        final primary = Theme.of(context).colorScheme.primary;
        return SafeArea(
          child: ConstrainedBox(
            constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(ctx).height * 0.6),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 6),
                  child: Row(
                    children: [
                      const Expanded(
                        child: Text('选择模型',
                            style: TextStyle(
                                fontSize: 15, fontWeight: FontWeight.w700)),
                      ),
                      IconButton(
                        tooltip: '刷新',
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(Icons.refresh, size: 18),
                        onPressed: () {
                          Navigator.pop(ctx);
                          _showModelPicker();
                        },
                      ),
                    ],
                  ),
                ),
                if (names.isEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
                    child: Text(
                      '未能从服务端读取模型列表，请检查模型配置的 Base URL 与 Key。',
                      style: TextStyle(
                          fontSize: 12.5, color: Colors.grey.shade600),
                    ),
                  )
                else
                  Flexible(
                    child: ListView(
                      padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
                      children: names.map((name) {
                        final selected = _modelName == name;
                        return ListTile(
                          dense: true,
                          shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(10)),
                          leading: Icon(Icons.memory,
                              size: 18,
                              color: selected
                                  ? primary
                                  : const Color(0xFF64748B)),
                          title: Text(name,
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: selected
                                    ? FontWeight.w600
                                    : FontWeight.w400,
                                color: selected
                                    ? primary
                                    : const Color(0xFF1F2937),
                              )),
                          trailing: selected
                              ? Icon(Icons.check, size: 18, color: primary)
                              : null,
                          onTap: () {
                            setState(() => _modelName = name);
                            Navigator.pop(ctx);
                          },
                        );
                      }).toList(),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// Leftmost pill above the composer: expert role and model selection only.
  void _showComposerSheet() {
    _loadMeta();
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => ComposerSheet(
        roleKey: _roleKey,
        onRoleChanged: (k) {
          setState(() => _roleKey = k);
          Navigator.pop(ctx);
          _inputFocus.requestFocus();
        },
      ),
    ).then((_) {
      // The sheet is stateless w.r.t. the page, so nothing else to sync.
      if (mounted) setState(() {});
    });
  }

  /// Horizontal shortcut bar directly above the composer. The first pill is the
  /// merged session/role/model entry; 录音笔 and 技能 remain separate pages.
  Widget _shortcutBar() {
    final primary = Theme.of(context).colorScheme.primary;
    final role = agentRoleOf(_roleKey);
    Widget item(IconData icon, String label, bool active, VoidCallback onTap,
        {bool chevron = false}) {
      return InkWell(
        borderRadius: BorderRadius.circular(19),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
          decoration: BoxDecoration(
            color: active
                ? primary.withOpacity(0.08)
                : const Color(0xFFF4F6F9),
            borderRadius: BorderRadius.circular(19),
            border: Border.all(
                color: active
                    ? primary.withOpacity(0.25)
                    : const Color(0xFFE8ECF2)),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon,
                size: 16,
                color: active ? primary : const Color(0xFF64748B)),
            const SizedBox(width: 5),
            Text(label,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                  color: active ? primary : const Color(0xFF475569),
                )),
            if (chevron) ...[
              const SizedBox(width: 2),
              Icon(Icons.keyboard_arrow_down,
                  size: 16, color: active ? primary : const Color(0xFF94A3B8)),
            ],
          ]),
        ),
      );
    }

    // Label for the model pill: the chosen upstream model, else the profile
    // name, else "模型".
    String modelLabel() {
      if (_modelName.isNotEmpty) return _modelName;
      for (final m in _models) {
        if ((m['id'] as num).toInt() == _profileId) {
          return '${m['name'] ?? '模型'}';
        }
      }
      return _models.isNotEmpty ? '${_models.first['name']}' : '模型';
    }

    return SizedBox(
      height: 38,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        children: [
          // Order: model first, then expert, then the secondary entries.
          // Tapping the model pill loads the provider's model list and lets
          // the user pick a concrete model.
          item(
            Icons.memory,
            _loadingModels ? '加载中…' : modelLabel(),
            false,
            _showModelPicker,
            chevron: true,
          ),
          const SizedBox(width: 8),
          // Expert persona pill (model is no longer inside this sheet).
          item(Icons.auto_awesome, role?.name ?? '专家', true,
              _showComposerSheet, chevron: true),
          const SizedBox(width: 8),
          // Recording and skills stay as secondary quick entries.
          item(Icons.mic_none_outlined, '录音笔', false, _openRecorder),
          const SizedBox(width: 8),
          item(Icons.extension_outlined, '技能', false, _showSkillsSheet),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_ready) return LoginView(onLogin: _login, error: _error);
    return Scaffold(
      key: _scaffoldKey,
      // Yuanbao layout: history lives in the left drawer, new chat in the top
      // bar. The drawer is hosted by the Scaffold so it is opaque and animates
      // like a native menu (a custom dialog previously rendered a blank box).
      drawer: SessionDrawer(
        sessions: _sessions,
        currentId: _sessionId,
        onNewChat: _newChat,
        onOpenSession: _openSession,
        onDeleteSession: _deleteSession,
        onDeleteAll: _deleteAllSessions,
        hasMore: _sessionsHasMore,
        loadingMore: _loadingMoreSessions,
        onLoadMore: _loadMoreSessions,
      ),
      appBar: AppBar(
        leading: IconButton(
          tooltip: '历史会话',
          icon: const Icon(Icons.menu),
          onPressed: _openHistoryDrawer,
        ),
        title: const Text('智能助手'),
        actions: [
          IconButton(
              tooltip: '新建会话',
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
            child: Stack(
              children: [
                Positioned.fill(
                  child: _openingSession
                      ? const Center(child: CircularProgressIndicator())
                      : _msgs.isEmpty
                          ? EmptyView(
                              hot: _hot,
                              roleName: agentRoleName(_roleKey),
                              onPick: (q) {
                                _input.text = q;
                                _send();
                              })
                          : NotificationListener<ScrollNotification>(
                              onNotification: _onScroll,
                              child: ListView.builder(
                                controller: _scroll,
                                padding: const EdgeInsets.all(14),
                                // One leading row for the "load older" row.
                                itemCount:
                                    _msgs.length + (_historyHasMore ? 1 : 0),
                                itemBuilder: (context, i) {
                                  final idx = _historyHasMore ? i - 1 : i;
                                  if (_historyHasMore && i == 0) {
                                    return Padding(
                                      padding: const EdgeInsets.symmetric(
                                          vertical: 10),
                                      child: Center(
                                        child: _loadingOlder
                                            ? const SizedBox(
                                                width: 18,
                                                height: 18,
                                                child:
                                                    CircularProgressIndicator(
                                                        strokeWidth: 2))
                                            : TextButton(
                                                onPressed: _loadOlder,
                                                child: const Text(
                                                    '加载更早的消息',
                                                    style: TextStyle(
                                                        fontSize: 12)),
                                              ),
                                      ),
                                    );
                                  }
                                  return Bubble(
                                    msg: _msgs[idx],
                                    // The last assistant message is the one
                                    // currently streaming: keep its thinking
                                    // and tool panels expanded live.
                                    live: _streaming &&
                                        idx == _msgs.length - 1 &&
                                        _msgs[idx].role == 'assistant',
                                    onRelatedTap: (q) {
                                      _input.text = q;
                                      _send();
                                    },
                                  );
                                },
                              ),
                            ),
                ),
                // Floating jump-to-latest button (Yuanbao has the same affordance).
                if (_showJumpLatest && !_openingSession)
                  Positioned(
                    right: 16,
                    bottom: 12,
                    child: Material(
                      color: Colors.white,
                      elevation: 3,
                      shape: const CircleBorder(),
                      child: InkWell(
                        customBorder: const CircleBorder(),
                        onTap: _jumpToLatest,
                        child: const SizedBox(
                          width: 38,
                          height: 38,
                          child: Icon(Icons.keyboard_arrow_down,
                              size: 22, color: Color(0xFF2563EB)),
                        ),
                      ),
                    ),
                  ),
              ],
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
                  // Yuanbao composer: one grey rounded panel with the text
                  // field on top and actions (voice / send) below-right.
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(14, 10, 8, 8),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF4F6F9),
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: const Color(0xFFE8ECF2)),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (_pendingFiles.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 6),
                            child: _pendingFileChips(),
                          ),
                        TextField(
                          controller: _input,
                          focusNode: _inputFocus,
                          minLines: 1,
                          maxLines: 4,
                          style: const TextStyle(fontSize: 14.5, height: 1.4),
                          decoration: InputDecoration(
                            hintText: _recording
                                ? '录音中，点击麦克风停止并转写…'
                                : '发消息或按住说话…',
                            hintStyle: TextStyle(
                                fontSize: 14.5, color: Colors.grey.shade500),
                            isDense: true,
                            border: InputBorder.none,
                            contentPadding: const EdgeInsets.symmetric(
                                vertical: 6),
                          ),
                          onSubmitted: (_) => _send(),
                        ),
                        const SizedBox(height: 2),
                        Row(
                          children: [
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              tooltip: '语音输入',
                              onPressed: _streaming ? null : _toggleVoice,
                              icon: _transcribing
                                  ? const SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(
                                          strokeWidth: 2))
                                  : Icon(
                                      _recording
                                          ? Icons.stop_circle
                                          : Icons.mic_none,
                                      size: 20),
                              color: _recording
                                  ? Theme.of(context).colorScheme.error
                                  : const Color(0xFF64748B),
                            ),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              tooltip: '上传文件',
                              onPressed:
                                  (_streaming || _uploading) ? null : _pickFile,
                              icon: _uploading
                                  ? const SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(
                                          strokeWidth: 2))
                                  : const Icon(Icons.attach_file, size: 20),
                              color: const Color(0xFF64748B),
                            ),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              tooltip: '更多',
                              onPressed: _showPlusSheet,
                              icon: const Icon(Icons.add_circle_outline,
                                  size: 20),
                              color: const Color(0xFF64748B),
                            ),
                            const Spacer(),
                            IconButton.filled(
                              visualDensity: VisualDensity.compact,
                              onPressed: _streaming ? null : () => _send(),
                              icon: _streaming
                                  ? const SizedBox(
                                      width: 18,
                                      height: 18,
                                      child: CircularProgressIndicator(
                                          strokeWidth: 2,
                                          color: Colors.white))
                                  : const Icon(Icons.arrow_upward, size: 20),
                            ),
                          ],
                        ),
                      ],
                    ),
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

}
