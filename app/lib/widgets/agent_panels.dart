import 'package:flutter/material.dart';

/// Inline plan confirmation panel shown above the input, full width.
class InlinePlanPanel extends StatefulWidget {
  const InlinePlanPanel({
    super.key,
    required this.plan,
    required this.onApprove,
    required this.onCancel,
  });
  final Map<String, dynamic> plan;
  final Future<void> Function(String extra) onApprove;
  final VoidCallback onCancel;

  @override
  State<InlinePlanPanel> createState() => _InlinePlanPanelState();
}

class _InlinePlanPanelState extends State<InlinePlanPanel> {
  final _text = TextEditingController();
  String? _single;
  final Set<String> _multi = {};
  bool _expanded = true;

  Map<String, dynamic>? get _clarify =>
      (widget.plan['clarify'] as Map?)?.cast<String, dynamic>();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  String _extra() {
    final cl = _clarify;
    final type = cl?['type'] as String? ?? 'text';
    if (type == 'single') return _single ?? _text.text.trim();
    if (type == 'multiple') {
      final parts = [..._multi];
      if (_text.text.trim().isNotEmpty) parts.add(_text.text.trim());
      return parts.join('\u3001');
    }
    return _text.text.trim();
  }

  @override
  Widget build(BuildContext context) {
    final pl = widget.plan;
    final needs = pl['needs_input'] == true;
    final cl = _clarify;
    final steps = (pl['steps'] as List?) ?? [];
    final opts = (cl?['options'] as List?)?.cast<String>() ?? [];
    final primary = Theme.of(context).colorScheme.primary;

    Widget input = const SizedBox.shrink();
    if (needs) {
      if (cl != null &&
          (cl['type'] == 'single' || cl['type'] == 'multiple') &&
          opts.isNotEmpty) {
        final isSingle = cl['type'] == 'single';
        input = Wrap(
          spacing: 8,
          runSpacing: 8,
          children: opts.map((o) {
            final selected = isSingle ? _single == o : _multi.contains(o);
            return ChoiceChip(
              label: Text(o),
              selected: selected,
              onSelected: (_) => setState(() {
                if (isSingle) {
                  _single = o;
                } else {
                  if (_multi.contains(o)) {
                    _multi.remove(o);
                  } else {
                    _multi.add(o);
                  }
                }
              }),
            );
          }).toList(),
        );
      } else if (cl != null && cl['type'] == 'confirm') {
        input = const Text('\u8bf7\u786e\u8ba4\u662f\u5426\u6309\u6b64\u8ba1\u5212\u6267\u884c',
            style: TextStyle(fontSize: 12.5, color: Color(0xFF92400E)));
      } else {
        input = TextField(
          controller: _text,
          minLines: 1,
          maxLines: 2,
          style: const TextStyle(fontSize: 13),
          decoration: InputDecoration(
            hintText: (cl?['placeholder'] as String?) ?? '\u8865\u5145\u6761\u4ef6',
            isDense: true,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
          ),
        );
      }
    }

    // The panel can carry many steps and option chips; cap its height and
    // scroll the body so the confirm button is always reachable (it used to
    // be pushed off-screen, leaving no way to approve the plan).
    final maxH = MediaQuery.sizeOf(context).height * 0.46;

    return Container(
      width: double.infinity,
      constraints: BoxConstraints(maxHeight: maxH),
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 10),
      decoration: const BoxDecoration(
        color: Color(0xFFEFF6FF),
        border: Border(top: BorderSide(color: Color(0xFFBFDBFE))),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.account_tree_outlined,
                  size: 16, color: Color(0xFF1D4ED8)),
              const SizedBox(width: 6),
              const Expanded(
                child: Text('执行计划',
                    style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.bold,
                        color: Color(0xFF1D4ED8))),
              ),
              TextButton(
                style: TextButton.styleFrom(
                    minimumSize: const Size(0, 28),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    visualDensity: VisualDensity.compact),
                onPressed: () => setState(() => _expanded = !_expanded),
                child: Text(_expanded ? '收起' : '展开',
                    style: const TextStyle(fontSize: 12)),
              ),
              TextButton(
                style: TextButton.styleFrom(
                    minimumSize: const Size(0, 28),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    visualDensity: VisualDensity.compact),
                onPressed: widget.onCancel,
                child: const Text('取消', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
          if (_expanded) ...[
            Flexible(
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if ((pl['summary'] as String?)?.isNotEmpty == true)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Text(pl['summary'] as String,
                            style: const TextStyle(
                                fontSize: 12.5, color: Color(0xFF334155))),
                      ),
                    ...steps.asMap().entries.map((e) {
                      final st = (e.value as Map).cast<String, dynamic>();
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 2),
                        child: Text('${e.key + 1}. ${st['step']}',
                            style: const TextStyle(
                                fontSize: 12.5, color: Color(0xFF374151))),
                      );
                    }),
                    if (needs) ...[
                      const SizedBox(height: 8),
                      Text((pl['question'] as String?) ?? '请补充条件',
                          style: const TextStyle(
                              fontSize: 12.5, color: Color(0xFF92400E))),
                      const SizedBox(height: 6),
                      input,
                    ],
                    const SizedBox(height: 4),
                  ],
                ),
              ),
            ),
            // Pinned action row, always visible regardless of content height.
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                style: FilledButton.styleFrom(
                    backgroundColor: primary,
                    minimumSize: const Size(0, 40)),
                onPressed: () => widget.onApprove(_extra()),
                child: Text(needs ? '确认并执行' : '开始执行'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

/// Inline clarification panel shown above the input, full width.
class InlineClarifyPanel extends StatefulWidget {
  const InlineClarifyPanel({
    super.key,
    required this.clarify,
    required this.onSubmit,
    required this.onCancel,
  });
  final Map<String, dynamic> clarify;
  final ValueChanged<String> onSubmit;
  final VoidCallback onCancel;

  @override
  State<InlineClarifyPanel> createState() => _InlineClarifyPanelState();
}

class _InlineClarifyPanelState extends State<InlineClarifyPanel> {
  final _text = TextEditingController();
  String? _single;
  final Set<String> _multi = {};

  String get _type {
    final t = widget.clarify['type'] as String?;
    if (t != null && t.isNotEmpty) return t;
    final opts = widget.clarify['options'] as List?;
    return (opts != null && opts.isNotEmpty) ? 'single' : 'text';
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  String _collect() {
    switch (_type) {
      case 'single':
        return _single ?? _text.text.trim();
      case 'multiple':
        final parts = [..._multi];
        if (_text.text.trim().isNotEmpty) {
          parts.add(_text.text.trim());
        }
        return parts.join('\u3001');
      case 'confirm':
        return '';
      default:
        return _text.text.trim();
    }
  }

  @override
  Widget build(BuildContext context) {
    final opts = (widget.clarify['options'] as List?)?.cast<String>() ?? [];
    final q = widget.clarify['question'] as String? ?? '';
    final type = _type;

    Widget input;
    switch (type) {
      case 'single':
      case 'multiple':
        final isSingle = type == 'single';
        input = Wrap(
          spacing: 8,
          runSpacing: 8,
          children: opts.map((o) {
            final selected = isSingle ? _single == o : _multi.contains(o);
            return ChoiceChip(
              label: Text(o),
              selected: selected,
              onSelected: (_) => setState(() {
                if (isSingle) {
                  _single = o;
                } else {
                  if (_multi.contains(o)) {
                    _multi.remove(o);
                  } else {
                    _multi.add(o);
                  }
                }
              }),
            );
          }).toList(),
        );
        break;
      case 'confirm':
        input = Row(
          children: (opts.isEmpty ? ['\u662f', '\u5426'] : opts)
              .map((o) => Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: OutlinedButton(
                      onPressed: () => widget.onSubmit(o),
                      child: Text(o),
                    ),
                  ))
              .toList(),
        );
        break;
      default:
        input = TextField(
          controller: _text,
          minLines: 1,
          maxLines: 2,
          style: const TextStyle(fontSize: 13),
          decoration: InputDecoration(
            hintText: widget.clarify['placeholder'] as String? ?? '\u8bf7\u8f93\u5165',
            isDense: true,
            border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
          ),
          onSubmitted: (v) => widget.onSubmit(v.trim()),
        );
    }

    final showConfirmBtn = type == 'text';
    final maxH = MediaQuery.sizeOf(context).height * 0.4;
    return Container(
      width: double.infinity,
      constraints: BoxConstraints(maxHeight: maxH),
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 10),
      decoration: const BoxDecoration(
        color: Color(0xFFFFFBEB),
        border: Border(top: BorderSide(color: Color(0xFFFDE68A))),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.help_outline, size: 16, color: Color(0xFF92400E)),
              const SizedBox(width: 6),
              Expanded(
                child: Text('需要确认：$q',
                    style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF92400E))),
              ),
              TextButton(
                style: TextButton.styleFrom(
                    minimumSize: const Size(0, 28),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    visualDensity: VisualDensity.compact),
                onPressed: widget.onCancel,
                child: const Text('取消', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Flexible(child: SingleChildScrollView(child: input)),
          if (showConfirmBtn) ...[
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                style: FilledButton.styleFrom(minimumSize: const Size(0, 40)),
                onPressed: () => widget.onSubmit(_collect()),
                child: const Text('确认'),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
