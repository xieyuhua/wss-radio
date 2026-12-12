import 'package:flutter/material.dart';

/// Inline plan confirmation panel shown above the input, full width.
///
/// When the plan carries questions it switches to an exam-style flow: one
/// question at a time, with 上一题/下一题 navigation and a progress counter.
/// The final step collects all answers and submits them together.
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

  // Exam-style state.
  int _index = 0;
  final List<String> _answers = [];

  Map<String, dynamic>? get _clarify =>
      (widget.plan['clarify'] as Map?)?.cast<String, dynamic>();

  /// Normalized question list: `questions[]`, else the legacy single clarify.
  List<Map<String, dynamic>> get _questions {
    final raw = widget.plan['questions'];
    if (raw is List && raw.isNotEmpty) {
      return raw.map((e) => (e as Map).cast<String, dynamic>()).toList();
    }
    final cl = _clarify;
    if (cl != null) return [cl];
    return const [];
  }

  Map<String, dynamic> get _current => _questions[_index];

  @override
  void initState() {
    super.initState();
    _answers.addAll(List.filled(_questions.length, ''));
    _restoreCurrent();
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  /// Loads the saved answer for the current question into the editors.
  void _restoreCurrent() {
    if (_questions.isEmpty) return;
    final ans = _index < _answers.length ? _answers[_index] : '';
    final type = _current['type'] as String? ?? 'text';
    _single = null;
    _multi.clear();
    _text.clear();
    if (ans.isEmpty) {
      final opts = (_current['options'] as List?)?.cast<String>() ?? [];
      if (type == 'single' && opts.isNotEmpty) _single = opts.first;
      return;
    }
    if (type == 'single') {
      _single = ans;
    } else if (type == 'multiple') {
      _multi.addAll(ans.split('、').where((s) => s.isNotEmpty));
    } else {
      _text.text = ans;
    }
  }

  /// Collects the current question's answer into the buffer.
  void _saveCurrent() {
    final cl = _current;
    final type = cl['type'] as String? ?? 'text';
    String ans;
    if (type == 'single') {
      ans = _single ?? _text.text.trim();
    } else if (type == 'multiple') {
      final parts = [..._multi];
      if (_text.text.trim().isNotEmpty) parts.add(_text.text.trim());
      ans = parts.join('、');
    } else if (type == 'confirm') {
      ans = _single ?? '';
    } else {
      ans = _text.text.trim();
    }
    if (_index < _answers.length) _answers[_index] = ans;
  }

  bool get _isLast => _index >= _questions.length - 1;

  void _next() {
    _saveCurrent();
    if (_isLast) {
      _submitAll();
      return;
    }
    setState(() {
      _index++;
      _restoreCurrent();
    });
  }

  void _prev() {
    _saveCurrent();
    if (_index == 0) return;
    setState(() {
      _index--;
      _restoreCurrent();
    });
  }

  /// Joins all answers as "问题：答案" pairs for the model.
  void _submitAll() {
    final parts = <String>[];
    for (var i = 0; i < _questions.length; i++) {
      final q = (_questions[i]['question'] as String?) ?? '问题 ${i + 1}';
      final a = i < _answers.length ? _answers[i].trim() : '';
      if (a.isNotEmpty) parts.add('$q：$a');
    }
    widget.onApprove(parts.join('；'));
  }

  /// The single legacy input, used when there are no structured questions.
  Widget _legacyInput() {
    final cl = _clarify;
    final opts = (cl?['options'] as List?)?.cast<String>() ?? [];
    if (cl == null) {
      return TextField(
        controller: _text,
        minLines: 1,
        maxLines: 2,
        style: const TextStyle(fontSize: 13),
        decoration: InputDecoration(
          hintText: (widget.plan['question'] as String?) ?? '补充条件',
          isDense: true,
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
        ),
      );
    }
    if ((cl['type'] == 'single' || cl['type'] == 'multiple') && opts.isNotEmpty) {
      final isSingle = cl['type'] == 'single';
      return Wrap(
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
    }
    if (cl['type'] == 'confirm') {
      return const Text('请确认是否按此计划执行',
          style: TextStyle(fontSize: 12.5, color: Color(0xFF92400E)));
    }
    return TextField(
      controller: _text,
      minLines: 1,
      maxLines: 2,
      style: const TextStyle(fontSize: 13),
      decoration: InputDecoration(
        hintText: (cl['placeholder'] as String?) ?? '补充条件',
        isDense: true,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
      ),
    );
  }

  /// Input widget for the current exam question.
  Widget _questionInput() {
    final cl = _current;
    final type = cl['type'] as String? ?? 'text';
    final opts = (cl['options'] as List?)?.cast<String>() ?? [];
    if (type == 'single' || type == 'multiple') {
      final isSingle = type == 'single';
      return Wrap(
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
    }
    if (type == 'confirm') {
      return Row(
        children: (opts.isEmpty ? ['是', '否'] : opts)
            .map((o) => Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text(o),
                    selected: _single == o,
                    onSelected: (_) => setState(() => _single = o),
                  ),
                ))
            .toList(),
      );
    }
    return TextField(
      controller: _text,
      minLines: 1,
      maxLines: 2,
      style: const TextStyle(fontSize: 13),
      decoration: InputDecoration(
        hintText: (cl['placeholder'] as String?) ?? '请输入',
        isDense: true,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(8)),
      ),
      onSubmitted: (_) => _next(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pl = widget.plan;
    final needs = pl['needs_input'] == true;
    final questions = _questions;
    final steps = (pl['steps'] as List?) ?? [];
    final primary = Theme.of(context).colorScheme.primary;

    // The panel can carry many steps and options; cap its height and scroll
    // the body so the action row is always reachable.
    final maxH = MediaQuery.sizeOf(context).height * 0.52;
    final exam = needs && questions.length > 1;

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
              Expanded(
                child: Text(
                    exam ? '执行计划 · 确认条件 ${_index + 1}/${questions.length}' : '执行计划',
                    style: const TextStyle(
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
            // Exam mode shows a progress bar for the question flow.
            if (exam)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(3),
                  child: LinearProgressIndicator(
                    value: (_index + 1) / questions.length,
                    minHeight: 4,
                    backgroundColor: const Color(0xFFDBEAFE),
                    color: const Color(0xFF2563EB),
                  ),
                ),
              ),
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
                    // In exam mode the steps collapse to a one-line hint so the
                    // current question stays the focus.
                    if (!exam)
                      ...steps.asMap().entries.map((e) {
                        final st = (e.value as Map).cast<String, dynamic>();
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 2),
                          child: Text('${e.key + 1}. ${st['step']}',
                              style: const TextStyle(
                                  fontSize: 12.5, color: Color(0xFF374151))),
                        );
                      })
                    else
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Text('共 ${steps.length} 个步骤，确认条件后开始执行',
                            style: const TextStyle(
                                fontSize: 11.5, color: Color(0xFF64748B))),
                      ),
                    if (needs) ...[
                      const SizedBox(height: 6),
                      if (exam) ...[
                        Text(
                            (_current['question'] as String?) ??
                                '问题 ${_index + 1}',
                            style: const TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: Color(0xFF92400E))),
                        const SizedBox(height: 8),
                        _questionInput(),
                      ] else ...[
                        // Fall back to the clarify's own question when the plan
                        // has no top-level one (common for legacy payloads).
                        Text(
                            (pl['question'] as String?) ??
                                (_clarify?['question'] as String?) ??
                                '请补充条件',
                            style: const TextStyle(
                                fontSize: 12.5, color: Color(0xFF92400E))),
                        const SizedBox(height: 6),
                        _legacyInput(),
                      ],
                    ],
                    const SizedBox(height: 4),
                  ],
                ),
              ),
            ),
            // Pinned action row, always visible regardless of content height.
            const SizedBox(height: 8),
            if (exam)
              Row(
                children: [
                  if (_index > 0) ...[
                    OutlinedButton(
                      style: OutlinedButton.styleFrom(
                          minimumSize: const Size(0, 40)),
                      onPressed: _prev,
                      child: const Text('上一题'),
                    ),
                    const SizedBox(width: 8),
                  ],
                  Expanded(
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                          backgroundColor: primary,
                          minimumSize: const Size(0, 40)),
                      onPressed: _next,
                      child: Text(_isLast ? '完成并执行' : '下一题'),
                    ),
                  ),
                ],
              )
            else
              SizedBox(
                width: double.infinity,
                child: FilledButton(
                  style: FilledButton.styleFrom(
                      backgroundColor: primary,
                      minimumSize: const Size(0, 40)),
                  onPressed: () {
                    if (needs) {
                      // Single legacy question: answer then approve.
                      final ans = _legacyAnswer();
                      widget.onApprove(ans);
                    } else {
                      widget.onApprove('');
                    }
                  },
                  child: Text(needs ? '确认并执行' : '开始执行'),
                ),
              ),
          ],
        ],
      ),
    );
  }

  /// Answer of the legacy (non-exam) input.
  String _legacyAnswer() {
    final cl = _clarify;
    final type = cl?['type'] as String? ?? 'text';
    if (type == 'single') return _single ?? _text.text.trim();
    if (type == 'multiple') {
      final parts = [..._multi];
      if (_text.text.trim().isNotEmpty) parts.add(_text.text.trim());
      return parts.join('、');
    }
    if (type == 'confirm') return _single ?? '';
    return _text.text.trim();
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
