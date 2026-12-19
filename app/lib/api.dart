import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

import 'models.dart';
import 'store.dart';

class ApiException implements Exception {
  final String message;
  final int? status;
  ApiException(this.message, [this.status]);
  @override
  String toString() => message;
}

class Api {
  final ServerProfile server;
  final http.Client _c = http.Client();
  Api(this.server);

  Uri _u(String path, [Map<String, String>? q]) {
    final base = server.url.endsWith('/') ? server.url.substring(0, server.url.length - 1) : server.url;
    return Uri.parse('$base$path').replace(queryParameters: q);
  }

  Map<String, String> get _h => {'Authorization': 'Bearer ${server.token}', 'Content-Type': 'application/json'};

  Future<dynamic> _send(Future<http.Response> Function() req) async {
    http.Response r;
    try {
      r = await req().timeout(const Duration(seconds: 30));
    } on TimeoutException {
      throw ApiException('Hết thời gian chờ server');
    } catch (e) {
      throw ApiException('Không kết nối được: $e');
    }
    dynamic body;
    try {
      body = jsonDecode(utf8.decode(r.bodyBytes));
    } catch (_) {
      throw ApiException('Phản hồi không hợp lệ (HTTP ${r.statusCode})', r.statusCode);
    }
    if (r.statusCode >= 400) {
      final msg = body is Map && body['error'] != null ? body['error'].toString() : 'HTTP ${r.statusCode}';
      throw ApiException(msg, r.statusCode);
    }
    return body;
  }

  Future<dynamic> get(String path, [Map<String, String>? q]) => _send(() => _c.get(_u(path, q), headers: _h));
  Future<dynamic> post(String path, [Map<String, dynamic>? body]) =>
      _send(() => _c.post(_u(path), headers: _h, body: jsonEncode(body ?? {})));

  Future<void> health() => _send(() => _c.get(_u('/api/health')));
  Future<Overview> overview() async => Overview.fromJson(await get('/api/overview'));
  Future<List<Sample>> history(int minutes) async =>
      (await get('/api/history', {'minutes': '$minutes', 'points': '120'}) as List)
          .map((e) => Sample.fromJson(e))
          .toList();
  Future<List<DockerContainer>> containers() async =>
      (await get('/api/containers') as List).map((e) => DockerContainer.fromJson(e)).toList();
  Future<String> containerLogs(String name, int tail) async =>
      (await get('/api/containers/${Uri.encodeComponent(name)}/logs', {'tail': '$tail'}))['logs'] as String;
  Future<Job> containerAction(String name, String action) async =>
      Job.fromJson(await post('/api/containers/${Uri.encodeComponent(name)}/$action'));
  Future<List<Service>> services() async =>
      (await get('/api/services') as List).map((e) => Service.fromJson(e)).toList();
  Future<String> serviceLogs(String name, int lines) async =>
      (await get('/api/services/${Uri.encodeComponent(name)}/logs', {'lines': '$lines'}))['logs'] as String;
  Future<Job> serviceRestart(String name) async =>
      Job.fromJson(await post('/api/services/${Uri.encodeComponent(name)}/restart'));
  Future<List<Proc>> processes(String sort) async =>
      (await get('/api/processes', {'limit': '25', 'sort': sort}) as List).map((e) => Proc.fromJson(e)).toList();
  Future<List<Cert>> certs() async => (await get('/api/certs') as List).map((e) => Cert.fromJson(e)).toList();
  Future<List<Jail>> jails() async =>
      (((await get('/api/security'))['jails'] as List?) ?? const []).map((e) => Jail.fromJson(e)).toList();
  Future<DockerDF> dockerDF() async => DockerDF.fromJson(await get('/api/docker/df'));
  Future<List<SysAction>> actions() async =>
      (await get('/api/actions') as List).map((e) => SysAction.fromJson(e)).toList();
  Future<Job> runAction(String id, [String? param]) async =>
      Job.fromJson(await post('/api/actions/$id', {'param': ?param}));
  Future<Job> job(String id) async => Job.fromJson(await get('/api/jobs/$id'));
  Future<List<Job>> jobs() async =>
      (await get('/api/jobs', {'limit': '50'}) as List).map((e) => Job.fromJson(e)).toList();

  /// Chạy một Fix (gợi ý từ cảnh báo).
  Future<Job> runFix(Fix f) {
    switch (f.kind) {
      case 'container':
        return containerAction(f.target, f.action);
      case 'service':
        return serviceRestart(f.target);
      default:
        return runAction(f.target);
    }
  }

  void close() => _c.close();
}
