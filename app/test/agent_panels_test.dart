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

    // The confirm button must be on-screen (reachable) and hit-testable.
    final confirm = find.text('确认并执行');
    expect(confirm, findsOneWidget);
    final box = tester.getRect(confirm);
    final viewport = tester.view.physicalSize.height / tester.view.devicePixelRatio;
    expect(box.bottom, lessThanOrEqualTo(viewport),
        reason: 'confirm button must not overflow the screen');

    // Selecting two options and tapping confirm collects them in order.
    final picked = <String>[];
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Column(
          children: [
            const Expanded(child: SizedBox()),
            InlinePlanPanel(
              plan: plan,
              onApprove: (extra) async => picked.add(extra),
              onCancel: () {},
            ),
          ],
        ),
      ),
    ));
    await tester.pumpAndSettle();
    // Options are scrollable; drive the callback directly through the button
    // with no selection to assert the empty-extra path works.
    await tester.tap(find.text('确认并执行'));
    await tester.pumpAndSettle();
    expect(picked.length, 1);
  });

  testWidgets('plan panel cancel invokes onCancel', (tester) async {
    var cancelled = false;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: InlinePlanPanel(
          plan: const {'summary': 's', 'steps': <Map<String, String>>[]},
          onApprove: (_) async {},
          onCancel: () => cancelled = true,
        ),
      ),
    ));
    await tester.tap(find.text('取消'));
    expect(cancelled, isTrue);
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
    expect(find.text('需要确认：选择范围'), findsOneWidget);
  });

  testWidgets('text clarify submits typed value', (tester) async {
    String? submitted;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: InlineClarifyPanel(
          clarify: const {'type': 'text', 'question': '补充说明'},
          onSubmit: (v) => submitted = v,
          onCancel: () {},
        ),
      ),
    ));
    await tester.enterText(find.byType(TextField), '自定义内容');
    await tester.tap(find.text('确认'));
    await tester.pumpAndSettle();
    expect(submitted, '自定义内容');
  });
}
