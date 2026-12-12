import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../api/api_client.dart';
import '../services/keep_alive_service.dart';
import '../services/push_service.dart';
import '../services/session_store.dart';
import '../services/upgrade_service.dart';
import '../widgets/upgrade_dialog.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  bool _keepAlive = false;
  bool _batteryIgnored = false;
  bool _busy = false;
  bool _checking = false;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  Future<void> _refresh() async {
    final userEnabled = await KeepAliveService.isUserEnabled();
    final ignored = await KeepAliveService.isBatteryOptimizationIgnored();
    if (mounted) {
      setState(() {
        _keepAlive = userEnabled;
        _batteryIgnored = ignored;
      });
    }
  }

  Future<void> _toggleKeepAlive(bool value) async {
    setState(() => _busy = true);
    try {
      if (value) {
        final ok = await KeepAliveService.start();
        if (!ok && mounted) {
          _snack('启动保活失败，请检查通知权限');
        }
        await KeepAliveService.setUserEnabled(ok);
      } else {
        await KeepAliveService.setUserEnabled(false);
        await KeepAliveService.stop();
      }
      await _refresh();
    } catch (e) {
      if (mounted) _snack('操作失败: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Manual update check triggered from Settings.
  Future<void> _checkUpdate() async {
    setState(() => _checking = true);
    try {
      final session = context.read<SessionStore>();
      final api = context.read<ApiClient>();
      final result = await UpgradeService(api.dio).check(session.baseUrl);
      if (!mounted) return;
      if (result == null) {
        _snack('检查失败，请检查网络或服务器地址');
      } else if (!result.hasUpdate) {
        _snack('已是最新版本 ${result.currentVersion}');
      } else {
        await showUpgradeDialog(context, result);
      }
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  void _snack(String msg) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  Widget build(BuildContext context) {
    final session = context.watch<SessionStore>();
    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: ListView(
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(20, 20, 20, 8),
            child: Text('后台保活', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
          SwitchListTile(
            title: const Text('常驻后台'),
            subtitle: const Text('开启前台服务，锁屏或切到后台时保持录音上传与推送连接'),
            value: _keepAlive,
            onChanged: _busy ? null : _toggleKeepAlive,
          ),
          ListTile(
            leading: const Icon(Icons.battery_saver_outlined),
            title: const Text('忽略电池优化'),
            subtitle: Text(_batteryIgnored ? '已允许后台运行' : '未允许，系统可能限制后台活动'),
            trailing: _batteryIgnored ? null : const Icon(Icons.chevron_right),
            onTap: _batteryIgnored
                ? null
                : () async {
                    await KeepAliveService.openBatterySettings();
                    await Future.delayed(const Duration(seconds: 1));
                    await _refresh();
                  },
          ),
          ListTile(
            leading: const Icon(Icons.app_settings_alt_outlined),
            title: const Text('应用详情（自启动 / 后台运行）'),
            subtitle: const Text('打开本应用的系统设置页，开启「自启动」「后台运行」即可常驻'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => KeepAliveService.openAutoStartSettings(),
          ),
          const Divider(),
          const Padding(
            padding: EdgeInsets.fromLTRB(20, 20, 20, 8),
            child: Text('消息推送', style: TextStyle(fontWeight: FontWeight.bold)),
          ),
          Consumer<PushService>(
            builder: (context, push, _) => ListTile(
              leading: Icon(
                push.connected ? Icons.cloud_done : Icons.cloud_off,
                color: push.connected ? Colors.green : Colors.orange,
              ),
              title: Text(push.connected ? '推送已连接' : '推送未连接'),
              subtitle: Text(
                push.connected
                    ? '${push.brokerHost}:1883'
                    : (push.lastError ?? '正在连接…'),
                style: const TextStyle(fontSize: 12),
              ),
            ),
          ),
          ListTile(
            leading: const Icon(Icons.notification_add_outlined),
            title: const Text('发送测试通知'),
            subtitle: const Text('确认通知权限和通知渠道是否正常'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () async {
              await context.read<PushService>().showTestNotification();
              if (mounted) _snack('已发送测试通知，请查看通知栏');
            },
          ),
          ListTile(
            leading: const Icon(Icons.notifications_active_outlined),
            title: const Text('通知设置'),
            subtitle: const Text('若没有声音，检查系统里「云录音」的通知是否被静音'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => context.read<PushService>().openNotificationSettings(),
          ),
          ListTile(
            leading: const Icon(Icons.system_update_outlined),
            title: const Text('检查更新'),
            subtitle: const Text('检测是否有新版本并查看更新内容'),
            trailing: _checking ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.chevron_right),
            onTap: _checking ? null : _checkUpdate,
          ),
          const Divider(),
          const Padding(
            padding: EdgeInsets.fromLTRB(20, 12, 20, 6),
            child: Text(
              '提示：Android 系统为省电会清理后台进程。开启「常驻后台」后，'
              '部分国产 ROM（MIUI/EMUI/ColorOS）仍可能限制，需同时允许自启动并关闭电池优化。',
              style: TextStyle(fontSize: 12, color: Colors.grey),
            ),
          ),
          const SizedBox(height: 20),
          const Divider(),
          ListTile(
            leading: const Icon(Icons.person_outline),
            title: const Text('当前账号'),
            subtitle: Text(session.user?.email ?? '-'),
          ),
          ListTile(
            leading: const Icon(Icons.dns_outlined),
            title: const Text('服务器'),
            subtitle: Text(session.baseUrl),
          ),
          ListTile(
            leading: Icon(Icons.logout, color: Theme.of(context).colorScheme.error),
            title: Text('退出登录', style: TextStyle(color: Theme.of(context).colorScheme.error)),
            onTap: () => context.read<SessionStore>().logout(),
          ),
        ],
      ),
    );
  }
}
