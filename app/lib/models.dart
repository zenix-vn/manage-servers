// Dữ liệu trả về từ zenix-agent.

double _d(dynamic v) => v == null ? 0 : (v as num).toDouble();
int _i(dynamic v) => v == null ? 0 : (v as num).toInt();
String _s(dynamic v) => v?.toString() ?? '';

class Disk {
  final String mount, device, fstype;
  final int total, used, free;
  final double usedPct;
  Disk.fromJson(Map<String, dynamic> j)
    : mount = _s(j['mount']),
      device = _s(j['device']),
      fstype = _s(j['fstype']),
      total = _i(j['total']),
      used = _i(j['used']),
      free = _i(j['free']),
      usedPct = _d(j['used_pct']);
}

class HostInfo {
  final String hostname, os, kernel;
  final int cores, memTotal, memUsed, memAvailable, swapTotal, swapUsed, procs;
  final double uptime, cpu, memPct, swapPct, rxRate, txRate;
  final List<double> load;
  final List<Disk> disks;
  HostInfo.fromJson(Map<String, dynamic> j)
    : hostname = _s(j['hostname']),
      os = _s(j['os']),
      kernel = _s(j['kernel']),
      cores = _i(j['cores']),
      uptime = _d(j['uptime']),
      cpu = _d(j['cpu']),
      load = ((j['load'] as List?) ?? const [0, 0, 0]).map(_d).toList(),
      memTotal = _i(j['mem_total']),
      memUsed = _i(j['mem_used']),
      memAvailable = _i(j['mem_available']),
      memPct = _d(j['mem_pct']),
      swapTotal = _i(j['swap_total']),
      swapUsed = _i(j['swap_used']),
      swapPct = _d(j['swap_pct']),
      rxRate = _d(j['rx_rate']),
      txRate = _d(j['tx_rate']),
      procs = _i(j['procs']),
      disks = ((j['disks'] as List?) ?? const []).map((e) => Disk.fromJson(e)).toList();
}

class Sample {
  final int t;
  final double cpu, mem, swap, load1, rx, tx;
  Sample.fromJson(Map<String, dynamic> j)
    : t = _i(j['t']),
      cpu = _d(j['cpu']),
      mem = _d(j['mem']),
      swap = _d(j['swap']),
      load1 = _d(j['load1']),
      rx = _d(j['rx']),
      tx = _d(j['tx']);
}

class Fix {
  final String kind, target, action, label;
  Fix.fromJson(Map<String, dynamic> j)
    : kind = _s(j['kind']),
      target = _s(j['target']),
      action = _s(j['action']),
      label = _s(j['label']);
}

class Alert {
  final String id, level, title, detail;
  final List<Fix> fixes;
  bool get critical => level == 'critical';
  Alert.fromJson(Map<String, dynamic> j)
    : id = _s(j['id']),
      level = _s(j['level']),
      title = _s(j['title']),
      detail = _s(j['detail']),
      fixes = ((j['fixes'] as List?) ?? const []).map((e) => Fix.fromJson(e)).toList();
}

class Overview {
  final String serverName;
  final HostInfo host;
  final List<Alert> alerts;
  final Map<String, int> containers;
  final List<Sample> history;
  Overview.fromJson(Map<String, dynamic> j)
    : serverName = _s(j['server_name']),
      host = HostInfo.fromJson(j['host']),
      alerts = ((j['alerts'] as List?) ?? const []).map((e) => Alert.fromJson(e)).toList(),
      containers = ((j['containers'] as Map?) ?? const {}).map((k, v) => MapEntry(k.toString(), _i(v))),
      history = ((j['history'] as List?) ?? const []).map((e) => Sample.fromJson(e)).toList();
}

class DockerContainer {
  final String id, name, image, project, state, status, health;
  final double cpu;
  final int memUsage, memLimit, created;
  final bool ignored;
  bool get running => state == 'running';
  bool get problem =>
      !ignored &&
      (health == 'unhealthy' ||
          state == 'restarting' ||
          state == 'dead' ||
          (state == 'exited' && !status.startsWith('Exited (0)')));
  DockerContainer.fromJson(Map<String, dynamic> j)
    : id = _s(j['id']),
      name = _s(j['name']),
      image = _s(j['image']),
      project = _s(j['project']),
      state = _s(j['state']),
      status = _s(j['status']),
      health = _s(j['health']),
      cpu = _d(j['cpu']),
      memUsage = _i(j['mem_usage']),
      memLimit = _i(j['mem_limit']),
      created = _i(j['created']),
      ignored = j['ignored'] == true;
}

class Service {
  final String name, description, active, sub, since;
  final int mainPid, memory;
  final bool restartable, exists;
  bool get ok => active == 'active';
  Service.fromJson(Map<String, dynamic> j)
    : name = _s(j['name']),
      description = _s(j['description']),
      active = _s(j['active']),
      sub = _s(j['sub']),
      since = _s(j['since']),
      mainPid = _i(j['main_pid']),
      memory = _i(j['memory']),
      restartable = j['restartable'] == true,
      exists = j['exists'] == true;
}

class Proc {
  final int pid, rss;
  final String user, name, command;
  final double cpu;
  Proc.fromJson(Map<String, dynamic> j)
    : pid = _i(j['pid']),
      rss = _i(j['rss']),
      user = _s(j['user']),
      name = _s(j['name']),
      command = _s(j['command']),
      cpu = _d(j['cpu']);
}

class Cert {
  final String name, issuer;
  final List<String> domains;
  final int notAfter, daysLeft;
  Cert.fromJson(Map<String, dynamic> j)
    : name = _s(j['name']),
      issuer = _s(j['issuer']),
      domains = ((j['domains'] as List?) ?? const []).map(_s).toList(),
      notAfter = _i(j['not_after']),
      daysLeft = _i(j['days_left']);
}

class Jail {
  final String name;
  final int banned, totalBanned, totalFailed;
  final List<String> bannedIps;
  Jail.fromJson(Map<String, dynamic> j)
    : name = _s(j['name']),
      banned = _i(j['banned']),
      totalBanned = _i(j['total_banned']),
      totalFailed = _i(j['total_failed']),
      bannedIps = ((j['banned_ips'] as List?) ?? const []).map(_s).toList();
}

class SysAction {
  final String id, label, description, param;
  final bool danger;
  SysAction.fromJson(Map<String, dynamic> j)
    : id = _s(j['id']),
      label = _s(j['label']),
      description = _s(j['description']),
      param = _s(j['param']),
      danger = j['danger'] == true;
}

class Job {
  final String id, kind, target, action, param, label, status, output, by;
  final int started, finished;
  bool get running => status == 'running';
  bool get ok => status == 'ok';
  Job.fromJson(Map<String, dynamic> j)
    : id = _s(j['id']),
      kind = _s(j['kind']),
      target = _s(j['target']),
      action = _s(j['action']),
      param = _s(j['param']),
      label = _s(j['label']),
      status = _s(j['status']),
      output = _s(j['output']),
      by = _s(j['by']),
      started = _i(j['started']),
      finished = _i(j['finished']);
}

class DockerDF {
  final int images, imagesSize, imagesDangling, danglingSize, buildCacheSize, buildCacheItems;
  DockerDF.fromJson(Map<String, dynamic> j)
    : images = _i(j['images']),
      imagesSize = _i(j['images_size']),
      imagesDangling = _i(j['images_dangling']),
      danglingSize = _i(j['dangling_size']),
      buildCacheSize = _i(j['build_cache_size']),
      buildCacheItems = _i(j['build_cache_items']);
}
