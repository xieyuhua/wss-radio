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
  const Bubble({super.key, required this.msg, this.onRelatedTap, this.live = false});
  final Msg msg;
  // Tapping a related question sends it as the next turn.
  final ValueChanged<String>? onRelatedTap;
  // True for the assistant message currently streaming: reasoning and tool
  // panels auto-expand so the working process stays visible.
  final bool live;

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
          if (msg.reasoning.isNotEmpty)
            ReasoningRow(reasoning: msg.reasoning, live: live),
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
          if (msg.tools.isNotEmpty) ToolPanel(tools: msg.tools, live: live),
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

/// "思考过程" block: a violet accent bar, animated live pulse while streaming,
/// and a scrollable body with the model's reasoning. Expanded by default while
/// the turn is running so the thinking is visible as it happens.
class ReasoningRow extends StatefulWidget {
  const ReasoningRow({super.key, required this.reasoning, this.live = false});
  final String reasoning;
  final bool live;

  @override
  State<ReasoningRow> createState() => ReasoningRowState();
}

class ReasoningRowState extends State<ReasoningRow> {
  bool _open = false;
  // Once the user toggles manually, live state no longer overrides the choice.
  bool _touched = false;

  @override
  void initState() {
    super.initState();
    _open = widget.live;
  }

  @override
  void didUpdateWidget(covariant ReasoningRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_touched && widget.live != oldWidget.live) {
      _open = widget.live;
    }
  }

  @override
  Widget build(BuildContext context) {
    const accent = Color(0xFF7C3AED);
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: const Color(0xFFFAF7FF),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFEDE4FB)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => setState(() {
              _touched = true;
              _open = !_open;
            }),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              child: Row(
                children: [
                  if (widget.live)
                    const _PulsingDot(color: accent)
                  else
                    const Icon(Icons.lightbulb_outline,
                        size: 15, color: accent),
                  const SizedBox(width: 7),
                  Text(widget.live ? '正在思考…' : '思考过程',
                      style: const TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: accent)),
                  const SizedBox(width: 8),
                  Text('${widget.reasoning.characters.length} 字',
                      style: TextStyle(
                          fontSize: 10.5, color: accent.withOpacity(0.55))),
                  const Spacer(),
                  AnimatedRotation(
                    turns: _open ? 0.5 : 0,
                    duration: const Duration(milliseconds: 150),
                    child: Icon(Icons.keyboard_arrow_down,
                        size: 20, color: accent.withOpacity(0.7)),
                  ),
                ],
              ),
            ),
          ),
          if (_open)
            Container(
              width: double.infinity,
              margin: const EdgeInsets.fromLTRB(8, 0, 8, 8),
              padding: const EdgeInsets.all(10),
              constraints: const BoxConstraints(maxHeight: 260),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(9),
                border: Border.all(color: const Color(0xFFF1EAFB)),
              ),
              child: SingleChildScrollView(
                child: Text(
                  widget.reasoning,
                  style: const TextStyle(
                      fontSize: 12.5,
                      height: 1.6,
                      color: Color(0xFF4B5563)),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Small blinking dot shown while the model is still thinking.
class _PulsingDot extends StatefulWidget {
  const _PulsingDot({required this.color});
  final Color color;

  @override
  State<_PulsingDot> createState() => _PulsingDotState();
}

class _PulsingDotState extends State<_PulsingDot>
    with SingleTickerProviderStateMixin {
  late final _c = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 900))
    ..repeat(reverse: true);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: Tween<double>(begin: 0.25, end: 1).animate(_c),
      child: Container(
        width: 9,
        height: 9,
        decoration: BoxDecoration(color: widget.color, shape: BoxShape.circle),
      ),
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


/// "工具调用" block: a cyan accent header with a live spinner, and a timeline of
/// tool runs (icon, name, elapsed badge, result preview). Expanded while the
/// turn is running so each call shows up as it happens.
class ToolPanel extends StatefulWidget {
  const ToolPanel({super.key, required this.tools, this.live = false});
  final List<Map<String, dynamic>> tools;
  final bool live;

  @override
  State<ToolPanel> createState() => ToolPanelState();
}

class ToolPanelState extends State<ToolPanel> {
  bool _open = false;
  bool _touched = false;

  @override
  void initState() {
    super.initState();
    _open = widget.live;
  }

  @override
  void didUpdateWidget(covariant ToolPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_touched && widget.live != oldWidget.live) {
      _open = widget.live;
    }
  }

  static const _accent = Color(0xFF0891B2);

  /// Picks a recognizable icon per tool family.
  static IconData _iconFor(String name) {
    if (name.startsWith('mcp_')) return Icons.hub_outlined;
    switch (name) {
      case 'sql_query':
        return Icons.storage_outlined;
      case 'db_schema':
        return Icons.account_tree_outlined;
      case 'kb_query':
        return Icons.menu_book_outlined;
      case 'chart':
        return Icons.bar_chart_outlined;
      case 'plan':
        return Icons.route_outlined;
      case 'clarify':
        return Icons.help_outline;
      case 'calc':
      case 'json_tool':
      case 'csv_tool':
      case 'text_stats':
      case 'regex_tool':
      case 'encode':
      case 'hash':
        return Icons.code;
      case 'timestamp':
      case 'time_now':
      case 'uuid_gen':
        return Icons.schedule_outlined;
      case 'http_get':
      case 'http_probe':
      case 'port_check':
      case 'ping':
      case 'dns_lookup':
        return Icons.lan_outlined;
      case 'system_info':
      case 'process_list':
        return Icons.memory;
    }
    return Icons.build_outlined;
  }

  @override
  Widget build(BuildContext context) {
    final tools = widget.tools;
    final totalMs = tools.fold<int>(
        0, (a, t) => a + ((t['elapsed_ms'] as num?)?.toInt() ?? 0));
    final running = widget.live || tools.any((t) => t['preview'] == '调用中…');

    return Container(
      margin: const EdgeInsets.only(top: 10),
      decoration: BoxDecoration(
        color: const Color(0xFFF0FAFD),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: const Color(0xFFD3EEF6)),
      ),
      child: Column(
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: () => setState(() {
              _touched = true;
              _open = !_open;
            }),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
              child: Row(
                children: [
                  if (running)
                    const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: _accent),
                    )
                  else
                    const Icon(Icons.build_circle_outlined,
                        size: 16, color: _accent),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                        '${running ? '正在调用工具' : '工具调用'} ${tools.length} 次'
                        '${totalMs > 0 ? ' · 共 ${fmtElapsed(totalMs)}' : ''}',
                        style: const TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: _accent)),
                  ),
                  AnimatedRotation(
                    turns: _open ? 0.5 : 0,
                    duration: const Duration(milliseconds: 150),
                    child: Icon(Icons.keyboard_arrow_down,
                        size: 20, color: _accent.withOpacity(0.7)),
                  ),
                ],
              ),
            ),
          ),
          if (_open)
            Padding(
              padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
              child: Column(
                children: tools.asMap().entries.map((e) {
                  final t = e.value;
                  final ms = (t['elapsed_ms'] as num?)?.toInt();
                  final preview = t['preview'];
                  final isRunning = preview == '调用中…';
                  final failed = (t['error'] as String?)?.isNotEmpty == true;
                  final last = e.key == tools.length - 1;
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // Timeline rail: dot + connector line.
                      SizedBox(
                        width: 18,
                        child: Column(
                          children: [
                            Container(
                              margin: const EdgeInsets.only(top: 4),
                              width: 8,
                              height: 8,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: failed
                                    ? const Color(0xFFEF4444)
                                    : isRunning
                                        ? _accent
                                        : const Color(0xFF22C55E),
                              ),
                            ),
                            if (!last)
                              Container(
                                width: 1.5,
                                height: 30,
                                color: const Color(0xFFD3EEF6),
                              ),
                          ],
                        ),
                      ),
                      Expanded(
                        child: Padding(
                          padding: const EdgeInsets.only(top: 1, bottom: 6),
                          child: Container(
                            padding: const EdgeInsets.all(8),
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(8),
                              border:
                                  Border.all(color: const Color(0xFFE3F2F8)),
                            ),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Icon(_iconFor('${t['name']}'),
                                        size: 14, color: _accent),
                                    const SizedBox(width: 5),
                                    Expanded(
                                      child: Text('${t['name']}',
                                          style: const TextStyle(
                                              fontSize: 12,
                                              fontWeight: FontWeight.w600,
                                              color: Color(0xFF0F172A))),
                                    ),
                                    if (isRunning)
                                      const Text('运行中…',
                                          style: TextStyle(
                                              fontSize: 10.5,
                                              color: _accent))
                                    else if (ms != null)
                                      Container(
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 5, vertical: 1),
                                        decoration: BoxDecoration(
                                          color: const Color(0xFFE0F2FE),
                                          borderRadius:
                                              BorderRadius.circular(5),
                                        ),
                                        child: Text(fmtElapsed(ms),
                                            style: const TextStyle(
                                                fontSize: 10,
                                                color: _accent)),
                                      ),
                                  ],
                                ),
                                if (preview != null && !isRunning)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 4),
                                    child: Text('$preview',
                                        maxLines: 3,
                                        overflow: TextOverflow.ellipsis,
                                        style: const TextStyle(
                                            fontSize: 11,
                                            height: 1.45,
                                            color: Color(0xFF64748B))),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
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

/// Formats a duration for the UI: 850ms / 3.9s / 1m 12s / 1h 5m.
/// Sub-second values keep milliseconds; longer values use the largest unit
/// that makes sense (seconds, then minutes, then hours).
String fmtDuration(int ms) {
  if (ms < 1000) return '${ms}ms';
  if (ms < 60000) return '${(ms / 1000).toStringAsFixed(1)}s';
  final totalSec = ms ~/ 1000;
  final h = totalSec ~/ 3600;
  final m = (totalSec % 3600) ~/ 60;
  final s = totalSec % 60;
  if (h > 0) {
    return s > 0 ? '${h}h ${m}m ${s}s' : (m > 0 ? '${h}h ${m}m' : '${h}h');
  }
  return s > 0 ? '${m}m ${s}s' : '${m}m';
}

/// Compact per-call elapsed label: keeps ms under a second, otherwise s/m/h.
String fmtElapsed(int ms) {
  if (ms < 1000) return '${ms}ms';
  if (ms < 60000) return '${(ms / 1000).toStringAsFixed(1)}s';
  return fmtDuration(ms);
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
