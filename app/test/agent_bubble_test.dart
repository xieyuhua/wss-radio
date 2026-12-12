import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wss_radio/widgets/agent_message.dart';

Future<void> _pump(WidgetTester tester, Msg m, {bool live = false}) async {
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: ListView(children: [Bubble(msg: m, live: live)]),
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

  testWidgets('live reasoning auto-expands, collapsed after finish',
      (tester) async {
    final m = Msg(
        role: 'assistant', content: '答', reasoning: '这是模型的思考内容');
    await _pump(tester, m, live: true);
    expect(find.text('正在思考…'), findsOneWidget);
    expect(find.text('这是模型的思考内容'), findsOneWidget);

    await _pump(tester, m, live: false);
    expect(find.text('思考过程'), findsOneWidget);
    expect(find.text('这是模型的思考内容'), findsNothing);
  });

  testWidgets('tool panel shows timeline entries when live', (tester) async {
    final m = Msg(role: 'assistant', content: '答');
    m.tools.addAll([
      {'name': 'kb_query', 'preview': '命中 3 条', 'elapsed_ms': 120},
      {'name': 'chart', 'preview': '已生成图表。', 'elapsed_ms': 8},
    ]);
    await _pump(tester, m, live: true);
    expect(find.text('kb_query'), findsOneWidget);
    expect(find.text('chart'), findsOneWidget);
    expect(find.text('120ms'), findsOneWidget);
  });
}
