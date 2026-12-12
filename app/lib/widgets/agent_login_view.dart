import 'package:flutter/material.dart';

class LoginView extends StatefulWidget {
  const LoginView({super.key, required this.onLogin, this.error});
  final Future<void> Function(String, String) onLogin;
  final String? error;

  @override
  State<LoginView> createState() => _LoginViewState();
}

class _LoginViewState extends State<LoginView> {
  final _u = TextEditingController();
  final _p = TextEditingController();
  bool _busy = false;

  @override
  void dispose() {
    _u.dispose();
    _p.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('智能助手 · 登录')),
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Icon(Icons.psychology, size: 56),
              const SizedBox(height: 12),
              TextField(
                controller: _u,
                decoration: const InputDecoration(
                    labelText: '用户名', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _p,
                obscureText: true,
                decoration: const InputDecoration(
                    labelText: '密码', border: OutlineInputBorder()),
                onSubmitted: (_) => _submit(),
              ),
              if (widget.error != null) ...[
                const SizedBox(height: 10),
                Text(widget.error!,
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error)),
              ],
              const SizedBox(height: 18),
              FilledButton(
                onPressed: _busy ? null : _submit,
                child: _busy
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Text('登录'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _submit() async {
    if (_busy) return;
    setState(() => _busy = true);
    await widget.onLogin(_u.text.trim(), _p.text);
    if (mounted) setState(() => _busy = false);
  }
}
