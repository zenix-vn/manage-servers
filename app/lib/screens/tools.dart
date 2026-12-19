import 'package:flutter/material.dart';

import '../api.dart';
import '../format.dart';
import '../models.dart';
import '../widgets.dart';

class ToolsTab extends StatelessWidget {
  const ToolsTab({super.key});

  @override
  Widget build(BuildContext context) {
    void open(Widget page) => Navigator.of(context).push(MaterialPageRoute(builder: (_) => page));
    final api = ApiScope.of(context);
    Widget wrap(Widget w) => ApiScope(api: api, child: w);
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
      children: [
        const SectionTitle('Xử lý nhanh'),
        const _ActionsCard(),
        const SectionTitle('Kiểm tra'),
        Card(
          child: Column(
            children: [
              ListTile(
                leading: const Icon(Icons.list_alt),
                title: const Text('Tiến trình'),
                subtitle: const Text('Tiến trình tốn CPU / RAM nhất, dừng tiến trình'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => open(wrap(const ProcessesScreen())),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.pie_chart_outline),
                title: const Text('Dung lượng Docker'),
                subtitle: const Text('Image, build cache có thể dọn'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => open(wrap(const DockerDiskScreen())),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.lock_outline),
                title: const Text('Chứng chỉ SSL'),
                subtitle: const Text('Ngày hết hạn của các tên miền'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => open(wrap(const CertsScreen())),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.shield_outlined),
                title: const Text('Bảo mật (fail2ban)'),
                subtitle: const Text('IP bị chặn, bỏ chặn IP'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => open(wrap(const SecurityScreen())),
              ),
              const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.history),
                title: const Text('Nhật ký thao tác'),
                subtitle: const Text('Các thao tác đã chạy trên server'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => open(wrap(const JobsScreen())),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

// ---------- thao tác hệ thống ----------

class _ActionsCard extends StatefulWidget {
  const _ActionsCard();
  @override
  State<_ActionsCard> createState() => _ActionsCardState();
}

class _ActionsCardState extends State<_ActionsCard> {
  List<SysAction>? actions;
  String? error;

  static const _icons = {
    'drop_caches': Icons.cleaning_services_outlined,
    'swap_reset': Icons.swap_vert,
    'docker_prune': Icons.delete_sweep_outlined,
    'journal_vacuum': Icons.receipt_long_outlined,
    'certbot_renew': Icons.lock_reset,
  };

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (actions == null && error == null) _load();
  }

  Future<void> _load() async {
    try {
      final a = await ApiScope.of(context).actions();
      // Thao tác cần tham số (bỏ chặn IP, dừng tiến trình) nằm ở màn hình riêng.
      if (mounted) setState(() => actions = a.where((e) => e.param.isEmpty).toList());
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    }
  }

  @override
  Widget build(BuildContext context) {
    if (actions == null) {
      return Card(
        child: error != null
            ? ListTile(
                title: Text(error!),
                trailing: IconButton(icon: const Icon(Icons.refresh), onPressed: _load),
              )
            : const Padding(
                padding: EdgeInsets.all(24),
                child: Center(child: CircularProgressIndicator()),
              ),
      );
    }
    final api = ApiScope.of(context);
    return Card(
      child: Column(
        children: [
          for (final (i, a) in actions!.indexed) ...[
            if (i > 0) const Divider(height: 1),
            ListTile(
              leading: Icon(_icons[a.id] ?? Icons.bolt),
              title: Text(a.label),
              subtitle: Text(a.description),
              trailing: const Icon(Icons.play_circle_outline),
              onTap: () => runJob(
                context,
                title: a.label,
                message: a.description,
                danger: a.danger,
                start: () => api.runAction(a.id),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// ---------- màn hình con có tải dữ liệu ----------

/// Khung chung: tải dữ liệu, kéo để làm mới, báo lỗi.
class _Loader<T> extends StatefulWidget {
  final String title;
  final Future<T> Function(Api api) load;
  final Widget Function(BuildContext context, T data, Future<void> Function() reload) builder;
  final List<Widget> Function(Future<void> Function() reload)? actions;
  const _Loader({super.key, required this.title, required this.load, required this.builder, this.actions});
  @override
  State<_Loader<T>> createState() => _LoaderState<T>();
}

class _LoaderState<T> extends State<_Loader<T>> {
  T? data;
  String? error;
  bool loading = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (data == null && error == null && !loading) reload();
  }

  Future<void> reload() async {
    setState(() => loading = true);
    try {
      final d = await widget.load(ApiScope.of(context));
      if (mounted) {
        setState(() {
          data = d;
          error = null;
        });
      }
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(widget.title),
      actions: [
        ...?widget.actions?.call(reload),
        IconButton(icon: const Icon(Icons.refresh), onPressed: loading ? null : reload),
      ],
    ),
    body: Column(
      children: [
        if (loading) const LinearProgressIndicator(minHeight: 2),
        Expanded(
          child: data == null
              ? (error != null ? ErrorView(error!, onRetry: reload) : const SizedBox())
              : RefreshIndicator(onRefresh: reload, child: widget.builder(context, data as T, reload)),
        ),
      ],
    ),
  );
}

class ProcessesScreen extends StatefulWidget {
  const ProcessesScreen({super.key});
  @override
  State<ProcessesScreen> createState() => _ProcessesScreenState();
}

class _ProcessesScreenState extends State<ProcessesScreen> {
  String sort = 'cpu';

  @override
  Widget build(BuildContext context) {
    final api = ApiScope.of(context);
    return _Loader<List<Proc>>(
      key: ValueKey(sort),
      title: 'Tiến trình',
      load: (api) => api.processes(sort),
      actions: (_) => [
        TextButton(
          onPressed: () => setState(() => sort = sort == 'cpu' ? 'mem' : 'cpu'),
          child: Text(sort == 'cpu' ? 'Theo CPU' : 'Theo RAM'),
        ),
      ],
      builder: (context, list, reload) => ListView.separated(
        itemCount: list.length + 1,
        separatorBuilder: (_, _) => const Divider(height: 1),
        itemBuilder: (_, i) {
          if (i == list.length) {
            return Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                'CPU tính theo % một core (như top), đo trong 10 giây gần nhất. Chạm giữ để dừng tiến trình.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            );
          }
          final p = list[i];
          return ListTile(
            dense: true,
            title: Text('${p.name}  ·  ${p.pid}', style: const TextStyle(fontWeight: FontWeight.w500)),
            subtitle: Text('${p.user} · ${p.command}', maxLines: 2, overflow: TextOverflow.ellipsis),
            trailing: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [Text('${p.cpu.toStringAsFixed(1)}%'), Text(bytes(p.rss))],
            ),
            onLongPress: () async {
              final ok = await runJob(
                context,
                title: 'Dừng ${p.name} (${p.pid})',
                message:
                    'Gửi SIGTERM tới tiến trình ${p.pid}?\n\n${p.command}\n\n'
                    'Nếu tiến trình thuộc một container hoặc dịch vụ, nên khởi động lại container/dịch vụ đó thay vì dừng tiến trình.',
                danger: true,
                start: () => api.runAction('kill_process', '${p.pid}'),
              );
              if (ok) reload();
            },
          );
        },
      ),
    );
  }
}

class DockerDiskScreen extends StatelessWidget {
  const DockerDiskScreen({super.key});
  @override
  Widget build(BuildContext context) {
    final api = ApiScope.of(context);
    return _Loader<DockerDF>(
      title: 'Dung lượng Docker',
      load: (api) => api.dockerDF(),
      builder: (context, df, reload) => ListView(
        padding: const EdgeInsets.all(12),
        children: [
          Card(
            child: Column(
              children: [
                ListTile(title: const Text('Tổng image'), trailing: Text('${df.images} · ${bytes(df.imagesSize)}')),
                ListTile(
                  title: const Text('Image không gắn tag (dangling)'),
                  subtitle: const Text('Có thể xoá'),
                  trailing: Text('${df.imagesDangling} · ${bytes(df.danglingSize)}'),
                ),
                ListTile(
                  title: const Text('Build cache'),
                  subtitle: const Text('Có thể xoá'),
                  trailing: Text('${df.buildCacheItems} mục · ${bytes(df.buildCacheSize)}'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            icon: const Icon(Icons.delete_sweep_outlined),
            label: Text('Dọn khoảng ${bytes(df.danglingSize + df.buildCacheSize)}'),
            onPressed: () async {
              final ok = await runJob(
                context,
                title: 'Dọn Docker',
                message:
                    'Xoá image dangling và build cache. Không đụng tới volume, container hay image đang dùng.\n\n'
                    'Lần build tiếp theo sẽ chậm hơn vì không còn cache.',
                start: () => api.runAction('docker_prune'),
              );
              if (ok) reload();
            },
          ),
        ],
      ),
    );
  }
}

class CertsScreen extends StatelessWidget {
  const CertsScreen({super.key});
  @override
  Widget build(BuildContext context) {
    final api = ApiScope.of(context);
    return _Loader<List<Cert>>(
      title: 'Chứng chỉ SSL',
      load: (api) => api.certs(),
      builder: (context, list, reload) => ListView(
        padding: const EdgeInsets.all(8),
        children: [
          for (final c in list)
            Card(
              margin: const EdgeInsets.symmetric(vertical: 3),
              child: ListTile(
                leading: Icon(
                  c.daysLeft < 0 ? Icons.gpp_bad : (c.daysLeft < 14 ? Icons.gpp_maybe : Icons.verified_user),
                  color: c.daysLeft < 0 ? Colors.red : (c.daysLeft < 14 ? Colors.orange : Colors.green),
                ),
                title: Text(c.name),
                subtitle: Text(c.domains.join(', '), maxLines: 2, overflow: TextOverflow.ellipsis),
                trailing: Text(
                  c.daysLeft < 0 ? 'Hết hạn ${-c.daysLeft} ngày' : 'Còn ${c.daysLeft} ngày',
                  style: TextStyle(color: c.daysLeft < 14 ? Colors.red : null),
                ),
              ),
            ),
          Padding(
            padding: const EdgeInsets.all(8),
            child: OutlinedButton.icon(
              icon: const Icon(Icons.lock_reset),
              label: const Text('Chạy certbot renew'),
              onPressed: () async {
                final ok = await runJob(
                  context,
                  title: 'Gia hạn chứng chỉ SSL',
                  message:
                      'Chạy certbot renew cho các chứng chỉ còn dưới 30 ngày. '
                      'Sau khi gia hạn, khởi động lại lshttpd (tab Dịch vụ) để nạp chứng chỉ mới.',
                  start: () => api.runAction('certbot_renew'),
                );
                if (ok) reload();
              },
            ),
          ),
        ],
      ),
    );
  }
}

class SecurityScreen extends StatelessWidget {
  const SecurityScreen({super.key});
  @override
  Widget build(BuildContext context) {
    final api = ApiScope.of(context);
    Future<void> unban(String ip, Future<void> Function() reload) async {
      final ok = await runJob(
        context,
        title: 'Bỏ chặn $ip',
        message: 'Gỡ $ip khỏi mọi jail của fail2ban?',
        start: () => api.runAction('fail2ban_unban', ip),
      );
      if (ok) reload();
    }

    return _Loader<List<Jail>>(
      title: 'Bảo mật',
      load: (api) => api.jails(),
      actions: (reload) => [
        IconButton(
          tooltip: 'Bỏ chặn IP',
          icon: const Icon(Icons.person_remove_outlined),
          onPressed: () async {
            final c = TextEditingController();
            final ip = await showDialog<String>(
              context: context,
              builder: (d) => AlertDialog(
                title: const Text('Bỏ chặn IP'),
                content: TextField(
                  controller: c,
                  autofocus: true,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(hintText: '1.2.3.4'),
                ),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(d), child: const Text('Huỷ')),
                  FilledButton(onPressed: () => Navigator.pop(d, c.text.trim()), child: const Text('Tiếp')),
                ],
              ),
            );
            if (ip != null && ip.isNotEmpty) await unban(ip, reload);
          },
        ),
      ],
      builder: (context, jails, reload) => ListView(
        padding: const EdgeInsets.all(8),
        children: [
          if (jails.isEmpty)
            const Padding(padding: EdgeInsets.all(24), child: Text('Không có jail nào hoặc fail2ban không chạy.')),
          for (final j in jails)
            Card(
              child: ExpansionTile(
                leading: const Icon(Icons.shield_outlined),
                title: Text(j.name),
                subtitle: Text('Đang chặn ${j.banned} · tổng đã chặn ${j.totalBanned} · lần sai ${j.totalFailed}'),
                children: [
                  for (final ip in j.bannedIps.take(200))
                    ListTile(
                      dense: true,
                      title: Text(ip, style: const TextStyle(fontFamily: 'monospace')),
                      trailing: IconButton(
                        icon: const Icon(Icons.lock_open, size: 18),
                        onPressed: () => unban(ip, reload),
                      ),
                    ),
                  if (j.bannedIps.length > 200)
                    Padding(padding: const EdgeInsets.all(12), child: Text('… và ${j.bannedIps.length - 200} IP khác')),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class JobsScreen extends StatelessWidget {
  const JobsScreen({super.key});
  @override
  Widget build(BuildContext context) => _Loader<List<Job>>(
    title: 'Nhật ký thao tác',
    load: (api) => api.jobs(),
    builder: (context, jobs, reload) => jobs.isEmpty
        ? ListView(
            children: const [
              Padding(
                padding: EdgeInsets.all(32),
                child: Center(child: Text('Chưa có thao tác nào')),
              ),
            ],
          )
        : ListView.separated(
            itemCount: jobs.length,
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (_, i) {
              final j = jobs[i];
              return ExpansionTile(
                leading: j.running
                    ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : Icon(j.ok ? Icons.check_circle : Icons.error, color: j.ok ? Colors.green : Colors.red),
                title: Text(j.label),
                subtitle: Text('${ago(j.started)} · ${j.by}'),
                childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                expandedAlignment: Alignment.centerLeft,
                children: [
                  SelectableText(
                    j.output.isEmpty ? '(không có output)' : j.output,
                    style: const TextStyle(fontFamily: 'monospace', fontSize: 11.5),
                  ),
                ],
              );
            },
          ),
  );
}
