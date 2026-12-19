import 'package:flutter/material.dart';

import '../api.dart';
import '../store.dart';
import 'home.dart';

class ServersScreen extends StatefulWidget {
  const ServersScreen({super.key});
  @override
  State<ServersScreen> createState() => _ServersScreenState();
}

class _ServersScreenState extends State<ServersScreen> {
  List<ServerProfile>? servers;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final s = await ServerStore.load();
    if (!mounted) return;
    setState(() => servers = s);
    // Chỉ có một server: vào thẳng.
    if (s.length == 1 && Navigator.of(context).canPop() == false && _firstLoad) {
      _firstLoad = false;
      _open(s.first);
    }
  }

  bool _firstLoad = true;

  void _open(ServerProfile s) {
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => HomeScreen(server: s)));
  }

  Future<void> _edit([ServerProfile? s]) async {
    final result = await Navigator.of(
      context,
    ).push<ServerProfile>(MaterialPageRoute(builder: (_) => ServerForm(initial: s), fullscreenDialog: true));
    if (result == null) return;
    final list = [...?servers];
    final i = list.indexWhere((e) => e.id == result.id);
    if (i >= 0) {
      list[i] = result;
    } else {
      list.add(result);
    }
    await ServerStore.save(list);
    setState(() => servers = list);
  }

  Future<void> _delete(ServerProfile s) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Xoá ${s.name}?'),
        content: const Text('Chỉ xoá khỏi app, không ảnh hưởng tới server.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Huỷ')),
          FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Xoá')),
        ],
      ),
    );
    if (ok != true) return;
    final list = servers!.where((e) => e.id != s.id).toList();
    await ServerStore.save(list);
    setState(() => servers = list);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Zenix Ops')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _edit(),
        icon: const Icon(Icons.add),
        label: const Text('Thêm server'),
      ),
      body: servers == null
          ? const Center(child: CircularProgressIndicator())
          : servers!.isEmpty
          ? Center(
              child: Padding(
                padding: const EdgeInsets.all(32),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.dns_outlined, size: 64, color: Theme.of(context).colorScheme.primary),
                    const SizedBox(height: 16),
                    const Text('Chưa có server nào', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 8),
                    const Text(
                      'Cài zenix-agent lên server, rồi thêm địa chỉ và token ở đây.',
                      textAlign: TextAlign.center,
                    ),
                  ],
                ),
              ),
            )
          : ListView(
              padding: const EdgeInsets.all(12),
              children: [
                for (final s in servers!)
                  Card(
                    child: ListTile(
                      leading: const CircleAvatar(child: Icon(Icons.dns)),
                      title: Text(s.name),
                      subtitle: Text(s.url),
                      onTap: () => _open(s),
                      trailing: PopupMenuButton<String>(
                        onSelected: (v) => v == 'edit' ? _edit(s) : _delete(s),
                        itemBuilder: (_) => const [
                          PopupMenuItem(value: 'edit', child: Text('Sửa')),
                          PopupMenuItem(value: 'delete', child: Text('Xoá')),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
    );
  }
}

class ServerForm extends StatefulWidget {
  final ServerProfile? initial;
  const ServerForm({super.key, this.initial});
  @override
  State<ServerForm> createState() => _ServerFormState();
}

class _ServerFormState extends State<ServerForm> {
  final form = GlobalKey<FormState>();
  late final name = TextEditingController(text: widget.initial?.name ?? 'zenix-server');
  late final url = TextEditingController(text: widget.initial?.url ?? 'https://');
  late final token = TextEditingController(text: widget.initial?.token ?? '');
  bool testing = false, showToken = false;
  String? status;
  bool statusOk = false;

  ServerProfile _profile() => ServerProfile(
    id: widget.initial?.id ?? DateTime.now().microsecondsSinceEpoch.toString(),
    name: name.text.trim(),
    url: url.text.trim().replaceAll(RegExp(r'/+$'), ''),
    token: token.text.trim(),
  );

  Future<void> _test() async {
    if (!form.currentState!.validate()) return;
    setState(() {
      testing = true;
      status = null;
    });
    final api = Api(_profile());
    try {
      await api.overview();
      setState(() {
        status = 'Kết nối thành công';
        statusOk = true;
      });
    } catch (e) {
      setState(() {
        status = e.toString();
        statusOk = false;
      });
    } finally {
      api.close();
      if (mounted) setState(() => testing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.initial == null ? 'Thêm server' : 'Sửa server'),
        actions: [
          TextButton(
            onPressed: () {
              if (form.currentState!.validate()) Navigator.pop(context, _profile());
            },
            child: const Text('Lưu'),
          ),
        ],
      ),
      body: Form(
        key: form,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            TextFormField(
              controller: name,
              decoration: const InputDecoration(labelText: 'Tên hiển thị', border: OutlineInputBorder()),
              validator: (v) => (v ?? '').trim().isEmpty ? 'Nhập tên' : null,
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: url,
              keyboardType: TextInputType.url,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: 'Địa chỉ agent',
                hintText: 'https://ops.zenix.vn',
                border: OutlineInputBorder(),
              ),
              validator: (v) {
                final u = Uri.tryParse((v ?? '').trim());
                if (u == null || !u.hasScheme || u.host.isEmpty) return 'Địa chỉ không hợp lệ';
                if (u.scheme != 'https' && u.scheme != 'http') return 'Phải bắt đầu bằng https://';
                return null;
              },
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: token,
              obscureText: !showToken,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                labelText: 'Token',
                helperText: 'Lấy bằng: cat /etc/zenix-agent/token',
                border: const OutlineInputBorder(),
                suffixIcon: IconButton(
                  icon: Icon(showToken ? Icons.visibility_off : Icons.visibility),
                  onPressed: () => setState(() => showToken = !showToken),
                ),
              ),
              validator: (v) => (v ?? '').trim().length < 24 ? 'Token quá ngắn' : null,
            ),
            const SizedBox(height: 24),
            OutlinedButton.icon(
              onPressed: testing ? null : _test,
              icon: testing
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.wifi_tethering),
              label: const Text('Kiểm tra kết nối'),
            ),
            if (status != null) ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  Icon(statusOk ? Icons.check_circle : Icons.error, color: statusOk ? Colors.green : Colors.red),
                  const SizedBox(width: 8),
                  Expanded(child: Text(status!)),
                ],
              ),
            ],
            if (url.text.startsWith('http://')) ...[
              const SizedBox(height: 12),
              const Text(
                'Lưu ý: http:// gửi token không mã hoá. Chỉ dùng qua VPN.',
                style: TextStyle(color: Colors.orange),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
