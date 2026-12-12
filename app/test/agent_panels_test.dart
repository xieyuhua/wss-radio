import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wss_radio/widgets/agent_panels.dart';

void main() {
  testWidgets('plan panel keeps confirm button visible with many options',
      (tester) async {
    final plan = {
      'summary': '出具综合报告',
      'needs_input': true,
      'question': '执行前需确认 3 项条件',
      'steps': [
        for (var i = 1; i <= 8; i++) {'step': '步骤 $i'},
      ],
      'clarify': {
        'type': 'multiple',
        'options': [for (var i = 1; i <= 10; i++) '选项 $i'],
      },
    };
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(
          children: [
            const Expanded(child: SizedBox()),
            InlinePlanPanel(
              plan: plan,
              onApprove: (_) async {},
              onCancel: () {},
            ),
          ],
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('确认并执行'), findsOneWidget);
  });

  testWidgets('clarify panel keeps confirm button visible', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(
          children: [
            const Expanded(child: SizedBox()),
            InlineClarifyPanel(
              clarify: {
                'type': 'multiple',
                'question': '选择范围',
                'options': [for (var i = 1; i <= 12; i++) '选项 $i'],
              },
              onSubmit: (_) {},
              onCancel: () {},
            ),
          ],
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
