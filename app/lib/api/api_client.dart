// Typed REST client for the recording API (auth, recordings, chunks,
// playback, messaging) built on Dio.
import 'dart:io';

import 'package:dio/dio.dart';

import '../models/recording.dart';
import '../services/push_service.dart';

// Thrown for non-2xx responses, with a human-readable message.
class ApiException implements Exception {
  ApiException(this.statusCode, this.message);

  final int statusCode;
  final String message;

  @override
  String toString() => message;
}

class ApiClient {
  ApiClient({required String baseUrl})
      : _dio = Dio(BaseOptions(
          baseUrl: baseUrl,
          connectTimeout: const Duration(seconds: 20),
          receiveTimeout: const Duration(seconds: 60),
          sendTimeout: const Duration(seconds: 60),
        ));

  final Dio _dio;
  String? _token;

  set token(String? value) => _token = value;

  set baseUrl(String value) => _dio.options.baseUrl = value;
  String get baseUrl => _dio.options.baseUrl;

  /// Exposes the configured Dio for auxiliary services (e.g. upgrade check).
  Dio get dio => _dio;

  String? get authToken => _token;

  /// Builds the WebSocket URL for live speech-to-text while recording
  /// (GET /api/v1/asr/stream, voice_stream protocol). Token rides as ?token=
  /// because WebSocket clients cannot set Authorization headers.
  Uri asrStreamUri({String lang = 'zh'}) {
    var base = _dio.options.baseUrl.replaceAll(RegExp(r'/+$'), '');
    base = base.replaceFirst('https://', 'wss://').replaceFirst('http://', 'ws://');
    return Uri.parse('$base/api/v1/asr/stream').replace(queryParameters: {
      'lang': lang,
      if (_token != null && _token!.isNotEmpty) 'token': _token!,
    });
  }

  // ---------- Auth ----------

  Future<(String token, User user)> register(String email, String password) async {
    final data = await _post('/api/v1/auth/register', {'email': email, 'password': password});
    return (data['token'] as String, User.fromJson(data['user'] as Map<String, dynamic>));
  }

  Future<(String token, User user)> login(String email, String password) async {
    final data = await _post('/api/v1/auth/login', {'email': email, 'password': password});
    return (data['token'] as String, User.fromJson(data['user'] as Map<String, dynamic>));
  }

  // ---------- Recordings ----------

  Future<Recording> createRecording({required String title, required String contentType}) async {
    final data = await _post('/api/v1/recordings', {
      'title': title,
      'content_type': contentType,
    });
    return Recording.fromJson(data);
  }

  Future<void> uploadChunk(String recordingId, int seq, List<int> bytes) async {
    await _request(() => _dio.post(
          '/api/v1/recordings/$recordingId/chunks',
          queryParameters: {'seq': seq},
          data: Stream.fromIterable([bytes]),
          options: Options(
            headers: {
              ..._authHeaders,
              Headers.contentTypeHeader: 'application/octet-stream',
              Headers.contentLengthHeader: bytes.length,
            },
          ),
        ));
  }

  Future<Recording> completeRecording(String recordingId) async {
    final data = await _post('/api/v1/recordings/$recordingId/complete', null);
    return Recording.fromJson(data);
  }

  Future<(Recording, List<int> uploadedSeqs)> getRecording(String id) async {
    final data = await _get('/api/v1/recordings/$id');
    final rec = Recording.fromJson(data['recording'] as Map<String, dynamic>);
    final seqs = (data['chunks'] as List<dynamic>)
        .map((e) => (e as Map<String, dynamic>)['seq'] as int)
        .toList();
    return (rec, seqs);
  }

  Future<RecordingPage> listRecordings({int page = 1, int size = 20}) async {
    final data = await _get('/api/v1/recordings?page=$page&size=$size');
    return RecordingPage.fromJson(data);
  }

  Future<String> playbackUrl(String id) async {
    final data = await _get('/api/v1/recordings/$id/playback');
    return data['url'] as String;
  }

  Future<String> downloadUrl(String id) async {
    final data = await _get('/api/v1/recordings/$id/download');
    return data['url'] as String;
  }

  /// Persists the live transcript captured while recording.
  Future<void> saveTranscript(String recordingId, String transcript) async {
    await _request(() => _dio.post(
          '/api/v1/recordings/$recordingId/transcript',
          data: {'transcript': transcript},
          options: Options(headers: _authHeaders),
        ));
  }

  Future<void> deleteRecording(String id) async {
    await _request(() => _dio.delete('/api/v1/recordings/$id', options: Options(headers: _authHeaders)));
  }

  /// Soft-deletes a batch of messages from this user's list.
  Future<int> hideMessages(List<int> ids) async {
    final data = await _post('/api/v1/messages/hide', {'ids': ids});
    return (data['hidden'] as num?)?.toInt() ?? 0;
  }

  /// Soft-deletes a single message from this user's list.
  Future<void> deleteMessage(int id) async {
    await _request(() => _dio.delete('/api/v1/messages/$id', options: Options(headers: _authHeaders)));
  }

  Future<List<PushMessage>> listMessages({int page = 1, int size = 50}) async {
    final data = await _get('/api/v1/messages?page=$page&size=$size');
    return (data['items'] as List<dynamic>)
        .map((e) => PushMessage.fromItem(e as Map<String, dynamic>))
        .toList();
  }

  /// Downloads the presigned MP3 to [destPath].
  Future<void> downloadToFile(String url, String destPath) async {
    await _dio.download(url, destPath, options: Options(headers: {}));
  }

  // ---------- Internals ----------

  Map<String, String> get _authHeaders =>
      _token == null ? {} : {HttpHeaders.authorizationHeader: 'Bearer $_token'};

  Future<Map<String, dynamic>> _get(String path) =>
      _request(() => _dio.get(path, options: Options(headers: _authHeaders)));

  Future<Map<String, dynamic>> _post(String path, Map<String, dynamic>? body) =>
      _request(() => _dio.post(path, data: body, options: Options(headers: _authHeaders)));

  Future<Map<String, dynamic>> _request(Future<Response> Function() send) async {
    try {
      final resp = await send();
      final data = resp.data;
      if (data is Map<String, dynamic>) return data;
      return {'data': data};
    } on DioException catch (e) {
      final status = e.response?.statusCode ?? 0;
      final body = e.response?.data;
      String message = 'Network error';
      if (body is Map && body['error'] is String) {
        message = body['error'] as String;
      } else if (e.message != null) {
        message = e.message!;
      }
      throw ApiException(status, message);
    }
  }
}
