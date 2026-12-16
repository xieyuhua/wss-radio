// HTTP client for the AI assistant module: streaming chat (SSE), sessions,
// model profiles, knowledge base, notes, skills and voice transcription.
import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

// One SSE event from the agent chat stream.
class AgentEvent {
  AgentEvent(this.type, this.data);
  final String type;
  final dynamic data;
}

/// Streaming HTTP client for the AI agent (POST /api/agent/chat, SSE).
class AgentService extends ChangeNotifier {
  AgentService(this._dio);

  final Dio _dio;

  set baseUrl(String v) => _dio.options.baseUrl = v;
  String get httpBaseUrl => _dio.options.baseUrl;
  String? _token;
  String? get authToken => _token;
  set token(String? v) => _token = v;

  /// Builds the WebSocket URL for streaming speech-to-text, derived from the
  /// HTTP base URL (http→ws, https→wss).
  Uri asrStreamUri({String lang = 'zh'}) {
    var base = _dio.options.baseUrl.replaceAll(RegExp(r'/+$'), '');
    base = base.replaceFirst('https://', 'wss://').replaceFirst('http://', 'ws://');
    return Uri.parse('$base/api/agent/asr/stream').replace(queryParameters: {
      'lang': lang,
      if (_token != null && _token!.isNotEmpty) 'token': _token!,
    });
  }

  Map<String, String> get _auth => _token == null ? {} : {'Authorization': 'Bearer $_token'};

  Future<(String token, Map<String, dynamic> user)> login(String username, String password) async {
    final resp = await _dio.post('/api/agent/login',
        data: {'username': username, 'password': password});
    final data = resp.data as Map<String, dynamic>;
    return (data['token'] as String, data['user'] as Map<String, dynamic>);
  }

  Future<Map<String, dynamic>> me() async {
    final resp = await _dio.get('/api/agent/me', options: Options(headers: _auth));
    return resp.data as Map<String, dynamic>;
  }

  Future<void> deleteSession(int id) async {
    await _dio.delete('/api/agent/sessions/$id', options: Options(headers: _auth));
  }

  Future<void> deleteAllSessions() async {
    await _dio.delete('/api/agent/sessions', options: Options(headers: _auth));
  }

  /// Loads a page of the user's sessions (newest first). Pass [offset] from a
  /// previous page's `nextOffset` to fetch older sessions.
  Future<
      ({
        List<Map<String, dynamic>> items,
        bool hasMore,
        int nextOffset,
      })> sessions({int limit = 20, int offset = 0}) async {
    final resp = await _dio.get(
      '/api/agent/sessions',
      queryParameters: {'limit': limit, if (offset > 0) 'offset': offset},
      options: Options(headers: _auth),
    );
    final data = resp.data as Map<String, dynamic>;
    return (
      items: (data['items'] as List).cast<Map<String, dynamic>>(),
      hasMore: data['has_more'] == true,
      nextOffset: (data['next_offset'] as num?)?.toInt() ?? 0,
    );
  }

  Future<int> createSession(String roleKey) async {
    final resp = await _dio.post('/api/agent/sessions',
        data: {'role_key': roleKey}, options: Options(headers: _auth));
    return (resp.data['id'] as num).toInt();
  }

  /// Loads one page of a session's messages. Without [beforeId] the newest
  /// page is returned; pass the previous `nextBeforeId` to load older pages.
  Future<
      ({
        List<Map<String, dynamic>> messages,
        bool hasMore,
        int nextBeforeId,
      })> messages(int sessionId, {int limit = 30, int beforeId = 0}) async {
    final resp = await _dio.get(
      '/api/agent/sessions/$sessionId',
      queryParameters: {
        'limit': limit,
        if (beforeId > 0) 'before_id': beforeId,
      },
      options: Options(headers: _auth),
    );
    final data = resp.data as Map<String, dynamic>;
    return (
      messages: (data['messages'] as List).cast<Map<String, dynamic>>(),
      hasMore: data['has_more'] == true,
      nextBeforeId: (data['next_before_id'] as num?)?.toInt() ?? 0,
    );
  }

  Future<List<String>> hotQuestions() async {
    try {
      final resp = await _dio.get('/api/agent/hot-questions', options: Options(headers: _auth));
      return (resp.data['items'] as List).map((e) => e['question'] as String).toList();
    } catch (_) {
      return [];
    }
  }

  /// Uploads one document and returns {name,size,chars,truncated,text}.
  Future<Map<String, dynamic>> uploadFile(String path, String filename) async {
    final form = FormData.fromMap({
      'file': await MultipartFile.fromFile(path, filename: filename),
    });
    final resp = await _dio.post(
      '/api/agent/upload',
      data: form,
      options: Options(
        headers: _auth,
        receiveTimeout: const Duration(minutes: 2),
        sendTimeout: const Duration(minutes: 2),
      ),
    );
    return resp.data as Map<String, dynamic>;
  }

  /// Sends a recorded audio clip (WAV bytes) and returns recognized text.
  Future<String> transcribe(List<int> audioBytes, {String filename = 'clip.wav', String lang = 'zh'}) async {
    final resp = await _dio.post(
      '/api/agent/asr?filename=$filename&lang=$lang',
      data: Stream.fromIterable([audioBytes]),
      options: Options(
        headers: {
          ..._auth,
          Headers.contentTypeHeader: 'audio/wav',
          Headers.contentLengthHeader: audioBytes.length,
        },
        receiveTimeout: const Duration(seconds: 90),
      ),
    );
    final data = resp.data as Map<String, dynamic>;
    return (data['text'] as String?)?.trim() ?? '';
  }

  // ---- model profiles ----
  Future<List<Map<String, dynamic>>> models() async {
    final resp = await _dio.get('/api/agent/models', options: Options(headers: _auth));
    return (resp.data['items'] as List).cast<Map<String, dynamic>>();
  }

  /// Lists model names actually served by the upstream provider (falls back to
  /// an empty list on error so the UI can still show saved profiles).
  Future<List<String>> remoteModels({int profileId = 0}) async {
    try {
      final resp = await _dio.get(
        '/api/agent/models/remote',
        queryParameters: {if (profileId > 0) 'profile_id': profileId},
        options: Options(
            headers: _auth, receiveTimeout: const Duration(seconds: 20)),
      );
      return (resp.data['items'] as List).map((e) => '$e').toList();
    } catch (_) {
      return const [];
    }
  }

  Future<void> saveModel(Map<String, dynamic> m) async {
    await _dio.post('/api/agent/models', data: m, options: Options(headers: _auth));
  }

  Future<void> deleteModel(int id) async {
    await _dio.delete('/api/agent/models/$id', options: Options(headers: _auth));
  }

  // ---- AI recorder notes ----
  Future<List<Map<String, dynamic>>> notes() async {
    final resp = await _dio.get('/api/agent/notes', options: Options(headers: _auth));
    return (resp.data['items'] as List).cast<Map<String, dynamic>>();
  }

  Future<Map<String, dynamic>> createNote({
    required String transcript,
    String title = '',
    int durationMs = 0,
    bool generate = true,
    int profileId = 0,
  }) async {
    final resp = await _dio.post('/api/agent/notes', data: {
      'title': title,
      'transcript': transcript,
      'duration_ms': durationMs,
      'generate': generate,
      'profile_id': profileId,
    }, options: Options(headers: _auth, receiveTimeout: const Duration(minutes: 3)));
    return resp.data as Map<String, dynamic>;
  }

  Future<Map<String, dynamic>> note(int id) async {
    final resp = await _dio.get('/api/agent/notes/$id', options: Options(headers: _auth));
    return resp.data as Map<String, dynamic>;
  }

  Future<void> deleteNote(int id) async {
    await _dio.delete('/api/agent/notes/$id', options: Options(headers: _auth));
  }

  Future<String> askNote(int id, String question) async {
    final resp = await _dio.post('/api/agent/notes/$id/ask',
        data: {'question': question},
        options: Options(headers: _auth, receiveTimeout: const Duration(minutes: 2)));
    return (resp.data['answer'] as String?) ?? '';
  }

  // ---- skills ----
  Future<List<Map<String, dynamic>>> skills() async {
    final resp = await _dio.get('/api/agent/skills', options: Options(headers: _auth));
    return (resp.data['items'] as List).cast<Map<String, dynamic>>();
  }

  Future<void> saveSkill(Map<String, dynamic> s) async {
    await _dio.post('/api/agent/skills', data: s, options: Options(headers: _auth));
  }

  Future<void> deleteSkill(int id) async {
    await _dio.delete('/api/agent/skills/$id', options: Options(headers: _auth));
  }

  Future<Map<String, dynamic>> getLLM() async {
    final resp = await _dio.get('/api/agent/llm', options: Options(headers: _auth));
    return resp.data as Map<String, dynamic>;
  }

  Future<void> saveLLM(Map<String, dynamic> cfg) async {
    await _dio.post('/api/agent/llm', data: cfg, options: Options(headers: _auth));
  }

  Future<Map<String, dynamic>> testLLM(Map<String, dynamic> cfg) async {
    final resp = await _dio.post('/api/agent/llm/test', data: cfg, options: Options(headers: _auth));
    return resp.data as Map<String, dynamic>;
  }

  /// Streams a chat turn. Yields parsed events; callers update UI incrementally.
  Stream<AgentEvent> chat({
    required int sessionId,
    required String roleKey,
    required String input,
    String clarifyAnswer = '',
    bool planApproved = false,
    int profileId = 0,
    String model = '',
    List<Map<String, dynamic>> files = const [],
  }) async* {
    final response = await _dio.post<ResponseBody>(
      '/api/agent/chat',
      data: {
        'session_id': sessionId,
        'role_key': roleKey,
        'input': input,
        'clarify_answer': clarifyAnswer,
        'plan_approved': planApproved,
        'profile_id': profileId,
        if (model.isNotEmpty) 'model': model,
        if (files.isNotEmpty) 'files': files,
      },
      options: Options(
        headers: _auth,
        responseType: ResponseType.stream,
        receiveTimeout: const Duration(minutes: 5),
      ),
    );
    final stream = response.data!.stream;
    var buffer = '';
    await for (final chunk in stream) {
      buffer += utf8.decode(chunk, allowMalformed: true);
      final parts = buffer.split('\n\n');
      buffer = parts.removeLast();
      for (final part in parts) {
        final line = part.trim();
        if (!line.startsWith('data:')) continue;
        try {
          final ev = jsonDecode(line.substring(5).trim()) as Map<String, dynamic>;
          yield AgentEvent(ev['type'] as String? ?? '', ev['data']);
        } catch (_) {}
      }
    }
  }
}
