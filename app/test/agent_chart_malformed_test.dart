import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wss_radio/widgets/agent_chart.dart';

Future<void> _pump(WidgetTester tester, Map<String, dynamic> spec) async {
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: ListView(children: [ChartView(spec: spec)]),
    ),
  ));
  await tester.pump();
}

void main() {
  testWidgets('series as list does not crash', (tester) async {
    await _pump(tester, {
      'type': 'bar',
      'title': 't',
      'labels': ['a', 'b'],
      'series': [
        {'name': 'x', 'data': [1, 2]},
      ],
    });
    expect(tester.takeException(), isNull);
  });

  testWidgets('labels longer than series', (tester) async {
    await _pump(tester, {
      'type': 'bar',
      'title': 't',
      'labels': ['a', 'b', 'c'],
      'series': {'x': [1]},
    });
    expect(tester.takeException(), isNull);
  });

  testWidgets('empty series values', (tester) async {
    await _pump(tester, {
      'type': 'pie',
      'title': 't',
      'labels': ['a'],
      'series': {'x': <num>[]},
    });
    expect(tester.takeException(), isNull);
  });

  testWidgets('non-numeric series', (tester) async {
    await _pump(tester, {
      'type': 'bar',
      'title': 't',
      'labels': ['a'],
      'series': {'x': ['1']},
    });
    expect(tester.takeException(), isNull);
  });

  testWidgets('zero labels with horizontal bar', (tester) async {
    await _pump(tester, {
      'type': 'horizontal_bar',
      'title': 't',
      'labels': <String>[],
      'series': {'x': <num>[]},
    });
    expect(tester.takeException(), isNull);
  });

  testWidgets('stacked with more labels than values', (tester) async {
    await _pump(tester, {
      'type': 'stacked_bar',
      'title': 't',
      'labels': ['a', 'b', 'c'],
      'series': {'x': [1, 2]},
    });
    expect(tester.takeException(), isNull);
  });
}
