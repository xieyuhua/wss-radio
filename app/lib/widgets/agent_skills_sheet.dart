import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../services/agent_service.dart';

/// Yuanbao-style skills sheet: cards with icon, name and description.
/// Tapping a skill seeds the composer with a request that names it; the
/// server also injects enabled skill bodies into the system prompt.
class SkillsSheet extends StatefulWidget {
  const SkillsSheet({
    super.key,
    required this.onPickSkill,
    required this.onManage,
  });

  final ValueChanged<String> onPickSkill;
  final VoidCallback onManage;

  @override
  State<SkillsSheet> createState() => _SkillsSheetState();
}

class _SkillsSheetState extends State<SkillsSheet> {
  List<Map<String, dynamic>> _items = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    try {
      final items = await context.read<AgentService>().skills();
      if (mounted) setState(() => _items = items);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final primary = Theme.of(context).colorScheme.primary;

    return SafeArea(
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.62,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 8, 6),
              child: Row(
                children: [
                  const Expanded(
                    child: Text('选择技能',
                        style: TextStyle(
                            fontSize: 15, fontWeight: FontWeight.w700)),
                  ),
                  TextButton.icon(
                    onPressed: widget.onManage,
                    icon: const Icon(Icons.settings_outlined, size: 16),
                    label: const Text('管理', style: TextStyle(fontSize: 12.5)),
                  ),
                ],
              ),
            ),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : _error != null
                      ? Center(
                          child: Text('加载失败: $_error',
                              style: const TextStyle(fontSize: 12)))
                      : _items.isEmpty
                          ? Center(
                              child: Text('暂无技能，可在「管理」中新建',
                                  style: TextStyle(
                                      fontSize: 12.5,
                                      color: Colors.grey.shade600)))
                          : ListView(
                              padding:
                                  const EdgeInsets.fromLTRB(16, 0, 16, 16),
                              children: [
                                ..._items.map((s) => _skillCard(s, primary)),
                              ],
                            ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _skillCard(Map<String, dynamic> s, Color primary) {
    final name = (s['name'] as String?)?.trim().isNotEmpty == true
        ? s['name'] as String
        : (s['key'] as String? ?? '技能');
    final desc = (s['description'] as String?)?.trim().isNotEmpty == true
        ? s['description'] as String
        : (s['body'] as String? ?? '');
    final enabled = s['enabled'] != false;

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Material(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () => widget.onPickSkill(name),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: const Color(0xFFEDF0F5)),
            ),
            child: Row(
              children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    color: primary.withOpacity(0.10),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(Icons.auto_fix_high,
                      size: 17, color: primary),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: Text(name,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600)),
                          ),
                          if (!enabled) ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 5, vertical: 1),
                              decoration: BoxDecoration(
                                color: const Color(0xFFF1F5F9),
                                borderRadius: BorderRadius.circular(5),
                              ),
                              child: Text('停用',
                                  style: TextStyle(
                                      fontSize: 9.5,
                                      color: Colors.grey.shade600)),
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(desc,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                              fontSize: 11.5,
                              height: 1.35,
                              color: Colors.grey.shade600)),
                    ],
                  ),
                ),
                const Icon(Icons.chevron_right,
                    size: 18, color: Color(0xFFCBD5E1)),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
