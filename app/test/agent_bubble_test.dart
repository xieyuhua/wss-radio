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

  testWidgets('live process panel stays collapsed, shows 正在处理', (tester) async {
    final m = Msg(
        role: 'assistant', content: '答', reasoning: '这是模型的思考内容');
    m.tools.addAll([
      {'name': 'kb_query', 'preview': '命中 3 条', 'elapsed_ms': 120},
    ]);
    await _pump(tester, m, live: true);
    // Live: only the "正在处理…" indicator shows; details stay hidden.
    expect(find.text('正在处理…'), findsOneWidget);
    expect(find.text('这是模型的思考内容'), findsNothing);
    expect(find.text('kb_query'), findsNothing);

    // Finished: a single summary line replaces the indicator.
    await _pump(tester, m, live: false);
    expect(find.textContaining('思考与工具'), findsOneWidget);
    expect(find.text('这是模型的思考内容'), findsNothing);
    expect(find.text('kb_query'), findsNothing);
  });

  testWidgets('tapping while live expands the details', (tester) async {
    final m = Msg(
        role: 'assistant', content: '答', reasoning: '这是模型的思考内容');
    await _pump(tester, m, live: true);
    await tester.tap(find.text('正在处理…'));
    await tester.pump();
    expect(find.text('这是模型的思考内容'), findsOneWidget);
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

  testWidgets('plan is rendered inside the process block when expanded',
      (tester) async {
    final m = Msg(role: 'assistant', content: '答');
    m.plan = {
      'summary': '两步走',
      'steps': [
        {'step': '第一步'},
        {'step': '第二步'},
      ],
    };
    await _pump(tester, m, live: true);
    // Collapsed by default: steps are hidden.
    expect(find.textContaining('第一步'), findsNothing);

    // Expanding reveals the plan steps inside the same block.
    await tester.tap(find.text('正在处理…'));
    await tester.pump();
    expect(find.textContaining('第一步'), findsOneWidget);
    expect(find.textContaining('执行计划'), findsWidgets);

    // After completion the summary shows; the panel the user expanded stays
    // expanded (explicit choice wins over the default collapse).
    await _pump(tester, m, live: false);
    expect(find.textContaining('思考与工具'), findsOneWidget);
    expect(find.textContaining('第一步'), findsOneWidget);
  });
}
