import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Realtime speech-to-text over WebSocket, mirroring cc-haha's voice_stream
/// protocol: binary frames carry 16kHz mono PCM16 audio; JSON control messages
/// are KeepAlive / CloseStream; the server replies with TranscriptText
/// (interim or refined text) and TranscriptEndpoint (utterance finished).
///
/// The endpoint is supplied as a [Uri] factory so both the agent endpoint
/// (/api/agent/asr/stream) and the recording API (/api/v1/asr/stream, with the
/// app user's JWT) reuse the same client.
///
/// Usage:
///   final s = AsrStreamService(() => uri);
///   s.onText = (text, isFinal) => ...;
///   await s.connect();
///   s.addPcm(chunk);        // from recorder.startStream()
///   await s.close();        // sends CloseStream, flushes final text
class AsrStreamService {
  AsrStreamService(this._uri, {this.lang = 'zh'});

  final Uri Function() _uri;
  final String lang;

  /// Called for each transcript update. [isFinal] is false for interim
  /// previews (replace the previous interim) and true once an utterance is
  /// committed (append it and clear the interim).
  void Function(String text, bool isFinal)? onText;
  void Function(String error)? onError;
  void Function()? onClosed;

  WebSocket? _ws;
  Timer? _keepalive;
  final _closed = Completer<void>();
  bool _closing = false;

  bool get isConnected => _ws != null && _ws!.readyState == WebSocket.open;

  Future<void> connect({Duration timeout = const Duration(seconds: 5)}) async {
    final uri = _uri();
    // Bound the connect: an unreachable ASR host must not stall recording
    // start (callers treat a failed connect as "transcription unavailable").
    final ws = await WebSocket.connect(uri.toString()).timeout(timeout);
    ws.pingInterval = const Duration(seconds: 20);
    _ws = ws;
    // An immediate KeepAlive tells the server we're active before the audio
    // device warms up (same reason cc-haha sends one on open).
    _sendControl('KeepAlive');
    _keepalive = Timer.periodic(const Duration(seconds: 8), (_) {
      _sendControl('KeepAlive');
    });
    ws.listen(
      _onMessage,
      onError: (Object e) {
        if (!_closing) onError?.call('$e');
        _finish();
      },
      onDone: _finish,
      cancelOnError: false,
    );
  }

  void _sendControl(String type) {
    final ws = _ws;
    if (ws == null || ws.readyState != WebSocket.open) return;
    try {
      ws.add(jsonEncode({'type': type}));
    } catch (_) {}
  }

  /// Streams one PCM16 chunk (16kHz mono) to the server.
  void addPcm(List<int> pcm) {
    final ws = _ws;
    if (_closing || ws == null || ws.readyState != WebSocket.open) return;
    try {
      ws.add(pcm);
    } catch (_) {}
  }

  void _onMessage(dynamic raw) {
    if (raw is! String) return; // binary frames are not expected from server
    Map<String, dynamic> msg;
    try {
      msg = jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    switch (msg['type']) {
      case 'TranscriptText':
        final text = (msg['data'] as String? ?? '').trim();
        if (text.isNotEmpty) onText?.call(text, false);
      case 'TranscriptEndpoint':
        onText?.call('', true);
      case 'TranscriptError':
        onError?.call('${msg['description'] ?? msg['error_code'] ?? '识别错误'}');
      case 'error':
        onError?.call('${msg['message'] ?? '识别服务错误'}');
    }
  }

  void _finish() {
    _keepalive?.cancel();
    _keepalive = null;
    _ws = null;
    if (!_closed.isCompleted) _closed.complete();
    onClosed?.call();
  }

  /// Sends CloseStream so the server flushes the last utterance, waits briefly
  /// for the final TranscriptEndpoint, then closes the socket.
  Future<void> close({Duration timeout = const Duration(seconds: 4)}) async {
    if (_closing) return;
    _closing = true;
    final ws = _ws;
    if (ws != null && ws.readyState == WebSocket.open) {
      try {
        ws.add(jsonEncode({'type': 'CloseStream'}));
      } catch (_) {}
      try {
        await _closed.future.timeout(timeout);
      } catch (_) {}
      try {
        await ws.close();
      } catch (_) {}
    }
    _finish();
  }
}
