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

  testWidgets('live reasoning+tools expand, then collapse into one summary',
      (tester) async {
    final m = Msg(
        role: 'assistant', content: '答', reasoning: '这是模型的思考内容');
    m.tools.addAll([
      {'name': 'kb_query', 'preview': '命中 3 条', 'elapsed_ms': 120},
    ]);
    await _pump(tester, m, live: true);
    // Live: the combined header shows a running state and body is open.
    expect(find.textContaining('正在'), findsWidgets);
    expect(find.text('这是模型的思考内容'), findsOneWidget);
    expect(find.text('kb_query'), findsOneWidget);

    // Finished: it collapses to a single summary line, body hidden.
    await _pump(tester, m, live: false);
    expect(find.textContaining('思考与工具'), findsOneWidget);
    expect(find.text('这是模型的思考内容'), findsNothing);
    expect(find.text('kb_query'), findsNothing);
  });

  testWidgets('finished tool-only turn shows a compact summary', (tester) async {
    final m = Msg(role: 'assistant', content: '答');
    m.tools.addAll([
      {'name': 'chart', 'preview': '已生成图表。', 'elapsed_ms': 8},
    ]);
    await _pump(tester, m, live: false);
    expect(find.textContaining('工具 1 次'), findsOneWidget);
    expect(find.text('chart'), findsNothing);
  });

  testWidgets('tapping the summary expands it manually', (tester) async {
    final m = Msg(role: 'assistant', content: '答', reasoning: '思考内容');
    await _pump(tester, m, live: false);
    expect(find.text('思考内容'), findsNothing);
    await tester.tap(find.textContaining('思考与工具'));
    await tester.pump();
    expect(find.text('思考内容'), findsOneWidget);
  });

  testWidgets('plan is rendered inside the process block', (tester) async {
    final m = Msg(role: 'assistant', content: '答');
    m.plan = {
      'summary': '两步走',
      'steps': [
        {'step': '第一步'},
        {'step': '第二步'},
      ],
    };
    await _pump(tester, m, live: true);
    // Live: plan steps are visible inside the expanded process block.
    expect(find.textContaining('第一步'), findsOneWidget);
    expect(find.textContaining('执行计划'), findsWidgets);

    // Finished: the whole block collapses, steps hidden.
    await _pump(tester, m, live: false);
    expect(find.textContaining('第一步'), findsNothing);
  });
}
