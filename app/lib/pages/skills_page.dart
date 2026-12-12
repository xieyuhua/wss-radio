import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/agent_service.dart';

/// 技能列表：展示可用技能（注入系统提示的业务规则），管理员可新建/编辑。
class SkillsPage extends StatefulWidget {
  const SkillsPage({super.key});

  @override
  State<SkillsPage> createState() => _SkillsPageState();
}

class _SkillsPageState extends State<SkillsPage> {
  List<Map<String, dynamic>> _items = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final items = await context.read<AgentService>().skills();
      if (mounted) setState(() => _items = items);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _edit([Map<String, dynamic>? existing]) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _SkillEditor(existing: existing),
    );
    if (saved == true) _load();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('技能'),
        actions: [
          IconButton(
            tooltip: '新建技能',
            icon: const Icon(Icons.add),
            onPressed: () => _edit(),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('加载失败: $_error',
                          textAlign: TextAlign.center,
                          style: const TextStyle(fontSize: 12)),
                      const SizedBox(height: 12),
                      FilledButton(onPressed: _load, child: const Text('重试')),
                    ],
                  ),
                )
              : RefreshIndicator(
                  onRefresh: _load,
                  child: _items.isEmpty
                      ? ListView(children: const [
                          SizedBox(height: 140),
                          Icon(Icons.auto_fix_high, size: 56, color: Colors.grey),
                          SizedBox(height: 12),
                          Center(child: Text('暂无技能，点右上角新建')),
                        ])
                      : ListView.separated(
                          padding: const EdgeInsets.all(12),
                          itemCount: _items.length,
                          separatorBuilder: (_, __) => const SizedBox(height: 8),
                          itemBuilder: (context, i) {
                            final s = _items[i];
                            return Card(
                              child: ListTile(
                                leading: CircleAvatar(
                                  backgroundColor:
                                      Theme.of(context).colorScheme.primaryContainer,
                                  child: Text(
                                    (s['name'] as String? ?? '?').characters.first,
                                    style: const TextStyle(fontWeight: FontWeight.bold),
                                  ),
                                ),
                                title: Text(s['name'] ?? ''),
                                subtitle: Text(
                                  (s['description'] as String?)?.isNotEmpty == true
                                      ? s['description']
                                      : (s['body'] as String? ?? ''),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(fontSize: 12),
                                ),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (s['enabled'] == false)
                                      const Chip(
                                          label: Text('停用', style: TextStyle(fontSize: 10))),
                                    IconButton(
                                      icon: const Icon(Icons.edit_outlined, size: 18),
                                      onPressed: () => _edit(s),
                                    ),
                                    IconButton(
                                      icon: const Icon(Icons.delete_outline, size: 18),
                                      onPressed: () async {
                                        await context
                                            .read<AgentService>()
                                            .deleteSkill((s['id'] as num).toInt());
                                        _load();
                                      },
                                    ),
                                  ],
                                ),
                                onTap: () => _edit(s),
                              ),
                            );
                          },
                        ),
                ),
    );
  }
}

class _SkillEditor extends StatefulWidget {
  const _SkillEditor({this.existing});
  final Map<String, dynamic>? existing;

  @override
  State<_SkillEditor> createState() => _SkillEditorState();
}

class _SkillEditorState extends State<_SkillEditor> {
  late final _key = TextEditingController(text: '${widget.existing?['key'] ?? ''}');
  late final _name = TextEditingController(text: '${widget.existing?['name'] ?? ''}');
  late final _desc =
      TextEditingController(text: '${widget.existing?['description'] ?? ''}');
  late final _body = TextEditingController(text: '${widget.existing?['body'] ?? ''}');
  late bool _enabled = widget.existing?['enabled'] != false;
  bool _saving = false;
  String? _err;

  @override
  void dispose() {
    for (final c in [_key, _name, _desc, _body]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (_name.text.trim().isEmpty || _key.text.trim().isEmpty) {
      setState(() => _err = 'key 和名称不能为空');
      return;
    }
    setState(() {
      _saving = true;
      _err = null;
    });
    try {
      await context.read<AgentService>().saveSkill({
        'id': widget.existing?['id'] ?? 0,
        'key': _key.text.trim(),
        'name': _name.text.trim(),
        'description': _desc.text.trim(),
        'body': _body.text,
        'enabled': _enabled,
        'allowed_roles': widget.existing?['allowed_roles'] ?? '',
      });
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) setState(() => _err = '保存失败: $e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.existing == null ? '新建技能' : '编辑技能'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: _key,
                enabled: widget.existing == null,
                decoration: const InputDecoration(
                    labelText: 'key（唯一标识）', isDense: true, border: OutlineInputBorder()),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _name,
                decoration: const InputDecoration(
                    labelText: '名称', isDense: true, border: OutlineInputBorder()),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _desc,
                decoration: const InputDecoration(
                    labelText: '描述', isDense: true, border: OutlineInputBorder()),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _body,
                minLines: 5,
                maxLines: 12,
                decoration: const InputDecoration(
                    labelText: '技能说明（注入系统提示，例如业务口径/表名规则）',
                    alignLabelWithHint: true,
                    border: OutlineInputBorder()),
              ),
              SwitchListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: const Text('启用'),
                value: _enabled,
                onChanged: (v) => setState(() => _enabled = v),
              ),
              if (_err != null)
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(_err!,
                      style: TextStyle(
                          fontSize: 12, color: Theme.of(context).colorScheme.error)),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('取消')),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: Text(_saving ? '保存中…' : '保存'),
        ),
      ],
    );
  }
}
