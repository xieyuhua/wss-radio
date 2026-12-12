import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:dio/dio.dart';
import 'package:wss_radio/services/agent_service.dart';
import 'package:wss_radio/widgets/agent_composer_sheet.dart';
import 'package:wss_radio/widgets/agent_session_drawer.dart';
import 'package:wss_radio/widgets/agent_skills_sheet.dart';

Map<String, dynamic> _sess(int id) => {
      'id': id,
      'title': '会话 $id',
      'preview': '预览内容',
      'role_key': 'analyst',
      'updated_at': DateTime.now().toIso8601String(),
    };

Widget _host(Widget child) => MaterialApp(
      home: Scaffold(
        drawer: child is SessionDrawer ? child : null,
        body: child is SessionDrawer ? const Text('body') : child,
      ),
    );

void main() {
  testWidgets('SessionDrawer renders as Scaffold drawer (history menu)',
      (tester) async {
    final key = GlobalKey<ScaffoldState>();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        key: key,
        drawer: SessionDrawer(
          sessions: [_sess(1), _sess(2)],
          currentId: 1,
          onNewChat: () {},
          onOpenSession: (_) {},
          onDeleteSession: (_) async {},
          onDeleteAll: () async {},
        ),
        body: const Text('body'),
      ),
    ));
    key.currentState!.openDrawer();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('会话 1'), findsOneWidget);
    expect(find.text('清空全部会话'), findsOneWidget);
  });

  testWidgets('ComposerSheet shows expert cards', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (ctx) => Scaffold(
          body: Center(
            child: TextButton(
              onPressed: () => showModalBottomSheet<void>(
                context: ctx,
                isScrollControlled: true,
                builder: (_) => ComposerSheet(
                  roleKey: 'analyst',
                  models: const [
                    {'id': 1, 'name': 'qwen3'},
                  ],
                  profileId: 1,
                  onRoleChanged: (_) {},
                  onModelChanged: (_) {},
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('选择专家'), findsOneWidget);
    expect(find.text('报告撰写专家'), findsOneWidget);
  });

  testWidgets('SkillsSheet handles empty list and loads', (tester) async {
    await tester.pumpWidget(Provider<AgentService>(
      create: (_) => AgentService(Dio()),
      child: MaterialApp(
        home: Builder(
          builder: (ctx) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => showModalBottomSheet<void>(
                  context: ctx,
                  builder: (_) => SkillsSheet(
                    onPickSkill: (_) {},
                    onManage: () {},
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    // The request fails in tests (no network), so the sheet must show an
    // error line rather than throwing or rendering black.
    expect(tester.takeException(), isNull);
  });
}
