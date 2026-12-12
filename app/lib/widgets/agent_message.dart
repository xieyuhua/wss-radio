import 'agent_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';

/// A lightweight message shown in the agent chat.
class Msg {
  Msg({required this.role, this.content = '', this.reasoning = ''});
  final String role; // user | assistant
  String content;
  String reasoning;
  List<Map<String, dynamic>>? attachments;
  final List<Map<String, dynamic>> tools = [];
  Map<String, dynamic>? stats; // elapsed/tokens/tools from server
  Map<String, dynamic>? plan; // proposed execution plan
  // Related follow-up questions suggested after the answer.
  List<String> related = const [];
}


/// Compact Markdown style tuned for chat bubbles.
MarkdownStyleSheet mdStyle(BuildContext context) {
  const base = TextStyle(fontSize: 14, height: 1.55, color: Colors.black87);
  return MarkdownStyleSheet(
    p: base,
    h1: base.copyWith(fontSize: 19, fontWeight: FontWeight.bold, height: 1.4),
    h2: base.copyWith(fontSize: 17, fontWeight: FontWeight.bold, height: 1.4),
    h3: base.copyWith(fontSize: 15.5, fontWeight: FontWeight.w600),
    listBullet: base,
    strong: base.copyWith(fontWeight: FontWeight.bold),
    em: base.copyWith(fontStyle: FontStyle.italic),
    blockquote: base.copyWith(color: Colors.black54),
    blockquoteDecoration: const BoxDecoration(
      color: Color(0xFFF8FAFC),
      border: Border(left: BorderSide(color: Color(0xFFCBD5E1), width: 3)),
    ),
    code: const TextStyle(
      fontFamily: 'monospace',
      fontSize: 12.5,
      backgroundColor: Color(0xFFF1F5F9),
      color: Color(0xFF0F172A),
    ),
    codeblockDecoration: BoxDecoration(
      color: const Color(0xFFF1F5F9),
      borderRadius: BorderRadius.circular(8),
    ),
    codeblockPadding: const EdgeInsets.all(10),
    tableHead: base.copyWith(fontWeight: FontWeight.bold, fontSize: 12.5),
    tableBody: base.copyWith(fontSize: 12.5),
    tableBorder: TableBorder.all(color: const Color(0xFFE5E7EB), width: 1),
    horizontalRuleDecoration: const BoxDecoration(
      border: Border(top: BorderSide(color: Color(0xFFE5E7EB))),
    ),
    blockSpacing: 8,
    listIndent: 18,
  );
}

/// File chips attached to a user turn (name + size), shown above the bubble.
class FileChips extends StatelessWidget {
  const FileChips({super.key, required this.atts});
  final List<Map<String, dynamic>> atts;

  static String _size(num? bytes) {
    final b = bytes?.toDouble() ?? 0;
    if (b >= 1024 * 1024) return '${(b / 1024 / 1024).toStringAsFixed(1)}MB';
    if (b >= 1024) return '${(b / 1024).toStringAsFixed(0)}KB';
    return '${b.toInt()}B';
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 2, left: 40),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        alignment: WrapAlignment.end,
        children: atts
            .where((a) => a['name'] != null)
            .map((a) => Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: const Color(0xFFEFF6FF),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: const Color(0xFFBFDBFE)),
                  ),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    const Icon(Icons.description_outlined,
                        size: 15, color: Color(0xFF2563EB)),
                    const SizedBox(width: 5),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 180),
                      child: Text('${a['name']}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                              fontSize: 12, color: Color(0xFF1D4ED8))),
                    ),
                    if (a['size'] != null) ...[
                      const SizedBox(width: 5),
                      Text(_size(a['size'] as num?),
                          style: const TextStyle(
                              fontSize: 10.5, color: Color(0xFF60A5FA))),
                    ],
                  ]),
                ))
            .toList(),
      ),
    );
  }
}

class Bubble extends StatelessWidget {
  const Bubble({super.key, required this.msg, this.onRelatedTap});
  final Msg msg;
  // Tapping a related question sends it as the next turn.
  final ValueChanged<String>? onRelatedTap;

  @override
  Widget build(BuildContext context) {
    final isUser = msg.role == 'user';
    final primary = Theme.of(context).colorScheme.primary;
    if (isUser) {
      return Align(
        alignment: Alignment.centerRight,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            if (msg.attachments != null && msg.attachments!.isNotEmpty)
              FileChips(atts: msg.attachments!),
            GestureDetector(
              onLongPress: () {
                Clipboard.setData(ClipboardData(text: msg.content));
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                      content: Text('已复制'), duration: Duration(seconds: 1)),
                );
              },
              child: Container(
                constraints: BoxConstraints(
                  maxWidth: MediaQuery.of(context).size.width * 0.78,
                ),
                margin: const EdgeInsets.fromLTRB(40, 6, 0, 6),
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(
                  color: primary,
                  borderRadius: const BorderRadius.only(
                    topLeft: Radius.circular(14),
                    topRight: Radius.circular(14),
                    bottomLeft: Radius.circular(14),
                    bottomRight: Radius.circular(4),
                  ),
                ),
                child: SelectableText(
                  msg.content,
                  style: const TextStyle(
                      fontSize: 14.5, height: 1.5, color: Colors.white),
                ),
              ),
            ),
          ],
        ),
      );
    }
    // Assistant message: a large rounded white card (Yuanbao-style) that holds
    // reasoning, plan, markdown, attachments (tables/charts) and a collapsible
    // tool-call row, with a muted stats footer.
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: 8),
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: const Color(0xFFEDF0F5)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.04),
            blurRadius: 12,
            offset: const Offset(0, 2),
          )
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (msg.reasoning.isNotEmpty) ReasoningRow(reasoning: msg.reasoning),
          if (msg.plan != null) PlanBox(plan: msg.plan!),
          if (msg.content.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: MarkdownBody(
                data: msg.content,
                selectable: true,
                styleSheet: mdStyle(context),
              ),
            ),
          if (msg.attachments != null) Attachments(atts: msg.attachments!),
          if (msg.tools.isNotEmpty) ToolPanel(tools: msg.tools),
          if (msg.related.isNotEmpty)
            RelatedQuestions(
              questions: msg.related,
              onTap: onRelatedTap,
            ),
          if (msg.stats != null) StatsLine(stats: msg.stats!),
        ],
      ),
    );
  }
}

/// Yuanbao-style follow-up suggestions: a short label plus tappable question
/// chips. Tapping one sends it; the user can ignore them or type their own.
class RelatedQuestions extends StatelessWidget {
  const RelatedQuestions({super.key, required this.questions, this.onTap});
  final List<String> questions;
  final ValueChanged<String>? onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.auto_awesome,
                  size: 13, color: Color(0xFF2563EB)),
              const SizedBox(width: 5),
              Text('猜你想问',
                  style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: Colors.grey.shade600)),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: questions
                .map((q) => Material(
                      color: const Color(0xFFF4F6F9),
                      borderRadius: BorderRadius.circular(16),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(16),
                        onTap: onTap == null ? null : () => onTap!(q),
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 11, vertical: 7),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(16),
                            border: Border.all(
                                color: const Color(0xFFE8ECF2)),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: Text(q,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                        fontSize: 12.5,
                                        color: Color(0xFF334155))),
                              ),
                              const SizedBox(width: 3),
                              const Icon(Icons.north_east,
                                  size: 12, color: Color(0xFF94A3B8)),
                            ],
                          ),
                        ),
                      ),
                    ))
                .toList(),
          ),
        ],
      ),
    );
  }
}

/// Yuanbao-style "思考过程" row: label + chevron, expands to show the reasoning.
class ReasoningRow extends StatefulWidget {
  const ReasoningRow({super.key, required this.reasoning});
  final String reasoning;

  @override
  State<ReasoningRow> createState() => ReasoningRowState();
}

class ReasoningRowState extends State<ReasoningRow> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => setState(() => _open = !_open),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(
              children: [
                Text('思考过程',
                    style: TextStyle(
                        fontSize: 13, color: Colors.grey.shade600)),
                const Spacer(),
                AnimatedRotation(
                  turns: _open ? 0.5 : 0,
                  duration: const Duration(milliseconds: 150),
                  child: Icon(Icons.keyboard_arrow_down,
                      size: 20, color: Colors.grey.shade500),
                ),
              ],
            ),
          ),
        ),
        if (_open)
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 6),
            child: Text(
              widget.reasoning,
              style: TextStyle(
                  fontSize: 12.5, height: 1.55, color: Colors.grey.shade700),
            ),
          ),
        const Divider(height: 14, color: Color(0xFFF1F5F9)),
      ],
    );
  }
}

class Attachments extends StatelessWidget {
  const Attachments({super.key, required this.atts});
  final List<Map<String, dynamic>> atts;

  @override
  Widget build(BuildContext context) {
    final widgets = <Widget>[];
    for (final a in atts) {
      if (a['kind'] == 'table') {
        final cols = (a['columns'] as List).cast<String>();
        final rows = (a['rows'] as List).cast<List>();
        widgets.add(Padding(
          padding: const EdgeInsets.only(top: 8),
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: DataTable(
              columnSpacing: 16,
              headingRowHeight: 34,
              dataRowMinHeight: 30,
              dataRowMaxHeight: 34,
              columns: cols
                  .map((c) => DataColumn(
                      label: Text(c, style: const TextStyle(fontSize: 12))))
                  .toList(),
              rows: rows
                  .take(12)
                  .map((r) => DataRow(
                        cells: r
                            .map((c) => DataCell(Text('$c',
                                style: const TextStyle(fontSize: 12))))
                            .toList(),
                      ))
                  .toList(),
            ),
          ),
        ));
        if (rows.length > 12) {
          widgets.add(Text('共 ${rows.length} 行，仅显示前 12 行',
              style: const TextStyle(fontSize: 11, color: Colors.grey)));
        }
      } else if (a['kind'] == 'sources') {
        final items = (a['items'] as List).cast<Map>();
        widgets.add(Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('引用来源',
                  style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      color: Colors.grey)),
              ...items.map((s) => Text('· ${s['title']}',
                  style: const TextStyle(fontSize: 11, color: Colors.grey))),
            ],
          ),
        ));
      } else if (a['kind'] == 'chart') {
        final spec = (a['spec'] as Map?)?.cast<String, dynamic>();
        if (spec != null) {
          widgets.add(Padding(
            padding: const EdgeInsets.only(top: 8),
            child: ChartView(spec: spec),
          ));
        }
      }
    }
    return Column(
        crossAxisAlignment: CrossAxisAlignment.start, children: widgets);
  }
}


/// Yuanbao-style collapsed row: "工具调用 N 次 · 共 Xms" with a chevron.
class ToolPanel extends StatefulWidget {
  const ToolPanel({super.key, required this.tools});
  final List<Map<String, dynamic>> tools;

  @override
  State<ToolPanel> createState() => ToolPanelState();
}

class ToolPanelState extends State<ToolPanel> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final tools = widget.tools;
    final totalMs = tools.fold<int>(
        0, (a, t) => a + ((t['elapsed_ms'] as num?)?.toInt() ?? 0));
    return Container(
      margin: const EdgeInsets.only(top: 10),
      decoration: BoxDecoration(
        color: const Color(0xFFF7F8FA),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFEEF0F4)),
      ),
      child: Column(
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => setState(() => _open = !_open),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
              child: Row(
                children: [
                  Icon(Icons.build_circle_outlined,
                      size: 16, color: Colors.grey.shade500),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text('工具调用 ${tools.length} 次 · 共 ${totalMs}ms',
                        style: const TextStyle(
                            fontSize: 12.5, color: Color(0xFF6B7280))),
                  ),
                  AnimatedRotation(
                    turns: _open ? 0.5 : 0,
                    duration: const Duration(milliseconds: 150),
                    child: Icon(Icons.keyboard_arrow_down,
                        size: 20, color: Colors.grey.shade500),
                  ),
                ],
              ),
            ),
          ),
          if (_open)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
              child: Column(
                children: tools.map((t) {
                  final ms = (t['elapsed_ms'] as num?)?.toInt();
                  final preview = t['preview'];
                  return Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text('${t['name']}',
                                  style: const TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      color: Color(0xFF334155))),
                            ),
                            if (ms != null)
                              Text('${ms}ms',
                                  style: const TextStyle(
                                      fontSize: 11, color: Colors.grey)),
                          ],
                        ),
                        if (preview != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text('$preview',
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                    fontSize: 11, color: Color(0xFF64748B))),
                          ),
                      ],
                    ),
                  );
                }).toList(),
              ),
            ),
        ],
      ),
    );
  }
}

/// Formats token counts with thousands separators (1234 -> 1,234).
String fmtNum(int n) {
  final s = n.abs().toString();
  final buf = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) buf.write(',');
    buf.write(s[i]);
  }
  return (n < 0 ? '-' : '') + buf.toString();
}

/// Formats a duration compactly: 850ms / 3.9s / 1m 12s.
String fmtDuration(int ms) {
  if (ms < 1000) return '${ms}ms';
  if (ms < 60000) return '${(ms / 1000).toStringAsFixed(1)}s';
  final m = ms ~/ 60000;
  final sec = (ms % 60000) ~/ 1000;
  return '${m}m ${sec}s';
}

class StatsLine extends StatelessWidget {
  const StatsLine({super.key, required this.stats});
  final Map<String, dynamic> stats;

  @override
  Widget build(BuildContext context) {
    final ms = (stats['elapsed_ms'] as num?)?.toInt() ?? 0;
    final total = (stats['total_tokens'] as num?)?.toInt() ?? 0;
    final prompt = (stats['prompt_tokens'] as num?)?.toInt() ?? 0;
    final completion = (stats['completion_tokens'] as num?)?.toInt() ?? 0;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Text(
          '耗时 ${fmtDuration(ms)}  ·  token ${fmtNum(total)}（输入 ${fmtNum(prompt)} / 输出 ${fmtNum(completion)}）',
          style: const TextStyle(fontSize: 10.5, color: Color(0xFF94A3B8))),
    );
  }
}

class PlanBox extends StatelessWidget {
  const PlanBox({super.key, required this.plan});
  final Map<String, dynamic> plan;

  @override
  Widget build(BuildContext context) {
    final steps = (plan['steps'] as List?) ?? [];
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: const Color(0xFFEFF6FF),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFBFDBFE)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('执行计划',
              style: TextStyle(
                  fontWeight: FontWeight.bold,
                  color: Color(0xFF1D4ED8),
                  fontSize: 13)),
          if ((plan['summary'] as String?)?.isNotEmpty == true)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(plan['summary'] as String,
                  style: const TextStyle(fontSize: 12.5)),
            ),
          ...steps.asMap().entries.map((e) {
            final s = (e.value as Map).cast<String, dynamic>();
            return Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Text('${e.key + 1}. ${s['step']}',
                  style: const TextStyle(
                      fontSize: 12.5, color: Color(0xFF374151))),
            );
          }),
          if (plan['needs_input'] == true)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text('需要确认：${plan['question'] ?? ''}',
                  style:
                      const TextStyle(fontSize: 12, color: Color(0xFF92400E))),
            ),
        ],
      ),
    );
  }
}
