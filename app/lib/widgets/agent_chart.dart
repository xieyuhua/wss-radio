import 'dart:math' as math;

import 'package:flutter/material.dart';

/// Renders a chart spec from the server ({type,title,labels,series}).
/// Types: bar | line | pie. Drawn with CustomPainter so no extra deps.
class ChartView extends StatelessWidget {
  const ChartView({super.key, required this.spec});
  final Map<String, dynamic> spec;

  static const _colors = [
    Color(0xFF2563EB),
    Color(0xFF16A34A),
    Color(0xFFF59E0B),
    Color(0xFFEF4444),
    Color(0xFF8B5CF6),
  ];

  List<String> get _labels {
    final raw = spec['labels'];
    if (raw is List) return raw.map((e) => '$e').toList();
    return const [];
  }

  /// Coerces one series value to a number; strings like "12" are accepted,
  /// anything else becomes 0 so a malformed reply never crashes the bubble.
  static double _toDouble(dynamic v) {
    if (v is num) return v.toDouble();
    if (v is String) return double.tryParse(v.trim()) ?? 0;
    return 0;
  }

  static List<double>? _toSeriesList(dynamic v) {
    if (v is List) return v.map(_toDouble).toList();
    return null;
  }

  /// Accepts both the canonical `{name: [numbers]}` object and the common
  /// LLM variants `[{name, data:[...]}]` or `[numbers]`; invalid entries are
  /// skipped instead of throwing (which rendered a grey ErrorWidget).
  Map<String, List<double>> get _series {
    final raw = spec['series'];
    if (raw is Map) {
      final out = <String, List<double>>{};
      raw.forEach((k, v) {
        final list = _toSeriesList(v);
        if (list != null) out['$k'] = list;
      });
      return out;
    }
    if (raw is List) {
      final out = <String, List<double>>{};
      for (var i = 0; i < raw.length; i++) {
        final item = raw[i];
        if (item is Map) {
          final name = '${item['name'] ?? item['label'] ?? '系列${i + 1}'}';
          final list = _toSeriesList(item['data'] ?? item['values'] ?? item['value']);
          if (list != null) out[name] = list;
        } else if (item is num) {
          // A bare number list becomes one unnamed series.
          out.putIfAbsent('数值', () => <double>[]).add(item.toDouble());
        }
      }
      return out;
    }
    return const {};
  }

  @override
  Widget build(BuildContext context) {
    var labels = _labels;
    final series = _series;
    // Drop empty series and pad labels so painters never index out of range.
    series.removeWhere((_, v) => v.isEmpty);
    if (series.isEmpty) {
      return const Text('（无图表数据）',
          style: TextStyle(fontSize: 11, color: Colors.grey));
    }
    final type = (spec['type'] as String?) ?? 'bar';
    final title = (spec['title'] as String?) ?? '';
    final height = (type == 'pie' || type == 'donut') ? 220.0 : 240.0;
    final maxLen = series.values
        .map((v) => v.length)
        .fold<int>(0, (a, b) => a > b ? a : b);
    if (labels.length < maxLen) {
      labels = [
        ...labels,
        for (var i = labels.length; i < maxLen; i++) '${i + 1}',
      ];
    }

    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: const Color(0xFFFCFCFD),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFFEEF2F7)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (title.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(title,
                  style: const TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w600)),
            ),
          // Pinch-to-zoom and pan the plot area; the title/legend stay fixed.
          ClipRect(
            child: InteractiveViewer(
              minScale: 1.0,
              maxScale: 6.0,
              // Allow one-finger pan of the chart and two-finger zoom. When the
              // chart is at 1x the list scroll still wins because there is
              // nothing to pan horizontally.
              panEnabled: true,
              scaleEnabled: true,
              boundaryMargin: const EdgeInsets.all(24),
              clipBehavior: Clip.hardEdge,
              child: type == 'pie' || type == 'donut'
                  ? _PieChart(
                      labels: labels,
                      values: series.values.first,
                      colors: _colors,
                      donut: type == 'donut',
                    )
                  : SizedBox(
                      height: height,
                      width: double.infinity,
                      child: CustomPaint(
                        painter: _CartesianPainter(
                          labels: labels,
                          series: series,
                          colors: _colors,
                          chartType: type,
                        ),
                        child: const SizedBox.expand(),
                      ),
                    ),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 12,
            runSpacing: 4,
            children: [
              for (var i = 0; i < series.keys.length; i++)
                Row(mainAxisSize: MainAxisSize.min, children: [
                  Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: _colors[i % _colors.length],
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  const SizedBox(width: 5),
                  Text(series.keys.elementAt(i),
                      style: const TextStyle(fontSize: 11, color: Colors.black54)),
                ]),
            ],
          ),
        ],
      ),
    );
  }
}

/// Cartesian charts: bar, horizontal_bar, stacked_bar, line, area, scatter.
class _CartesianPainter extends CustomPainter {
  _CartesianPainter({
    required this.labels,
    required this.series,
    required this.colors,
    required this.chartType,
  });

  final List<String> labels;
  final Map<String, List<double>> series;
  final List<Color> colors;
  final String chartType;

  @override
  void paint(Canvas canvas, Size size) {
    if (chartType == 'horizontal_bar') {
      _paintHorizontalBars(canvas, size);
    } else {
      _paintVertical(canvas, size);
    }
  }

  double _maxValue({bool stacked = false}) {
    var maxV = 0.0;
    final n = labels.length;
    if (stacked) {
      for (var i = 0; i < n; i++) {
        var sum = 0.0;
        for (final v in series.values) {
          if (i < v.length) sum += v[i];
        }
        if (sum > maxV) maxV = sum;
      }
    } else {
      for (final v in series.values) {
        for (final x in v) {
          if (x > maxV) maxV = x;
        }
      }
    }
    return maxV <= 0 ? 1 : maxV;
  }

  void _drawGrid(Canvas canvas, double padL, double padT, double w, double h,
      double maxV, List<TextPainter> labelsOut) {
    final gridPaint = Paint()
      ..color = const Color(0xFFEEF2F7)
      ..strokeWidth = 1;
    final tp = TextPainter(textDirection: TextDirection.ltr);
    const ticks = 4;
    for (var i = 0; i <= ticks; i++) {
      final y = padT + h * (1 - i / ticks);
      canvas.drawLine(Offset(padL, y), Offset(padL + w, y), gridPaint);
      tp.text = TextSpan(
        text: _fmt(maxV * i / ticks),
        style: const TextStyle(fontSize: 9, color: Color(0xFF94A3B8)),
      );
      tp.layout();
      tp.paint(canvas, Offset(padL - tp.width - 5, y - tp.height / 2));
    }
  }

  void _paintVertical(Canvas canvas, Size size) {
    const padL = 42.0, padR = 8.0, padT = 8.0, padB = 26.0;
    final w = size.width - padL - padR;
    final h = size.height - padT - padB;
    if (w <= 0 || h <= 0) return;

    final stacked = chartType == 'stacked_bar';
    final maxV = _maxValue(stacked: stacked);
    _drawGrid(canvas, padL, padT, w, h, maxV, const []);

    final n = labels.length;
    final slot = w / n;
    final tp = TextPainter(textDirection: TextDirection.ltr);

    if (chartType == 'line' || chartType == 'area') {
      final isArea = chartType == 'area';
      for (var si = 0; si < series.length; si++) {
        final vals = series.values.elementAt(si);
        final color = colors[si % colors.length];
        final linePaint = Paint()
          ..color = color
          ..strokeWidth = 2
          ..style = PaintingStyle.stroke;
        final path = Path();
        final pts = <Offset>[];
        for (var i = 0; i < vals.length && i < n; i++) {
          final x = padL + slot * i + slot / 2;
          final y = padT + h * (1 - vals[i] / maxV);
          pts.add(Offset(x, y));
          if (i == 0) {
            path.moveTo(x, y);
          } else {
            path.lineTo(x, y);
          }
        }
        if (isArea && pts.isNotEmpty) {
          final area = Path.from(path)
            ..lineTo(pts.last.dx, padT + h)
            ..lineTo(pts.first.dx, padT + h)
            ..close();
          canvas.drawPath(area, Paint()..color = color.withOpacity(0.18));
        }
        canvas.drawPath(path, linePaint);
        final dot = Paint()..color = color;
        for (final p in pts) {
          canvas.drawCircle(p, 2.5, dot);
        }
      }
    } else if (chartType == 'scatter') {
      for (var si = 0; si < series.length; si++) {
        final vals = series.values.elementAt(si);
        final color = colors[si % colors.length];
        final dot = Paint()..color = color.withOpacity(0.85);
        for (var i = 0; i < vals.length && i < n; i++) {
          final x = padL + slot * i + slot / 2;
          final y = padT + h * (1 - vals[i] / maxV);
          canvas.drawCircle(Offset(x, y), 4, dot);
          canvas.drawCircle(Offset(x, y), 4,
              Paint()..color = color..style = PaintingStyle.stroke..strokeWidth = 1);
        }
      }
    } else if (stacked) {
      final barW = math.max(3.0, slot * 0.55);
      for (var i = 0; i < n; i++) {
        var bottom = padT + h;
        for (var si = 0; si < series.length; si++) {
          final vals = series.values.elementAt(si);
          if (i >= vals.length) continue;
          final bh = h * (vals[i] / maxV);
          final left = padL + slot * i + (slot - barW) / 2;
          final rect = RRect.fromRectAndRadius(
            Rect.fromLTWH(left, bottom - bh, barW, bh),
            const Radius.circular(2),
          );
          canvas.drawRRect(rect, Paint()..color = colors[si % colors.length].withOpacity(0.9));
          bottom -= bh;
        }
      }
    } else {
      // grouped bar
      final groupW = slot / series.length;
      final barW = math.max(2.0, groupW * 0.62);
      for (var si = 0; si < series.length; si++) {
        final vals = series.values.elementAt(si);
        final color = colors[si % colors.length].withOpacity(0.85);
        for (var i = 0; i < vals.length && i < n; i++) {
          final bh = h * (vals[i] / maxV);
          final left = padL + slot * i + groupW * si + (groupW - barW) / 2;
          final rect = RRect.fromRectAndRadius(
            Rect.fromLTWH(left, padT + h - bh, barW, bh),
            const Radius.circular(2),
          );
          canvas.drawRRect(rect, Paint()..color = color);
        }
      }
    }

    // x labels
    for (var i = 0; i < n; i++) {
      tp.text = TextSpan(
        text: labels[i].length > 6 ? labels[i].substring(0, 6) : labels[i],
        style: const TextStyle(fontSize: 9, color: Color(0xFF64748B)),
      );
      tp.layout();
      final x = padL + slot * i + slot / 2 - tp.width / 2;
      tp.paint(canvas, Offset(x, padT + h + 6));
    }
  }

  void _paintHorizontalBars(Canvas canvas, Size size) {
    const padL = 70.0, padR = 12.0, padT = 6.0, padB = 6.0;
    final w = size.width - padL - padR;
    final h = size.height - padT - padB;
    if (w <= 0 || h <= 0) return;

    // Use the first series for a ranking bar chart.
    final vals = series.values.first;
    final n = math.min(labels.length, vals.length);
    if (n == 0) return;
    final maxV = vals.reduce(math.max);
    final rowH = h / n;
    final barH = math.min(rowH * 0.62, 26.0);
    final tp = TextPainter(textDirection: TextDirection.ltr);
    final color = colors[0];

    for (var i = 0; i < n; i++) {
      final y = padT + rowH * i + (rowH - barH) / 2;
      final bw = w * ((maxV <= 0 ? 0 : vals[i] / maxV));
      final rect = RRect.fromRectAndRadius(
        Rect.fromLTWH(padL, y, math.max(2, bw), barH),
        const Radius.circular(3),
      );
      canvas.drawRRect(rect, Paint()..color = color.withOpacity(0.85));

      // label
      tp.text = TextSpan(
        text: labels[i].length > 8 ? '${labels[i].substring(0, 8)}…' : labels[i],
        style: const TextStyle(fontSize: 10, color: Color(0xFF475569)),
      );
      tp.layout(maxWidth: padL - 8);
      tp.paint(canvas, Offset(padL - tp.width - 6, y + barH / 2 - tp.height / 2));

      // value at bar end
      tp.text = TextSpan(
        text: _fmt(vals[i]),
        style: const TextStyle(fontSize: 9, color: Color(0xFF64748B)),
      );
      tp.layout();
      tp.paint(canvas, Offset(padL + math.max(2, bw) + 4, y + barH / 2 - tp.height / 2));
    }
  }

  static String _fmt(double v) {
    if (v.abs() >= 10000) return '${(v / 1000).toStringAsFixed(0)}k';
    if (v == v.roundToDouble()) return v.toStringAsFixed(0);
    return v.toStringAsFixed(1);
  }

  @override
  bool shouldRepaint(covariant _CartesianPainter old) => true;
}

/// Pie chart with a legend-friendly layout.
class _PieChart extends StatelessWidget {
  const _PieChart({
    required this.labels,
    required this.values,
    required this.colors,
    this.donut = false,
  });
  final List<String> labels;
  final List<double> values;
  final List<Color> colors;
  final bool donut;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 200,
      child: Row(
        children: [
          Expanded(
            child: CustomPaint(
              painter: _PiePainter(values: values, colors: colors, donut: donut),
              child: const SizedBox.expand(),
            ),
          ),
          const SizedBox(width: 12),
          Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var i = 0; i < labels.length && i < values.length; i++)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Row(mainAxisSize: MainAxisSize.min, children: [
                    Container(
                      width: 10,
                      height: 10,
                      decoration: BoxDecoration(
                        color: colors[i % colors.length],
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(labels[i],
                        style: const TextStyle(fontSize: 11, color: Colors.black54)),
                  ]),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _PiePainter extends CustomPainter {
  _PiePainter({required this.values, required this.colors, this.donut = false});
  final List<double> values;
  final List<Color> colors;
  final bool donut;

  @override
  void paint(Canvas canvas, Size size) {
    final total = values.fold<double>(0, (a, b) => a + b);
    if (total <= 0) return;
    final center = Offset(size.width / 2, size.height / 2);
    final radius = math.min(size.width, size.height) / 2 - 8;
    var start = -math.pi / 2;
    for (var i = 0; i < values.length; i++) {
      final sweep = values[i] / total * 2 * math.pi;
      final paint = Paint()
        ..color = colors[i % colors.length].withOpacity(0.9)
        ..style = PaintingStyle.fill;
      canvas.drawArc(
          Rect.fromCircle(center: center, radius: radius), start, sweep, true, paint);
      start += sweep;
    }
    // Donut hole (always drawn for pie too, but smaller, to keep a clean look;
    // for donut make it larger).
    if (donut) {
      final hole = Paint()
        ..color = Colors.white
        ..style = PaintingStyle.fill;
      canvas.drawCircle(center, radius * 0.55, hole);
    }
  }

  @override
  bool shouldRepaint(covariant _PiePainter old) => true;
}
