import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class ServerProfile {
  final String id, name, url, token;
  ServerProfile({required this.id, required this.name, required this.url, required this.token});

  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'url': url, 'token': token};
  factory ServerProfile.fromJson(Map<String, dynamic> j) =>
      ServerProfile(id: j['id'], name: j['name'], url: j['url'], token: j['token']);
}

/// Danh sách server lưu trong Keychain (iOS) / Keystore (Android), vì có chứa token.
class ServerStore {
  static const _key = 'servers';
  static const _storage = FlutterSecureStorage();

  static Future<List<ServerProfile>> load() async {
    final raw = await _storage.read(key: _key);
    if (raw == null || raw.isEmpty) return [];
    return (jsonDecode(raw) as List).map((e) => ServerProfile.fromJson(e)).toList();
  }

  static Future<void> save(List<ServerProfile> list) =>
      _storage.write(key: _key, value: jsonEncode(list.map((e) => e.toJson()).toList()));
}
