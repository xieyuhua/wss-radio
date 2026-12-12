import 'package:flutter/material.dart';

import '../services/agent_service.dart';

class ModelConfigDialog extends StatefulWidget {
  const ModelConfigDialog({super.key, required this.svc, required this.initial});
  final AgentService svc;
  final Map<String, dynamic> initial;

  @override
  State<ModelConfigDialog> createState() => _ModelConfigDialogState();
}

class _ModelConfigDialogState extends State<ModelConfigDialog> {
  late final TextEditingController _base =
      TextEditingController(text: '${widget.initial['base_url'] ?? ''}');
  late final TextEditingController _model =
      TextEditingController(text: '${widget.initial['model'] ?? ''}');
  late final TextEditingController _key =
      TextEditingController(text: '${widget.initial['api_key'] ?? ''}');
  late final TextEditingController _ebase =
      TextEditingController(text: '${widget.initial['embed_base_url'] ?? ''}');
  late final TextEditingController _emodel =
      TextEditingController(text: '${widget.initial['embed_model'] ?? ''}');
  late final TextEditingController _ekey =
      TextEditingController(text: '${widget.initial['embed_api_key'] ?? ''}');
  late final TextEditingController _edim =
      TextEditingController(text: '${widget.initial['embed_dim'] ?? 1024}');
  late final TextEditingController _abase =
      TextEditingController(text: '${widget.initial['asr_base_url'] ?? ''}');
  late final TextEditingController _amodel =
      TextEditingController(text: '${widget.initial['asr_model'] ?? ''}');
  late final TextEditingController _akey =
      TextEditingController(text: '${widget.initial['asr_api_key'] ?? ''}');
  String _status = '';
  bool _busy = false;

  @override
  void dispose() {
    for (final c in [
      _base, _model, _key, _ebase, _emodel, _ekey, _edim, _abase, _amodel, _akey,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  Map<String, dynamic> _collect() => {
        'base_url': _base.text.trim(),
        'api_key': _key.text.trim(),
        'model': _model.text.trim(),
        'embed_base_url': _ebase.text.trim(),
        'embed_api_key': _ekey.text.trim(),
        'embed_model': _emodel.text.trim(),
        'embed_dim': int.tryParse(_edim.text.trim()) ?? 1024,
        'asr_base_url': _abase.text.trim(),
        'asr_model': _amodel.text.trim(),
        'asr_api_key': _akey.text.trim(),
      };

  Future<void> _save() async {
    setState(() {
      _busy = true;
      _status = '保存中…';
    });
    try {
      await widget.svc.saveLLM(_collect());
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) setState(() => _status = '失败: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _test() async {
    setState(() {
      _busy = true;
      _status = '测试中…';
    });
    try {
      final r = await widget.svc.testLLM(_collect());
      final chat =
          r['chat_ok'] == true ? '对话 OK' : '对话失败 ${r['chat_error'] ?? ''}';
      final embed = (r['embed_ok'] == true)
          ? ' · 向量 OK'
          : (r['embed_error'] != null ? ' · 向量失败 ${r['embed_error']}' : '');
      if (mounted) setState(() => _status = chat + embed);
    } catch (e) {
      if (mounted) setState(() => _status = '失败: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _field(TextEditingController c, String label, {bool secret = false}) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: TextField(
          controller: c,
          obscureText: secret,
          decoration: InputDecoration(
              labelText: label,
              isDense: true,
              border: const OutlineInputBorder()),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('模型配置'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              _field(_base, '对话 Base URL'),
              _field(_model, '对话模型名'),
              _field(_key, '对话 API Key（掩码则保持不变）', secret: true),
              _field(_ebase, 'Embedding Base URL'),
              _field(_emodel, 'Embedding 模型名'),
              _field(_ekey, 'Embedding API Key', secret: true),
              _field(_edim, '向量维度'),
              const Divider(height: 20),
              Align(
                alignment: Alignment.centerLeft,
                child: Text('语音识别（实时转文字）',
                    style: TextStyle(
                        fontSize: 12, color: Colors.grey.shade700,
                        fontWeight: FontWeight.w600)),
              ),
              const SizedBox(height: 8),
              _field(_abase, 'ASR Base URL（如 http://host:8089/v1）'),
              _field(_amodel, 'ASR 模型名（如 whisper-small）'),
              _field(_akey, 'ASR API Key（留空复用对话 Key）', secret: true),
              if (_status.isNotEmpty)
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(_status,
                      style: const TextStyle(
                          fontSize: 12, color: Colors.blueGrey)),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
            onPressed: _busy ? null : () => Navigator.pop(context, false),
            child: const Text('取消')),
        TextButton(onPressed: _busy ? null : _test, child: const Text('测试')),
        FilledButton(onPressed: _busy ? null : _save, child: const Text('保存')),
      ],
    );
  }
}

/// Compact model dropdown in the app bar; switches the chat model profile.
class ModelSelector extends StatelessWidget {
  const ModelSelector({
    super.key,
    required this.models,
    required this.value,
    required this.onChanged,
  });
  final List<Map<String, dynamic>> models;
  final int value;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    if (models.length <= 1) {
      return IconButton(
        tooltip: '模型',
        icon: const Icon(Icons.memory, size: 20),
        onPressed: () => _showPicker(context),
      );
    }
    return PopupMenuButton<int>(
      tooltip: '切换模型',
      icon: const Icon(Icons.memory, size: 20),
      onSelected: onChanged,
      itemBuilder: (_) => models
          .map((m) => PopupMenuItem<int>(
                value: (m['id'] as num).toInt(),
                child: Row(
                  children: [
                    if ((m['id'] as num).toInt() == value)
                      const Icon(Icons.check, size: 16)
                    else
                      const SizedBox(width: 16),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text('${m['name']}',
                          maxLines: 1, overflow: TextOverflow.ellipsis),
                    ),
                  ],
                ),
              ))
          .toList(),
    );
  }

  void _showPicker(BuildContext context) {
    showModalBottomSheet(
      context: context,
      builder: (ctx) => ListView(
        shrinkWrap: true,
        children: [
          const ListTile(title: Text('选择模型'), dense: true),
          ...models.map((m) => ListTile(
                title: Text('${m['name']}'),
                subtitle: Text('${m['model'] ?? ''}', style: const TextStyle(fontSize: 12)),
                trailing: (m['id'] as num).toInt() == value
                    ? const Icon(Icons.check, size: 18)
                    : null,
                onTap: () {
                  Navigator.pop(ctx);
                  onChanged((m['id'] as num).toInt());
                },
              )),
        ],
      ),
    );
  }
}
