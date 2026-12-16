/// Data models for the recording app: user, recording and upload session.
class User {
  User({required this.id, required this.email});

  final int id;
  final String email;

  factory User.fromJson(Map<String, dynamic> json) =>
      User(id: json['id'] as int, email: json['email'] as String);
}

enum RecordingStatus { uploading, transcoding, ready, failed, unknown }

RecordingStatus _parseStatus(String? s) => switch (s) {
      'uploading' => RecordingStatus.uploading,
      'transcoding' => RecordingStatus.transcoding,
      'ready' => RecordingStatus.ready,
      'failed' => RecordingStatus.failed,
      _ => RecordingStatus.unknown,
    };

class Recording {
  Recording({
    required this.id,
    required this.title,
    required this.status,
    required this.durationMs,
    required this.sizeBytes,
    required this.chunkCount,
    required this.createdAt,
    this.errorMessage = '',
    this.transcript = '',
  });

  final String id;
  final String title;
  final RecordingStatus status;
  final int durationMs;
  final int sizeBytes;
  final int chunkCount;
  final DateTime createdAt;
  final String errorMessage;
  // Speech-to-text captured live while recording (empty when unavailable).
  final String transcript;

  bool get isReady => status == RecordingStatus.ready;

  String get statusLabel => switch (status) {
        RecordingStatus.uploading => '上传中',
        RecordingStatus.transcoding => '转码中',
        RecordingStatus.ready => '可播放',
        RecordingStatus.failed => '失败',
        RecordingStatus.unknown => '未知',
      };

  String get durationLabel {
    final totalSecs = durationMs ~/ 1000;
    final m = (totalSecs ~/ 60).toString().padLeft(2, '0');
    final s = (totalSecs % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  factory Recording.fromJson(Map<String, dynamic> json) => Recording(
        id: json['id'] as String,
        title: (json['title'] as String?)?.trim().isNotEmpty == true
            ? json['title'] as String
            : '未命名录音',
        status: _parseStatus(json['status'] as String?),
        durationMs: (json['duration_ms'] as num?)?.toInt() ?? 0,
        sizeBytes: (json['size_bytes'] as num?)?.toInt() ?? 0,
        chunkCount: (json['chunk_count'] as num?)?.toInt() ?? 0,
        createdAt: DateTime.tryParse(json['created_at'] as String? ?? '')?.toLocal() ?? DateTime.now(),
        errorMessage: json['error_message'] as String? ?? '',
        transcript: json['transcript'] as String? ?? '',
      );
}

class RecordingPage {
  RecordingPage({required this.items, required this.total, required this.page, required this.size});

  final List<Recording> items;
  final int total;
  final int page;
  final int size;

  factory RecordingPage.fromJson(Map<String, dynamic> json) => RecordingPage(
        items: (json['items'] as List<dynamic>)
            .map((e) => Recording.fromJson(e as Map<String, dynamic>))
            .toList(),
        total: (json['total'] as num?)?.toInt() ?? 0,
        page: (json['page'] as num?)?.toInt() ?? 1,
        size: (json['size'] as num?)?.toInt() ?? 20,
      );
}

/// A recording session currently being uploaded from this device.
class LocalSession {
  LocalSession({
    required this.recordingId,
    required this.title,
    required this.filePath,
    required this.contentType,
    this.nextSeq = 0,
    this.uploadedBytes = 0,
    this.done = false,
    this.error,
    this.failedSeq,
  });

  final String recordingId;
  final String title;
  final String filePath;
  final String contentType;
  int nextSeq;
  int uploadedBytes;
  bool done;
  String? error;
  int? failedSeq;
}
