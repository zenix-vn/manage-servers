import 'package:flutter/material.dart';

import 'screens/servers.dart';

void main() => runApp(const ZenixOpsApp());

class ZenixOpsApp extends StatelessWidget {
  const ZenixOpsApp({super.key});

  @override
  Widget build(BuildContext context) {
    ThemeData theme(Brightness b) => ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2563EB), brightness: b),
      cardTheme: const CardThemeData(margin: EdgeInsets.symmetric(vertical: 4), elevation: 0),
    );
    return MaterialApp(
      title: 'Zenix Ops',
      debugShowCheckedModeBanner: false,
      theme: theme(Brightness.light),
      darkTheme: theme(Brightness.dark),
      home: const ServersScreen(),
    );
  }
}
