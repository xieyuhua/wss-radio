import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wss_radio/widgets/agent_panels.dart';

Map<String, dynamic> _plan() => {
      'summary': '综合报告',
      'needs_input': true,
      'steps': [
        {'step': '统计'},
        {'step': '出图'},
      ],
      'questions': [
        {
          'question': '时间范围？',
          'type': 'single',
          'options': ['最近 7 天', '最近 30 天'],
        },
        {
          'question': '订单表关联字段？',
          'type': 'text',
          'placeholder': '如 order_id',
        },
        {
          'question': '是否只读？',
          'type': 'confirm',
        },
      ],
    };

Future<String?> _pump(WidgetTester tester) async {
  String? submitted;
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: Column(
        children: [
          const Expanded(child: SizedBox()),
          InlinePlanPanel(
            plan: _plan(),
            onApprove: (extra) async => submitted = extra,
            onCancel: () {},
          ),
        ],
      ),
    ),
  ));
  await tester.pumpAndSettle();
  return submitted;
}

void main() {
  testWidgets('shows one question at a time with progress', (tester) async {
    await _pump(tester);
    // First question only; later questions are not on screen.
    expect(find.text('时间范围？'), findsOneWidget);
    expect(find.text('订单表关联字段？'), findsNothing);
    expect(find.textContaining('1/3'), findsOneWidget);
    expect(find.text('下一题'), findsOneWidget);
    expect(find.text('上一题'), findsNothing);
  });

  testWidgets('answers flow through next/prev and submit together',
      (tester) async {
    String? submitted;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(
          children: [
            const Expanded(child: SizedBox()),
            InlinePlanPanel(
              plan: _plan(),
              onApprove: (extra) async => submitted = extra,
              onCancel: () {},
            ),
          ],
        ),
      ),
    ));
    await tester.pumpAndSettle();

    // Q1: pick 最近 30 天, go next.
    await tester.tap(find.text('最近 30 天'));
    await tester.pump();
    await tester.tap(find.text('下一题'));
    await tester.pumpAndSettle();

    // Q2 visible; Q1 hidden.
    expect(find.text('订单表关联字段？'), findsOneWidget);
    expect(find.text('时间范围？'), findsNothing);
    expect(find.textContaining('2/3'), findsOneWidget);
    expect(find.text('上一题'), findsOneWidget);

    // Going back restores the Q1 selection.
    await tester.tap(find.text('上一题'));
    await tester.pumpAndSettle();
    expect(find.text('时间范围？'), findsOneWidget);

    // Forward again and type the Q2 answer.
    await tester.tap(find.text('下一题'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'order_id');
    await tester.tap(find.text('下一题'));
    await tester.pumpAndSettle();

    // Q3 (confirm) is last; the button becomes 完成并执行.
    expect(find.text('是否只读？'), findsOneWidget);
    expect(find.text('完成并执行'), findsOneWidget);
    await tester.tap(find.text('是'));
    await tester.pump();
    await tester.tap(find.text('完成并执行'));
    await tester.pumpAndSettle();

    expect(submitted, isNotNull);
    expect(submitted, contains('时间范围？：最近 30 天'));
    expect(submitted, contains('订单表关联字段？：order_id'));
    expect(submitted, contains('是否只读？：是'));
  });

  testWidgets('single legacy clarify keeps the one-screen confirm',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(
          children: [
            const Expanded(child: SizedBox()),
            InlinePlanPanel(
              plan: const {
                'summary': 's',
                'needs_input': true,
                'steps': <Map<String, String>>[],
                'clarify': {
                  'question': '口径？',
                  'type': 'single',
                  'options': ['A', 'B'],
                },
              },
              onApprove: (_) async {},
              onCancel: () {},
            ),
          ],
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('口径？'), findsOneWidget);
    expect(find.text('确认并执行'), findsOneWidget);
    expect(find.text('下一题'), findsNothing);
  });
}
