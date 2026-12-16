// Streams PCM16 from the microphone, buffers ~5s chunks and uploads each one
// while recording continues, with local session persistence for resume.
import 'dart:async';
import 'dart:typed_data';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../api/api_client.dart';
import '../models/recording.dart';
import 'asr_stream_service.dart';
import 'keep_alive_service.dart';

// Records PCM16 audio via platform streaming, buffering ~5s segments and
/// uploading each one as a chunk while recording continues.
///
/// PCM is platform-uniform: the server is told the exact rate/channels via
/// `audio/pcm;rate=...;channels=...` and transcodes it to MP3.
class RecorderService extends ChangeNotifier {
  RecorderService(this._api);

  final ApiClient _api;
  final AudioRecorder _recorder = AudioRecorder();

  // 16kHz mono PCM16 = 32,000 bytes/sec → 5s ≈ 160 KB per chunk.
  static const int sampleRate = 16000;
  static const int channels = 1;
  static const int chunkSeconds = 5;
  static const int _chunkBytes = sampleRate * channels * 2 * chunkSeconds;

  LocalSession? _session;
  StreamSubscription<Uint8List>? _sub;
  // Live speech-to-text while recording (same PCM stream goes to the server's
  // /api/v1/asr/stream WebSocket). Interim text refines live; each committed
  // utterance appends. Null until recording starts.
  AsrStreamService? _asr;
  String _transcriptCommitted = '';
  String _transcriptInterim = '';
  final BytesBuilder _buffer = BytesBuilder(copy: false);
  bool _finalizing = false;
  int _nextChunkSeqNow = 0;
  DateTime? _startedAt;

  LocalSession? get session => _session;
  bool get isRecording => _session != null && !(_session!.done);
  bool get isUploading => _session != null && !_session!.done;
  Duration get elapsed =>
      _startedAt == null ? Duration.zero : DateTime.now().difference(_startedAt!);

  /// Live transcript captured so far: committed utterances plus the current
  /// interim preview. Empty when transcription is unavailable or silent.
  String get transcript {
    final all = (_transcriptCommitted + _transcriptInterim).trim();
    return all;
  }

  /// Starts recording and returns once the remote session exists.
  /// Uploads run in the background as audio arrives.
  Future<void> startRecording({String? title}) async {
    if (_session != null) return;
    if (!await _recorder.hasPermission()) {
      throw Exception('麦克风权限未授权');
    }

    const contentType = 'audio/pcm;rate=$sampleRate;channels=$channels;bits=16';
    final rec = await _api.createRecording(
      title: (title == null || title.trim().isEmpty) ? '录音 ${_fmtDate(DateTime.now())}' : title.trim(),
      contentType: contentType,
    );

    final dir = await getApplicationDocumentsDirectory();
    final path = '${dir.path}/rec_${rec.id}.pcm';

    final session = LocalSession(
      recordingId: rec.id,
      title: rec.title,
      filePath: path,
      contentType: contentType,
    );
    _session = session;
    _nextChunkSeqNow = 0;
    _buffer.clear();
    _startedAt = DateTime.now();
    notifyListeners();

    // Android suspends microphone capture when the screen turns off or the
    // app leaves the foreground unless a foreground service runs AND the CPU
    // stays awake. Keep the screen on for the whole session; this is the most
    // reliable guard against the "silent tail" (empty buffers after ~30s).
    if (Platform.isAndroid) {
      try {
        await KeepAliveService.startForRecording();
      } catch (_) {}
    }
    try {
      await WakelockPlus.enable();
    } catch (_) {}

    final stream = await _recorder.startStream(const RecordConfig(
      encoder: AudioEncoder.pcm16bits,
      sampleRate: sampleRate,
      numChannels: channels,
    ));

    // Start live transcription alongside the recording. Failure is softer
    // than a recording failure: audio capture must go on without subtitles.
    await _startLiveTranscript();

    final sink = File(path).openWrite();
    _silenceRun = 0;
    _sub = stream.listen((data) {
      sink.add(data);
      _buffer.add(data);
      _trackSilence(data);
      _flushFullChunks();
      _asr?.addPcm(data);
    }, onError: (Object e) {
      session.error = '录音错误: $e';
      notifyListeners();
    });

    _sink = sink;
  }

  // --- Live transcription ---

  Future<void> _startLiveTranscript() async {
    _transcriptCommitted = '';
    _transcriptInterim = '';
    try {
      final asr = AsrStreamService(() => _api.asrStreamUri());
      asr.onText = (text, isFinal) {
        if (isFinal) {
          if (_transcriptInterim.isNotEmpty) {
            _transcriptCommitted = _joinText(_transcriptCommitted, _transcriptInterim);
          }
          _transcriptInterim = '';
        } else {
          _transcriptInterim = text;
        }
        notifyListeners();
      };
      // Recognition problems (gateway down, poor network) never stop the
      // recording; the transcript simply stays empty or partial.
      asr.onError = (_) {};
      await asr.connect();
      _asr = asr;
    } catch (_) {
      _asr = null;
    }
  }

  static String _joinText(String a, String b) {
    if (a.isEmpty) return b;
    if (b.isEmpty) return a;
    return '$a$b';
  }

  /// Sends CloseStream, waits briefly for the last utterance, and drops the
  /// live stream. Called when recording stops or aborts.
  Future<void> _stopLiveTranscript() async {
    final asr = _asr;
    _asr = null;
    if (asr != null) {
      try {
        await asr.close();
      } catch (_) {}
    }
  }

  /// The full transcript to persist after recording ends.
  String get finalTranscript => transcript;

  // --- Capture health tracking ---
  // Detects the Android failure mode where the mic is suspended but empty
  // buffers keep arriving (audio ends up with a long silent tail).
  int _silenceRun = 0;
  static const int _silenceLimitChunks = 3; // ~15s of pure silence
  bool _captureWarning = false;

  bool get captureWarning => _captureWarning;

  void _trackSilence(List<int> pcm) {
    // PCM16: peak amplitude over this buffer.
    var peak = 0;
    for (var i = 0; i + 1 < pcm.length; i += 2) {
      final v = (pcm[i] | (pcm[i + 1] << 8)).toSigned(16).abs();
      if (v > peak) peak = v;
    }
    final session = _session;
    if (peak < 50) {
      _silenceRun++;
      if (_silenceRun == _silenceLimitChunks && session != null) {
        _captureWarning = true;
        session.error = '检测到麦克风信号中断，可能被系统挂起，请保持应用前台或开启常驻后台';
        notifyListeners();
      }
    } else {
      _silenceRun = 0;
      _captureWarning = false;
    }
  }

  IOSink? _sink;

  void _flushFullChunks() {
    while (_buffer.length >= _chunkBytes) {
      final all = _buffer.takeBytes();
      final chunk = all.sublist(0, _chunkBytes);
      final rest = all.sublist(_chunkBytes);
      if (rest.isNotEmpty) _buffer.add(rest);
      _enqueueUpload(chunk);
    }
  }

  // Serial upload chain so seq ordering is preserved.
  Future<void> _uploadChain = Future.value();

  void _enqueueUpload(List<int> chunk) {
    final session = _session;
    if (session == null) return;
    final seq = _nextChunkSeqNow++;
    _uploadChain = _uploadChain.then((_) => _uploadWithRetry(session, seq, chunk));
  }

  static const int _maxUploadAttempts = 6;
  static const _kSession = 'rec_session';

  /// Persists the in-progress session so uploads can resume after a restart.
  Future<void> _persistSession(LocalSession? s) async {
    final prefs = await SharedPreferences.getInstance();
    if (s == null || s.done) {
      await prefs.remove(_kSession);
      return;
    }
    await prefs.setString(_kSession, jsonEncode({
      'recording_id': s.recordingId,
      'title': s.title,
      'file_path': s.filePath,
      'content_type': s.contentType,
      'next_seq': s.nextSeq,
      'uploaded_bytes': s.uploadedBytes,
    }));
  }

  /// Loads a persisted unfinished session (call once at startup).
  /// Returns it if the local PCM file still exists.
  Future<LocalSession?> restorePendingSession() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kSession);
    if (raw == null) return null;
    try {
      final m = jsonDecode(raw) as Map<String, dynamic>;
      final path = m['file_path'] as String? ?? '';
      if (path.isEmpty || !await File(path).exists()) {
        await prefs.remove(_kSession);
        return null;
      }
      final s = LocalSession(
        recordingId: m['recording_id'] as String,
        title: m['title'] as String? ?? '未命名录音',
        filePath: path,
        contentType: m['content_type'] as String? ?? 'audio/pcm;rate=16000;channels=1;bits=16',
        nextSeq: (m['next_seq'] as num?)?.toInt() ?? 0,
        uploadedBytes: (m['uploaded_bytes'] as num?)?.toInt() ?? 0,
      );
      _session = s;
      notifyListeners();
      return s;
    } catch (_) {
      await prefs.remove(_kSession);
      return null;
    }
  }

  Future<void> _uploadWithRetry(LocalSession session, int seq, List<int> chunk) async {
    if (session.error != null) return;
    var attempt = 0;
    while (true) {
      try {
        await _api.uploadChunk(session.recordingId, seq, chunk);
        session.nextSeq = seq + 1;
        session.uploadedBytes += chunk.length;
        await _persistSession(session);
        notifyListeners();
        return;
      } catch (e) {
        attempt++;
        if (attempt >= _maxUploadAttempts) {
          session.failedSeq = seq;
          session.error = '分片 $seq 上传失败，网络恢复后可重试';
          notifyListeners();
          return;
        }
        notifyListeners();
        // 1s, 2s, 4s, 8s, 10s — survives brief network drops.
        final wait = [1, 2, 4, 8, 10][attempt - 1];
        await Future.delayed(Duration(seconds: wait));
      }
    }
  }

  /// Retries all chunks not yet on the server using the locally recorded PCM
  /// file. Safe to call after [stopAndFinish] failed or after an app restart.
  Future<Recording> retryPendingUpload() async {
    final session = _session;
    if (session == null) {
      throw Exception('没有可恢复的录音会话');
    }
    final (rec, uploaded) = await _api.getRecording(session.recordingId);
    final bytes = await File(session.filePath).readAsBytes();
    final existing = uploaded.toSet();

    var seq = 0;
    for (var offset = 0; offset < bytes.length; offset += _chunkBytes, seq++) {
      final end = (offset + _chunkBytes).clamp(0, bytes.length);
      if (existing.contains(seq)) continue;
      var attempt = 0;
      while (true) {
        try {
          await _api.uploadChunk(session.recordingId, seq, bytes.sublist(offset, end));
          break;
        } catch (e) {
          attempt++;
          if (attempt >= _maxUploadAttempts) rethrow;
          await Future.delayed(Duration(seconds: [1, 2, 4, 8, 10][attempt - 1]));
        }
      }
      session.uploadedBytes = offset + (end - offset);
      notifyListeners();
    }

    final completed = await _api.completeRecording(rec.id);
    session.error = null;
    session.failedSeq = null;
    session.done = true;
    _startedAt = null;
    await _persistSession(null);
    notifyListeners();
    return completed;
  }

  /// Stops recording, flushes the tail chunk, completes the session, and
  /// triggers server-side transcoding.
  Future<Recording?> stopAndFinish() async {
    final session = _session;
    if (session == null || _finalizing) return null;
    _finalizing = true;
    notifyListeners();

    try {
      await _recorder.stop();
      await _sub?.cancel();
      _sub = null;
      await _sink?.flush();
      await _sink?.close();
      _sink = null;

      // Tail chunk (may be partial).
      final tail = _buffer.takeBytes();
      if (tail.isNotEmpty) {
        final seq = _nextChunkSeqNow++;
        await _uploadWithRetry(session, seq, tail);
      }

      await _uploadChain; // ensure all queued chunks have settled

      // Flush live transcription and persist the transcript before complete.
      await _stopLiveTranscript();
      final savedTranscript = transcript.trim();
      if (savedTranscript.isNotEmpty) {
        try {
          await _api.saveTranscript(session.recordingId, savedTranscript);
        } catch (_) {
          // Transcript persistence is best-effort; the audio still uploads.
        }
      }

      if (session.error != null) {
        session.done = true;
        _finalizing = false;
        notifyListeners();
        throw Exception(session.error);
      }

      final rec = await _api.completeRecording(session.recordingId);
      session.done = true;
      _startedAt = null;
      await _persistSession(null);
      notifyListeners();
      return rec;
    } finally {
      _finalizing = false;
      notifyListeners();
      try {
        await WakelockPlus.disable();
      } catch (_) {}
      // Only stop the foreground service if the user didn't opt into keep-alive.
      if (Platform.isAndroid) {
        KeepAliveService.stopAfterRecordingUnlessUserEnabled();
      }
    }
  }

  /// Discards the local session reference (does not delete server data).
  void clearSession() {
    _session?.done = true;
    _session = null;
    _startedAt = null;
    _transcriptCommitted = '';
    _transcriptInterim = '';
    _persistSession(null);
    notifyListeners();
  }

  /// Aborts the current recording without uploading and deletes the server
  /// session. Used by the "取消录音" action.
  Future<void> abortRecording() async {
    final session = _session;
    try {
      await _recorder.stop();
    } catch (_) {}
    await _stopLiveTranscript();
    _transcriptCommitted = '';
    _transcriptInterim = '';
    await _sub?.cancel();
    _sub = null;
    try {
      await _sink?.flush();
      await _sink?.close();
    } catch (_) {}
    _sink = null;
    _buffer.clear();
    _startedAt = null;
    try {
      await WakelockPlus.disable();
    } catch (_) {}
    if (Platform.isAndroid) {
      KeepAliveService.stopAfterRecordingUnlessUserEnabled();
    }
    if (session != null) {
      try {
        await _api.deleteRecording(session.recordingId);
      } catch (_) {}
    }
    _session = null;
    await _persistSession(null);
    notifyListeners();
  }

  /// Uploads an already-recorded PCM file chunk by chunk. Used for retry of
  /// an interrupted session: chunks already present on the server are skipped.
  Future<Recording> resumeUpload(String recordingId, String filePath, String contentType) async {
    final (rec, alreadyUploaded) = await _api.getRecording(recordingId);
    final bytes = await File(filePath).readAsBytes();
    final existing = alreadyUploaded.toSet();

    var seq = 0;
    for (var offset = 0; offset < bytes.length; offset += _chunkBytes, seq++) {
      final end = (offset + _chunkBytes).clamp(0, bytes.length);
      if (existing.contains(seq)) continue;
      await _api.uploadChunk(recordingId, seq, bytes.sublist(offset, end));
    }
    return _api.completeRecording(rec.id);
  }

  @override
  void dispose() {
    _sub?.cancel();
    _asr?.close();
    _sink?.close();
    _recorder.dispose();
    super.dispose();
  }

  static String _fmtDate(DateTime t) =>
      '${t.year}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')} '
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
}
