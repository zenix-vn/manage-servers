import 'package:flutter/material.dart';

String bytes(num b) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var v = b.toDouble();
  var i = 0;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i++;
  }
  return '${v.toStringAsFixed(v >= 100 || i == 0 ? 0 : 1)} ${units[i]}';
}

String rate(num b) => '${bytes(b)}/s';

String duration(num seconds) {
  final s = seconds.toInt();
  final d = s ~/ 86400, h = (s % 86400) ~/ 3600, m = (s % 3600) ~/ 60;
  if (d > 0) return '$d ngày $h giờ';
  if (h > 0) return '$h giờ $m phút';
  return '$m phút';
}

String ago(int unix) {
  final diff = DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(unix * 1000));
  if (diff.inMinutes < 1) return 'vừa xong';
  if (diff.inHours < 1) return '${diff.inMinutes} phút trước';
  if (diff.inDays < 1) return '${diff.inHours} giờ trước';
  return '${diff.inDays} ngày trước';
}

String hhmm(int unix) {
  final t = DateTime.fromMillisecondsSinceEpoch(unix * 1000);
  return '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
}

/// Màu theo mức sử dụng (%): xanh < warn ≤ vàng < crit ≤ đỏ.
Color levelColor(BuildContext context, double pct, {double warn = 75, double crit = 90}) {
  if (pct >= crit) return Colors.red.shade400;
  if (pct >= warn) return Colors.orange.shade400;
  return Theme.of(context).colorScheme.primary;
}
