import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/push_service.dart';
import 'agent_page.dart';
import 'messages_page.dart';
import 'recordings_page.dart';
import 'settings_page.dart';

/// Lets any descendant switch the bottom tab (e.g. a push targeting 我的录音).
class HomeTabController extends InheritedWidget {
  const HomeTabController({super.key, required this.selectTab, required super.child});

  final void Function(int index) selectTab;

  static HomeTabController? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<HomeTabController>();

  @override
  bool updateShouldNotify(HomeTabController oldWidget) => false;
}

/// Bottom-navigation shell: Recordings / Messages / Settings.
class HomePage extends StatefulWidget {
  const HomePage({super.key});

  static const recordingsTab = 0;
  static const messagesTab = 1;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  int _index = 0;

  void _selectTab(int index) {
    if (index < 0 || index > 3) return;
    setState(() => _index = index);
  }

  @override
  Widget build(BuildContext context) {
    const pages = [
      RecordingsPage(),
      AgentPage(),
      MessagesPage(),
      SettingsPage(),
    ];
    final unread = context.watch<PushService>().unreadCount;
    return HomeTabController(
      selectTab: _selectTab,
      child: Scaffold(
        body: IndexedStack(index: _index, children: pages),
        bottomNavigationBar: NavigationBar(
          selectedIndex: _index,
          onDestinationSelected: _selectTab,
          destinations: [
            const NavigationDestination(
                icon: Icon(Icons.mic_none), selectedIcon: Icon(Icons.mic), label: '录音'),
            const NavigationDestination(
                icon: Icon(Icons.psychology_outlined),
                selectedIcon: Icon(Icons.psychology),
                label: '助手'),
            NavigationDestination(
              icon: Badge(
                isLabelVisible: unread > 0,
                label: Text(unread > 99 ? '99+' : '$unread'),
                child: const Icon(Icons.notifications_none),
              ),
              selectedIcon: Badge(
                isLabelVisible: unread > 0,
                label: Text(unread > 99 ? '99+' : '$unread'),
                child: const Icon(Icons.notifications),
              ),
              label: '消息',
            ),
            const NavigationDestination(
                icon: Icon(Icons.settings_outlined),
                selectedIcon: Icon(Icons.settings),
                label: '设置'),
          ],
        ),
      ),
    );
  }
}
