import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wss_radio/widgets/agent_message.dart';

Future<void> _pump(WidgetTester tester, Msg m) async {
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: ListView(children: [Bubble(msg: m)]),
    ),
  ));
  await tester.pump();
}

void main() {
  testWidgets('assistant chart attachment renders without exception',
      (tester) async {
    final m = Msg(role: 'assistant', content: '结论如下');
    m.attachments = [
      {
        'kind': 'chart',
        'spec': {
          'type': 'bar',
          'title': '录音统计',
          'labels': ['周一', '周二'],
          'series': {
            '数量': [3, 5],
          },
        },
      }
    ];
    await _pump(tester, m);
    expect(tester.takeException(), isNull);
  });

  testWidgets('pie chart renders without exception', (tester) async {
    final m = Msg(role: 'assistant', content: '占比');
    m.attachments = [
      {
        'kind': 'chart',
        'spec': {
          'type': 'pie',
          'title': '占比',
          'labels': ['A', 'B'],
          'series': {
            '数量': [3, 5],
          },
        },
      }
    ];
    await _pump(tester, m);
    expect(tester.takeException(), isNull);
  });

  testWidgets('table attachment renders without exception', (tester) async {
    final m = Msg(role: 'assistant', content: '明细');
    m.attachments = [
      {
        'kind': 'table',
        'columns': ['日期', '数量'],
        'rows': [
          ['12-10', 3],
          ['12-11', 5],
        ],
      }
    ];
    await _pump(tester, m);
    expect(tester.takeException(), isNull);
  });
}
