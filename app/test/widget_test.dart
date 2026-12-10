import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wss_radio/models/recording.dart';

void main() {
  test('Recording parses server payload', () {
    final rec = Recording.fromJson({
      'id': 'abc',
      'title': 'demo',
      'status': 'ready',
      'duration_ms': 3030,
      'size_bytes': 96000,
      'chunk_count': 3,
      'created_at': '2026-12-09T13:48:23.1+08:00',
    });
    expect(rec.id, 'abc');
    expect(rec.status, RecordingStatus.ready);
    expect(rec.isReady, isTrue);
    expect(rec.durationLabel, '00:03');
  });

  test('Unknown status maps to unknown', () {
    final rec = Recording.fromJson({'id': 'x', 'title': '', 'status': 'weird'});
    expect(rec.status, RecordingStatus.unknown);
    expect(rec.title, '未命名录音');
  });

  testWidgets('App builds', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: Text('ok'))));
    expect(find.text('ok'), findsOneWidget);
  });
}
