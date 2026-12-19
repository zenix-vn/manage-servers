import 'package:flutter/material.dart';

import '../api.dart';
import '../store.dart';
import '../widgets.dart';
import 'containers.dart';
import 'overview.dart';
import 'services.dart';
import 'tools.dart';

class HomeScreen extends StatefulWidget {
  final ServerProfile server;
  const HomeScreen({super.key, required this.server});
  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  late final Api api = Api(widget.server);
  int tab = 0;

  @override
  void dispose() {
    api.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pages = [
      OverviewTab(onOpenTab: (i) => setState(() => tab = i)),
      const ContainersTab(),
      const ServicesTab(),
      const ToolsTab(),
    ];
    return ApiScope(
      api: api,
      child: Scaffold(
        appBar: AppBar(
          title: Text(widget.server.name),
          actions: [
            IconButton(
              tooltip: 'Đổi server',
              icon: const Icon(Icons.swap_horiz),
              onPressed: () => Navigator.of(context).pop(),
            ),
          ],
        ),
        // Giữ trạng thái từng tab; tab ẩn ngừng tự làm mới (xem TickerMode trong mỗi tab).
        body: IndexedStack(
          index: tab,
          children: [for (var i = 0; i < pages.length; i++) TickerMode(enabled: i == tab, child: pages[i])],
        ),
        bottomNavigationBar: NavigationBar(
          selectedIndex: tab,
          onDestinationSelected: (i) => setState(() => tab = i),
          destinations: const [
            NavigationDestination(
              icon: Icon(Icons.speed_outlined),
              selectedIcon: Icon(Icons.speed),
              label: 'Tổng quan',
            ),
            NavigationDestination(
              icon: Icon(Icons.view_in_ar_outlined),
              selectedIcon: Icon(Icons.view_in_ar),
              label: 'Container',
            ),
            NavigationDestination(
              icon: Icon(Icons.settings_suggest_outlined),
              selectedIcon: Icon(Icons.settings_suggest),
              label: 'Dịch vụ',
            ),
            NavigationDestination(icon: Icon(Icons.build_outlined), selectedIcon: Icon(Icons.build), label: 'Công cụ'),
          ],
        ),
      ),
    );
  }
}
