import 'package:flutter/material.dart';

import '../api.dart';
import '../format.dart';
import '../models.dart';
import '../widgets.dart';
import 'overview.dart';

enum _Filter { all, problem, running, stopped }

enum _Sort { name, cpu, mem }

class ContainersTab extends StatefulWidget {
  const ContainersTab({super.key});
  @override
  State<ContainersTab> createState() => _ContainersTabState();
}

class _ContainersTabState extends State<ContainersTab> with AutoRefresh {
  List<DockerContainer>? list;
  String? error;
  String query = '';
  _Filter filter = _Filter.all;
  _Sort sort = _Sort.name;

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
      final l = await api.containers();
      if (mounted) {
        setState(() {
          list = l;
          error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    }
  }

  List<DockerContainer> get _visible {
    final q = query.toLowerCase();
    final out = list!.where((c) {
      if (q.isNotEmpty &&
          !c.name.toLowerCase().contains(q) &&
          !c.image.toLowerCase().contains(q) &&
          !c.project.toLowerCase().contains(q)) {
        return false;
      }
      return switch (filter) {
        _Filter.all => true,
        _Filter.problem => c.problem,
        _Filter.running => c.running,
        _Filter.stopped => !c.running,
      };
    }).toList();
    switch (sort) {
      case _Sort.cpu:
        out.sort((a, b) => b.cpu.compareTo(a.cpu));
      case _Sort.mem:
        out.sort((a, b) => b.memUsage.compareTo(a.memUsage));
      case _Sort.name:
        out.sort((a, b) {
          if (a.problem != b.problem) return a.problem ? -1 : 1;
          return a.name.compareTo(b.name);
        });
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    if (list == null) {
      return error != null ? ErrorView(error!, onRetry: refresh) : const Center(child: CircularProgressIndicator());
    }
    final visible = _visible;
    final problems = list!.where((c) => c.problem).length;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  decoration: const InputDecoration(
                    hintText: 'Tìm container, image, project',
                    prefixIcon: Icon(Icons.search),
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                  onChanged: (v) => setState(() => query = v),
                ),
              ),
              PopupMenuButton<_Sort>(
                tooltip: 'Sắp xếp',
                icon: const Icon(Icons.sort),
                onSelected: (v) => setState(() => sort = v),
                itemBuilder: (_) => [
                  CheckedPopupMenuItem(value: _Sort.name, checked: sort == _Sort.name, child: const Text('Theo tên')),
                  CheckedPopupMenuItem(value: _Sort.cpu, checked: sort == _Sort.cpu, child: const Text('CPU cao nhất')),
                  CheckedPopupMenuItem(value: _Sort.mem, checked: sort == _Sort.mem, child: const Text('RAM cao nhất')),
                ],
              ),
            ],
          ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          child: Row(
            children: [
              for (final f in _Filter.values)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text(switch (f) {
                      _Filter.all => 'Tất cả (${list!.length})',
                      _Filter.problem => 'Có vấn đề ($problems)',
                      _Filter.running => 'Đang chạy',
                      _Filter.stopped => 'Đã dừng',
                    }),
                    selected: filter == f,
                    onSelected: (_) => setState(() => filter = f),
                  ),
                ),
            ],
          ),
        ),
        Expanded(
          child: RefreshIndicator(
            onRefresh: refresh,
            child: visible.isEmpty
                ? ListView(
                    children: const [
                      SizedBox(height: 120),
                      Center(child: Text('Không có container nào')),
                    ],
                  )
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(8, 0, 8, 24),
                    itemCount: visible.length,
                    itemBuilder: (_, i) => _tile(visible[i]),
                  ),
          ),
        ),
      ],
    );
  }

  Color _color(DockerContainer c) {
    if (c.problem) return Colors.red;
    if (!c.running) return Colors.grey;
    if (c.health == 'starting') return Colors.orange;
    return Colors.green;
  }

  Widget _tile(DockerContainer c) => Card(
    margin: const EdgeInsets.symmetric(vertical: 3),
    child: ListTile(
      leading: StatusDot(_color(c)),
      minLeadingWidth: 10,
      title: Text(c.name, style: const TextStyle(fontWeight: FontWeight.w500)),
      subtitle: Text(c.status, maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: c.running
          ? Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  '${c.cpu.toStringAsFixed(1)}%',
                  style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()]),
                ),
                Text(bytes(c.memUsage), style: Theme.of(context).textTheme.bodySmall),
              ],
            )
          : null,
      onTap: () => _details(c),
    ),
  );

  void _details(DockerContainer c) {
    showModalBottomSheet(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (sheet) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  StatusDot(_color(c)),
                  const SizedBox(width: 10),
                  Expanded(child: Text(c.name, style: Theme.of(context).textTheme.titleLarge)),
                ],
              ),
              const SizedBox(height: 12),
              _kv('Trạng thái', c.status),
              _kv('Image', c.image),
              if (c.project.isNotEmpty) _kv('Compose project', c.project),
              _kv('ID', c.id),
              if (c.running) ...[
                _kv('CPU', '${c.cpu.toStringAsFixed(1)}%'),
                _kv('RAM', c.memLimit > 0 ? '${bytes(c.memUsage)} / ${bytes(c.memLimit)}' : bytes(c.memUsage)),
              ],
              const SizedBox(height: 16),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  FilledButton.tonalIcon(
                    icon: const Icon(Icons.article_outlined),
                    label: const Text('Xem log'),
                    onPressed: () {
                      Navigator.pop(sheet);
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => LogScreen(title: c.name, load: (n) => api.containerLogs(c.name, n)),
                        ),
                      );
                    },
                  ),
                  if (c.running)
                    FilledButton.tonalIcon(
                      icon: const Icon(Icons.restart_alt),
                      label: const Text('Khởi động lại'),
                      onPressed: () => _act(sheet, c, 'restart', 'Khởi động lại'),
                    )
                  else
                    FilledButton.icon(
                      icon: const Icon(Icons.play_arrow),
                      label: const Text('Khởi động'),
                      onPressed: () => _act(sheet, c, 'start', 'Khởi động'),
                    ),
                  if (c.running)
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(foregroundColor: Colors.red),
                      icon: const Icon(Icons.stop),
                      label: const Text('Dừng'),
                      onPressed: () => _act(sheet, c, 'stop', 'Dừng', danger: true),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _act(BuildContext sheet, DockerContainer c, String action, String label, {bool danger = false}) async {
    Navigator.pop(sheet);
    final ok = await runJob(
      context,
      title: '$label ${c.name}',
      message: danger
          ? 'Dừng container ${c.name}? Dịch vụ trong container sẽ ngừng phục vụ cho tới khi được khởi động lại.'
          : '$label container ${c.name}?',
      danger: danger,
      start: () => api.containerAction(c.name, action),
    );
    if (ok) refresh();
  }

  Widget _kv(String k, String v) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 3),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(width: 130, child: Text(k, style: Theme.of(context).textTheme.bodySmall)),
        Expanded(child: SelectableText(v)),
      ],
    ),
  );
}
