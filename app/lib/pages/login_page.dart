import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/session_store.dart';

class LoginPage extends StatefulWidget {
  const LoginPage({super.key});

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _registerMode = false;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final store = context.read<SessionStore>();
      if (_registerMode) {
        await store.register(_email.text.trim(), _password.text);
      } else {
        await store.login(_email.text.trim(), _password.text);
      }
    } catch (e) {
      setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 28),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Icon(Icons.mic_rounded, size: 64, color: Theme.of(context).colorScheme.primary),
                const SizedBox(height: 12),
                Text('云录音',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.bold)),
                const SizedBox(height: 4),
                Text('边录边传 · 云端回放',
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: Colors.grey)),
                const SizedBox(height: 32),
                TextField(
                  controller: _email,
                  keyboardType: TextInputType.emailAddress,
                  autocorrect: false,
                  decoration: const InputDecoration(labelText: '邮箱', border: OutlineInputBorder()),
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: _password,
                  obscureText: true,
                  decoration: const InputDecoration(labelText: '密码（至少 8 位）', border: OutlineInputBorder()),
                  onSubmitted: (_) => _busy ? null : _submit(),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
                ],
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: _busy ? null : _submit,
                  style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 15)),
                  child: _busy
                      ? const SizedBox(
                          width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                      : Text(_registerMode ? '注册' : '登录'),
                ),
                TextButton(
                  onPressed: _busy ? null : () => setState(() => _registerMode = !_registerMode),
                  child: Text(_registerMode ? '已有账号？去登录' : '没有账号？去注册'),
                ),
                const SizedBox(height: 8),
                _ServerConfigTile(
                  baseUrl: context.watch<SessionStore>().baseUrl,
                  onChanged: (v) => context.read<SessionStore>().setBaseUrl(v),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ServerConfigTile extends StatelessWidget {
  const _ServerConfigTile({required this.baseUrl, required this.onChanged});

  final String baseUrl;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    return TextButton.icon(
      icon: const Icon(Icons.settings_ethernet, size: 18),
      label: Text('服务器: $baseUrl', style: const TextStyle(fontSize: 12)),
      onPressed: () async {
        final controller = TextEditingController(text: baseUrl);
        final result = await showDialog<String>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('服务器地址'),
            content: TextField(
              controller: controller,
              decoration: const InputDecoration(hintText: 'http://192.168.1.10:8080'),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, controller.text),
                child: const Text('保存'),
              ),
            ],
          ),
        );
        if (result != null && result.trim().isNotEmpty) {
          onChanged(result.trim());
        }
      },
    );
  }
}
