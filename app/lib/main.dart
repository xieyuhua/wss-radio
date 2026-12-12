import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'package:dio/dio.dart';

import 'api/api_client.dart';
import 'pages/home_page.dart';
import 'services/agent_service.dart';
import 'pages/login_page.dart';
import 'pages/player_page.dart';
import 'services/keep_alive_service.dart';
import 'services/push_service.dart';
import 'services/recorder_service.dart';
import 'services/session_store.dart';
import 'services/upgrade_service.dart';
import 'widgets/upgrade_dialog.dart';

final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

/// Opens the player page for a recording referenced by a push.
Future<void> openPlayerById(String recordingId) async {
  final ctx = navigatorKey.currentContext;
  if (ctx == null || recordingId.isEmpty) return;
  final api = ctx.read<ApiClient>();
  try {
    final (rec, _) = await api.getRecording(recordingId);
    final url = await api.playbackUrl(recordingId);
    navigatorKey.currentState?.push(MaterialPageRoute(
      builder: (_) => PlayerPage(recording: rec, url: url),
    ));
  } catch (_) {}
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (defaultTargetPlatform == TargetPlatform.android) {
    await KeepAliveService.init();
  }
  runApp(const WssRadioApp());
}

class WssRadioApp extends StatelessWidget {
  const WssRadioApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        Provider<ApiClient>(create: (_) => ApiClient(baseUrl: 'http://10.0.2.2:8080')),
        ChangeNotifierProvider<SessionStore>(
          create: (ctx) => SessionStore(ctx.read<ApiClient>())..load(),
        ),
        ChangeNotifierProvider<RecorderService>(
          create: (ctx) => RecorderService(ctx.read<ApiClient>()),
        ),
        ChangeNotifierProvider<AgentService>(
          create: (_) => AgentService(Dio()),
        ),
        ChangeNotifierProvider<PushService>(
          create: (_) => PushService(
            onOpenTarget: (msg) {
              if (msg.targetScreen == 'player' && msg.targetId.isNotEmpty) {
                openPlayerById(msg.targetId);
              } else {
                // Bring the app to the messages tab by popping to root.
                navigatorKey.currentState?.popUntil((r) => r.isFirst);
              }
            },
          ),
        ),
      ],
      child: MaterialApp(
        title: '百宝阁',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF3B6EF5)),
          useMaterial3: true,
        ),
        navigatorKey: navigatorKey,
        home: const _Root(),
      ),
    );
  }
}

class _Root extends StatefulWidget {
  const _Root();

  @override
  State<_Root> createState() => _RootState();
}

class _RootState extends State<_Root> {
  String? _connectedFor;
  bool _upgradeChecked = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _maybeConnect();
      _checkUpgrade();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _maybeConnect();
  }

  /// Connects push only after login; MQTT host is the API host.
  void _maybeConnect() {
    final session = context.read<SessionStore>();
    if (!session.isLoggedIn || session.token == null) {
      if (_connectedFor != null) {
        context.read<PushService>().shutdown();
        _connectedFor = null;
      }
      return;
    }
    final key = '${session.baseUrl}|${session.user?.id}';
    if (_connectedFor == key) return;
    _connectedFor = key;

    final host = Uri.tryParse(session.baseUrl)?.host;
    if (host == null || host.isEmpty) return;

    final push = context.read<PushService>();
    push.init().then((_) {
      push.connect(host: host, userId: session.user?.id);
    });
  }

  /// Checks for an app update once per launch and prompts if a new build exists.
  Future<void> _checkUpgrade() async {
    if (_upgradeChecked) return;
    _upgradeChecked = true;
    final session = context.read<SessionStore>();
    final api = context.read<ApiClient>();
    try {
      final dio = api.dio;
      final result = await UpgradeService(dio).check(session.baseUrl);
      if (result != null && result.hasUpdate && mounted) {
        await showUpgradeDialog(context, result);
      }
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final session = context.watch<SessionStore>();
    if (session.isLoggedIn) {
      return const HomePage();
    }
    return const LoginPage();
  }
}
