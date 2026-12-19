import 'dart:async';

import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'api.dart';
import 'format.dart';
import 'models.dart';

/// Hỏi xác nhận rồi chạy một thao tác trên server, theo dõi job tới khi xong và hiện kết quả.
/// Trả về true nếu thao tác thành công.
Future<bool> runJob(
  BuildContext context, {
  required String title,
  required String message,
  required Future<Job> Function() start,
  bool danger = false,
}) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: Text(message),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Huỷ')),
        FilledButton(
          style: danger ? FilledButton.styleFrom(backgroundColor: Colors.red.shade600) : null,
          onPressed: () => Navigator.pop(c, true),
          child: const Text('Thực hiện'),
        ),
      ],
    ),
  );
  if (ok != true || !context.mounted) return false;
  final result = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (c) => _JobDialog(title: title, start: start),
  );
  return result == true;
}

class _JobDialog extends StatefulWidget {
  final String title;
  final Future<Job> Function() start;
  const _JobDialog({required this.title, required this.start});
  @override
  State<_JobDialog> createState() => _JobDialogState();
}

class _JobDialogState extends State<_JobDialog> {
  Job? job;
  String? error;
  Timer? timer;

  @override
  void initState() {
    super.initState();
    _go();
  }

  Future<void> _go() async {
    try {
      final j = await widget.start();
      if (!mounted) return;
      setState(() => job = j);
      final api = _ApiScope.of(context);
      timer = Timer.periodic(const Duration(seconds: 2), (_) async {
        try {
          final n = await api.job(j.id);
          if (!mounted) return;
          setState(() => job = n);
          if (!n.running) timer?.cancel();
        } catch (_) {}
      });
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    }
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final running = error == null && (job == null || job!.running);
    final success = job != null && job!.ok;
    return AlertDialog(
      title: Row(
        children: [
          if (running)
            const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
          else
            Icon(success ? Icons.check_circle : Icons.error, color: success ? Colors.green : Colors.red),
          const SizedBox(width: 12),
          Expanded(child: Text(widget.title)),
        ],
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 360),
        child: SingleChildScrollView(
          child: SelectableText(
            error ?? (job == null ? 'Đang gửi lệnh…' : (job!.output.isEmpty ? 'Đang chạy…' : job!.output)),
            style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, success), child: Text(running ? 'Chạy nền' : 'Đóng')),
      ],
    );
  }
}

/// Đưa Api xuống cây widget để dialog và màn hình con dùng chung.
class _ApiScope extends InheritedWidget {
  final Api api;
  const _ApiScope({required this.api, required super.child});
  static Api of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<_ApiScope>()!.api;
  @override
  bool updateShouldNotify(_ApiScope old) => old.api != api;
}

class ApiScope extends StatelessWidget {
  final Api api;
  final Widget child;
  const ApiScope({super.key, required this.api, required this.child});
  static Api of(BuildContext context) => _ApiScope.of(context);
  @override
  Widget build(BuildContext context) => _ApiScope(api: api, child: child);
}

/// Màn hình xem log, có làm mới và chọn số dòng.
class LogScreen extends StatefulWidget {
  final String title;
  final Future<String> Function(int lines) load;
  const LogScreen({super.key, required this.title, required this.load});
  @override
  State<LogScreen> createState() => _LogScreenState();
}

class _LogScreenState extends State<LogScreen> {
  int lines = 200;
  String? text, error;
  bool loading = true;
  bool wrap = false;
  final scroll = ScrollController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => loading = true);
    try {
      final t = await widget.load(lines);
      if (!mounted) return;
      setState(() {
        text = t.trim().isEmpty ? '(không có log)' : t;
        error = null;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (scroll.hasClients) scroll.jumpTo(scroll.position.maxScrollExtent);
      });
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final body = SelectableText(
      text ?? '',
      style: const TextStyle(fontFamily: 'monospace', fontSize: 11.5, height: 1.35),
    );
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.title, overflow: TextOverflow.ellipsis),
        actions: [
          PopupMenuButton<int>(
            tooltip: 'Số dòng',
            icon: const Icon(Icons.format_list_numbered),
            onSelected: (v) {
              lines = v;
              _load();
            },
            itemBuilder: (_) => [
              100,
              200,
              500,
              1000,
              3000,
            ].map((v) => CheckedPopupMenuItem(value: v, checked: v == lines, child: Text('$v dòng'))).toList(),
          ),
          IconButton(
            tooltip: 'Ngắt dòng',
            icon: Icon(wrap ? Icons.wrap_text : Icons.notes),
            onPressed: () => setState(() => wrap = !wrap),
          ),
          IconButton(
            tooltip: 'Sao chép',
            icon: const Icon(Icons.copy),
            onPressed: text == null
                ? null
                : () {
                    Clipboard.setData(ClipboardData(text: text!));
                    ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Đã sao chép log')));
                  },
          ),
          IconButton(tooltip: 'Làm mới', icon: const Icon(Icons.refresh), onPressed: _load),
        ],
      ),
      body: Column(
        children: [
          if (loading) const LinearProgressIndicator(minHeight: 2),
          Expanded(
            child: error != null
                ? ErrorView(error!, onRetry: _load)
                : SingleChildScrollView(
                    controller: scroll,
                    padding: const EdgeInsets.all(12),
                    child: wrap ? body : SingleChildScrollView(scrollDirection: Axis.horizontal, child: body),
                  ),
          ),
        ],
      ),
    );
  }
}

class ErrorView extends StatelessWidget {
  final String message;
  final VoidCallback? onRetry;
  const ErrorView(this.message, {super.key, this.onRetry});
  @override
  Widget build(BuildContext context) => Center(
    child: Padding(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.cloud_off, size: 48, color: Theme.of(context).colorScheme.error),
          const SizedBox(height: 12),
          Text(message, textAlign: TextAlign.center),
          if (onRetry != null) ...[
            const SizedBox(height: 12),
            OutlinedButton.icon(onPressed: onRetry, icon: const Icon(Icons.refresh), label: const Text('Thử lại')),
          ],
        ],
      ),
    ),
  );
}

class SectionTitle extends StatelessWidget {
  final String text;
  final Widget? trailing;
  const SectionTitle(this.text, {super.key, this.trailing});
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 16, 4, 8),
    child: Row(
      children: [
        Expanded(
          child: Text(
            text.toUpperCase(),
            style: Theme.of(context).textTheme.labelMedium?.copyWith(
              letterSpacing: 0.8,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ),
        ?trailing,
      ],
    ),
  );
}

/// Thẻ thông số: tên, giá trị lớn, thanh phần trăm và dòng phụ.
class MetricCard extends StatelessWidget {
  final String label, value, sub;
  final double pct;
  final IconData icon;
  final double warn, crit;
  const MetricCard({
    super.key,
    required this.label,
    required this.value,
    required this.sub,
    required this.pct,
    required this.icon,
    this.warn = 75,
    this.crit = 90,
  });

  @override
  Widget build(BuildContext context) {
    final color = levelColor(context, pct, warn: warn, crit: crit);
    final t = Theme.of(context).textTheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 16, color: Theme.of(context).colorScheme.onSurfaceVariant),
                const SizedBox(width: 6),
                Text(label, style: t.labelLarge),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              value,
              style: t.headlineSmall?.copyWith(fontWeight: FontWeight.w600, color: color),
            ),
            const SizedBox(height: 8),
            ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(value: (pct / 100).clamp(0, 1), minHeight: 6, color: color),
            ),
            const SizedBox(height: 8),
            Text(sub, style: t.bodySmall, maxLines: 1, overflow: TextOverflow.ellipsis),
          ],
        ),
      ),
    );
  }
}

/// Biểu đồ đường gọn cho lịch sử (0–100 hoặc tự co giãn khi maxY = null).
class Sparkline extends StatelessWidget {
  final List<double> values;
  final Color color;
  final double? maxY;
  final double height;
  const Sparkline({super.key, required this.values, required this.color, this.maxY = 100, this.height = 56});

  @override
  Widget build(BuildContext context) {
    if (values.length < 2) return SizedBox(height: height);
    final spots = [for (var i = 0; i < values.length; i++) FlSpot(i.toDouble(), values[i])];
    final top = maxY ?? (values.reduce((a, b) => a > b ? a : b) * 1.15).clamp(1, double.infinity).toDouble();
    return SizedBox(
      height: height,
      child: LineChart(
        LineChartData(
          minY: 0,
          maxY: top,
          minX: 0,
          maxX: (values.length - 1).toDouble(),
          lineTouchData: const LineTouchData(enabled: false),
          titlesData: const FlTitlesData(show: false),
          gridData: const FlGridData(show: false),
          borderData: FlBorderData(show: false),
          lineBarsData: [
            LineChartBarData(
              spots: spots,
              isCurved: true,
              preventCurveOverShooting: true,
              barWidth: 2,
              color: color,
              dotData: const FlDotData(show: false),
              belowBarData: BarAreaData(show: true, color: color.withValues(alpha: 0.15)),
            ),
          ],
        ),
      ),
    );
  }
}

class StatusDot extends StatelessWidget {
  final Color color;
  const StatusDot(this.color, {super.key});
  @override
  Widget build(BuildContext context) => Container(
    width: 10,
    height: 10,
    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
  );
}
