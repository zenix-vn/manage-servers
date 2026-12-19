import 'dart:async';

import 'package:flutter/material.dart';

import '../api.dart';
import '../format.dart';
import '../models.dart';
import '../widgets.dart';

/// Tự gọi [refresh] theo chu kỳ khi tab đang hiển thị.
mixin AutoRefresh<T extends StatefulWidget> on State<T> {
  Timer? _timer;
  Duration get interval;
  Future<void> refresh();

  void startAutoRefresh() {
    _timer?.cancel();
    _timer = Timer.periodic(interval, (_) {
      if (mounted && TickerMode.valuesOf(context).enabled) refresh();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

class OverviewTab extends StatefulWidget {
  final void Function(int tab) onOpenTab;
  const OverviewTab({super.key, required this.onOpenTab});
  @override
  State<OverviewTab> createState() => _OverviewTabState();
}

class _OverviewTabState extends State<OverviewTab> with AutoRefresh {
  Overview? data;
  String? error;
  int range = 60; // phút
  List<Sample>? history;

  @override
  Duration get interval => const Duration(seconds: 5);

  Api get api => ApiScope.of(context);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (data == null && error == null) {
      refresh();
      startAutoRefresh();
    }
  }

  @override
  Future<void> refresh() async {
    try {
      final d = await api.overview();
      List<Sample>? h;
      if (range != 60) h = await api.history(range);
      if (!mounted) return;
      setState(() {
        data = d;
        history = h ?? d.history;
        error = null;
      });
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    }
  }

  Future<void> _fix(Alert a, Fix f) async {
    final ok = await runJob(
      context,
      title: f.label,
      message: '${a.title}\n\n${a.detail}\n\nThực hiện "${f.label}"${f.kind == 'system' ? '' : ' cho ${f.target}'}?',
      start: () => api.runFix(f),
    );
    if (ok) refresh();
  }

  @override
  Widget build(BuildContext context) {
    if (data == null) {
      return error != null ? ErrorView(error!, onRetry: refresh) : const Center(child: CircularProgressIndicator());
    }
    final d = data!;
    final h = d.host;
    final root = h.disks.where((e) => e.mount == '/').firstOrNull ?? h.disks.firstOrNull;
    final t = Theme.of(context).textTheme;
    final hist = history ?? d.history;

    return RefreshIndicator(
      onRefresh: refresh,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
        children: [
          if (error != null)
            Card(
              color: Theme.of(context).colorScheme.errorContainer,
              child: ListTile(
                leading: const Icon(Icons.cloud_off),
                title: const Text('Mất kết nối, đang hiện dữ liệu cũ'),
                subtitle: Text(error!, maxLines: 2, overflow: TextOverflow.ellipsis),
              ),
            ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
            child: Text(
              '${h.os} · ${h.cores} core · chạy ${duration(h.uptime)}',
              style: t.bodySmall?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
            ),
          ),

          // ---- cảnh báo ----
          if (d.alerts.isEmpty)
            Card(
              color: Colors.green.withValues(alpha: 0.12),
              child: const ListTile(
                leading: Icon(Icons.verified, color: Colors.green),
                title: Text('Mọi thứ ổn'),
                subtitle: Text('Không có cảnh báo nào.'),
              ),
            )
          else ...[
            SectionTitle('Cảnh báo (${d.alerts.length})'),
            for (final a in d.alerts) _AlertCard(alert: a, onFix: (f) => _fix(a, f)),
          ],

          // ---- thông số ----
          const SectionTitle('Tài nguyên'),
          GridView.count(
            crossAxisCount: 2,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            childAspectRatio: 1.45,
            mainAxisSpacing: 4,
            crossAxisSpacing: 4,
            children: [
              MetricCard(
                label: 'CPU',
                icon: Icons.memory,
                value: '${h.cpu.toStringAsFixed(0)}%',
                pct: h.cpu,
                sub: 'Load ${h.load.map((e) => e.toStringAsFixed(2)).join(' · ')}',
              ),
              MetricCard(
                label: 'RAM',
                icon: Icons.storage,
                value: '${h.memPct.toStringAsFixed(0)}%',
                pct: h.memPct,
                sub: '${bytes(h.memUsed)} / ${bytes(h.memTotal)}',
              ),
              MetricCard(
                label: 'Swap',
                icon: Icons.swap_vert,
                value: '${h.swapPct.toStringAsFixed(0)}%',
                pct: h.swapPct,
                warn: 60,
                crit: 80,
                sub: '${bytes(h.swapUsed)} / ${bytes(h.swapTotal)}',
              ),
              if (root != null)
                MetricCard(
                  label: 'Ổ đĩa ${root.mount}',
                  icon: Icons.album_outlined,
                  value: '${root.usedPct.toStringAsFixed(0)}%',
                  pct: root.usedPct,
                  warn: 80,
                  crit: 92,
                  sub: 'Còn trống ${bytes(root.free)}',
                ),
            ],
          ),
          for (final disk in h.disks.where((e) => e != root))
            Card(
              child: ListTile(
                dense: true,
                leading: const Icon(Icons.album_outlined),
                title: Text(disk.mount),
                subtitle: LinearProgressIndicator(value: disk.usedPct / 100, color: levelColor(context, disk.usedPct)),
                trailing: Text('${disk.usedPct.toStringAsFixed(0)}% · ${bytes(disk.free)} trống'),
              ),
            ),

          // ---- lịch sử ----
          SectionTitle(
            'Lịch sử',
            trailing: SegmentedButton<int>(
              showSelectedIcon: false,
              style: const ButtonStyle(visualDensity: VisualDensity.compact),
              segments: const [
                ButtonSegment(value: 60, label: Text('1h')),
                ButtonSegment(value: 360, label: Text('6h')),
                ButtonSegment(value: 1440, label: Text('24h')),
              ],
              selected: {range},
              onSelectionChanged: (s) {
                setState(() => range = s.first);
                refresh();
              },
            ),
          ),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _chartLabel('CPU %', hist.isEmpty ? null : hist.last.cpu, Colors.blue),
                  Sparkline(values: hist.map((e) => e.cpu).toList(), color: Colors.blue),
                  const SizedBox(height: 12),
                  _chartLabel('RAM %', hist.isEmpty ? null : hist.last.mem, Colors.purple),
                  Sparkline(values: hist.map((e) => e.mem).toList(), color: Colors.purple),
                  const SizedBox(height: 12),
                  _chartLabel('Swap %', hist.isEmpty ? null : hist.last.swap, Colors.orange),
                  Sparkline(values: hist.map((e) => e.swap).toList(), color: Colors.orange),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(child: Text('Mạng ↓ ${rate(h.rxRate)}   ↑ ${rate(h.txRate)}', style: t.labelLarge)),
                    ],
                  ),
                  Sparkline(values: hist.map((e) => e.rx + e.tx).toList(), color: Colors.teal, maxY: null),
                  if (hist.length >= 2)
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(hhmm(hist.first.t), style: t.bodySmall),
                        Text(hhmm(hist.last.t), style: t.bodySmall),
                      ],
                    ),
                ],
              ),
            ),
          ),

          // ---- container ----
          const SectionTitle('Docker'),
          Card(
            child: ListTile(
              leading: const Icon(Icons.view_in_ar),
              title: Text('${d.containers['running'] ?? 0} / ${d.containers['total'] ?? 0} container đang chạy'),
              subtitle: Text(
                [
                  if ((d.containers['stopped'] ?? 0) > 0) '${d.containers['stopped']} đã dừng',
                  if ((d.containers['unhealthy'] ?? 0) > 0) '${d.containers['unhealthy']} không khoẻ',
                  '${h.procs} tiến trình',
                ].join(' · '),
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => widget.onOpenTab(1),
            ),
          ),
        ],
      ),
    );
  }

  Widget _chartLabel(String label, double? last, Color color) => Padding(
    padding: const EdgeInsets.only(bottom: 4),
    child: Row(
      children: [
        StatusDot(color),
        const SizedBox(width: 6),
        Text(label, style: Theme.of(context).textTheme.labelLarge),
        const Spacer(),
        if (last != null) Text('${last.toStringAsFixed(1)}%', style: Theme.of(context).textTheme.labelLarge),
      ],
    ),
  );
}

class _AlertCard extends StatelessWidget {
  final Alert alert;
  final void Function(Fix) onFix;
  const _AlertCard({required this.alert, required this.onFix});

  @override
  Widget build(BuildContext context) {
    final color = alert.critical ? Colors.red : Colors.orange;
    return Card(
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: color.withValues(alpha: 0.6)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(alert.critical ? Icons.error : Icons.warning_amber, color: color, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(alert.title, style: const TextStyle(fontWeight: FontWeight.w600)),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(alert.detail, style: Theme.of(context).textTheme.bodySmall),
            if (alert.fixes.isNotEmpty)
              Wrap(
                spacing: 8,
                alignment: WrapAlignment.end,
                children: [
                  for (final f in alert.fixes)
                    TextButton.icon(
                      onPressed: () => onFix(f),
                      icon: const Icon(Icons.auto_fix_high, size: 18),
                      label: Text(f.label),
                    ),
                ],
              )
            else
              const SizedBox(height: 6),
          ],
        ),
      ),
    );
  }
}
