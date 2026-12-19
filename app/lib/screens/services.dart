import 'package:flutter/material.dart';

import '../api.dart';
import '../format.dart';
import '../models.dart';
import '../widgets.dart';
import 'overview.dart';

class ServicesTab extends StatefulWidget {
  const ServicesTab({super.key});
  @override
  State<ServicesTab> createState() => _ServicesTabState();
}

class _ServicesTabState extends State<ServicesTab> with AutoRefresh {
  List<Service>? list;
  String? error;

  @override
  Duration get interval => const Duration(seconds: 15);
  Api get api => ApiScope.of(context);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (list == null && error == null) {
      refresh();
      startAutoRefresh();
    }
  }

  @override
  Future<void> refresh() async {
    try {
      final l = await api.services();
      if (!mounted) return;
      setState(() {
        list = l;
        error = null;
      });
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    }
  }

  Color _color(Service s) {
    if (!s.exists) return Colors.grey;
    if (s.ok) return Colors.green;
    if (s.active == 'activating' || s.active == 'reloading') return Colors.orange;
    return Colors.red;
  }

  @override
  Widget build(BuildContext context) {
    if (list == null) {
      return error != null ? ErrorView(error!, onRetry: refresh) : const Center(child: CircularProgressIndicator());
    }
    final sorted = [...list!]
      ..sort((a, b) {
        if (a.ok != b.ok) return a.ok ? 1 : -1;
        return a.name.compareTo(b.name);
      });
    return RefreshIndicator(
      onRefresh: refresh,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(8, 8, 8, 24),
        children: [
          for (final s in sorted)
            Card(
              margin: const EdgeInsets.symmetric(vertical: 3),
              child: ListTile(
                leading: StatusDot(_color(s)),
                minLeadingWidth: 10,
                title: Row(
                  children: [
                    Flexible(
                      child: Text(s.name, style: const TextStyle(fontWeight: FontWeight.w500)),
                    ),
                    if (!s.restartable) ...[
                      const SizedBox(width: 6),
                      const Tooltip(message: 'Chỉ xem', child: Icon(Icons.lock_outline, size: 14)),
                    ],
                  ],
                ),
                subtitle: Text(
                  !s.exists
                      ? 'Không có trên server'
                      : '${s.active} (${s.sub})${s.memory > 0 ? ' · ${bytes(s.memory)}' : ''}\n${s.description}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                isThreeLine: s.exists,
                trailing: PopupMenuButton<String>(
                  onSelected: (v) => v == 'logs' ? _logs(s) : _restart(s),
                  itemBuilder: (_) => [
                    const PopupMenuItem(value: 'logs', child: Text('Xem log')),
                    if (s.restartable && s.exists) const PopupMenuItem(value: 'restart', child: Text('Khởi động lại')),
                  ],
                ),
                onTap: () => _logs(s),
              ),
            ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text(
              'Dịch vụ có biểu tượng khoá chỉ được xem. Danh sách cấu hình trong /etc/zenix-agent/config.json.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
        ],
      ),
    );
  }

  void _logs(Service s) => Navigator.of(context).push(
    MaterialPageRoute(
      builder: (_) => LogScreen(title: s.name, load: (n) => api.serviceLogs(s.name, n)),
    ),
  );

  Future<void> _restart(Service s) async {
    final ok = await runJob(
      context,
      title: 'Khởi động lại ${s.name}',
      message: 'Khởi động lại dịch vụ ${s.name}? Dịch vụ sẽ gián đoạn vài giây.',
      start: () => api.serviceRestart(s.name),
    );
    if (ok) refresh();
  }
}
