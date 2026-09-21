import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'net_host.dart';
import 'net_internal.dart';
import 'net_ssh.dart';

// ---------------------------------------------------------------------------
// Dispatch
// ---------------------------------------------------------------------------

typedef _Tool = Future<void> Function(List<String> argv, NetHost host);

final Map<String, _Tool> _tools = <String, _Tool>{
  'curl': _curl,
  'wget': _wget,
  'dig': _dig,
  'nslookup': _nslookup,
  'host': _nslookup,
  'nc': _nc,
  'netcat': _nc,
  'telnet': _telnet,
  'ping': _ping,
  'traceroute': _traceroute,
  'tracert': _traceroute,
  'ssh': sshCommand,
  'sftp': sftpCommand,
  'scp': scpCommand,
};

/// True when [command] is one of the built-in network tools.
bool isNetworkCommand(String command) {
  final argv = tokenize(command);
  if (argv.isEmpty) return false;
  return _tools.containsKey(argv.first.toLowerCase());
}

/// Runs a network tool. Returns false when [command] is not one of ours, so the
/// shell backend can fall through to its normal command execution.
Future<bool> runNetworkCommand(String command, NetHost host) async {
  final argv = tokenize(command);
  if (argv.isEmpty) return false;

  final tool = argv.first.toLowerCase();
  final handler = _tools[tool];
  if (handler == null) return false;

  try {
    await handler(argv.sublist(1), host);
  } on UsageException catch (error) {
    host.errLine(error.message);
  } on SocketException catch (error) {
    host.errLine('$tool: 网络错误 — ${error.message}');
  } on HttpException catch (error) {
    host.errLine('$tool: ${error.message}');
  } catch (error) {
    host.errLine('$tool: $error');
  }
  return true;
}

// ---------------------------------------------------------------------------
// curl
// ---------------------------------------------------------------------------

const String _curlUsage = '''
用法: curl [选项] <url>

  -X, --request <方法>     指定请求方法（GET / POST / PUT / DELETE ...）
  -H, --header "名称: 值"  添加请求头，可重复
  -d, --data <数据>        请求体；隐含把方法切换为 POST
  -I, --head               只取响应头
  -o, --output <文件>      把响应体写入文件
  -L, --location           跟随重定向（默认开启）
      --no-location        不跟随重定向
  -u, --user <用户:密码>   HTTP Basic 认证
  -m, --max-time <秒>      整个请求的超时时间（默认 30）
  -k, --insecure           跳过 TLS 证书校验
  -s, --silent             只输出响应体
  -v, --verbose            打印请求与响应头

示例: curl -v https://example.com
      curl -X POST -H "Content-Type: application/json" -d '{"a":1}' https://httpbin.org/post
''';

Future<void> _curl(List<String> argv, NetHost host) async {
  if (argv.isEmpty || argv.first == '-h' || argv.first == '--help') {
    host.out(_curlUsage);
    return;
  }

  var method = 'GET';
  var follow = true;
  var head = false;
  var silent = false;
  var verbose = false;
  var insecure = false;
  var maxTime = const Duration(seconds: 30);
  String? payload;
  String? output;
  String? user;
  var url = '';
  final headers = <String, String>{};

  for (var i = 0; i < argv.length; i++) {
    final arg = argv[i];
    switch (arg) {
      case '-X':
      case '--request':
        method = valueAt(argv, ++i, arg).toUpperCase();
      case '-H':
      case '--header':
        final raw = valueAt(argv, ++i, arg);
        final split = raw.indexOf(':');
        if (split <= 0) {
          throw UsageException('curl: 请求头格式应为 "名称: 值"，收到 "$raw"');
        }
        headers[raw.substring(0, split).trim()] = raw.substring(split + 1).trim();
      case '-d':
      case '--data':
      case '--data-raw':
        payload = valueAt(argv, ++i, arg);
        if (method == 'GET') method = 'POST';
      case '-I':
      case '--head':
        head = true;
        method = 'HEAD';
      case '-L':
      case '--location':
        follow = true;
      case '--no-location':
        follow = false;
      case '-o':
      case '--output':
        output = valueAt(argv, ++i, arg);
      case '-u':
      case '--user':
        user = valueAt(argv, ++i, arg);
      case '-m':
      case '--max-time':
        maxTime = Duration(seconds: int.tryParse(valueAt(argv, ++i, arg)) ?? 30);
      case '-k':
      case '--insecure':
        insecure = true;
      case '-s':
      case '--silent':
        silent = true;
      case '-v':
      case '--verbose':
        verbose = true;
      default:
        if (arg.startsWith('-') && arg.length > 1) {
          throw UsageException('curl: 未知选项 $arg\n$_curlUsage');
        }
        url = arg;
    }
  }

  if (url.isEmpty) throw UsageException('curl: 缺少 URL\n$_curlUsage');

  final clock = Stopwatch()..start();
  final client = httpClient(insecure: insecure, timeout: maxTime);
  host.beginTask(() => client.close(force: true));

  try {
    var current = parseUrl(url);
    var redirects = 0;
    late HttpClientResponse response;

    while (true) {
      final request = await client.openUrl(method, current).timeout(maxTime);
      headers.forEach(request.headers.set);
      if (user != null) {
        request.headers.set(
          HttpHeaders.authorizationHeader,
          'Basic ${base64Encode(utf8.encode(user))}',
        );
      }
      if (payload != null && method != 'GET' && method != 'HEAD') {
        request.write(payload);
      }

      if (verbose) {
        host.note('*   Trying ${current.host}:${current.port}...');
        final address = await firstAddress(current.host);
        if (address != null) {
          host.note('* Connected to ${current.host} ($address) port ${current.port}');
        }
        host.note('> $method ${current.path.isEmpty ? '/' : current.path} HTTP/1.1');
        host.note('> Host: ${current.authority}');
        headers.forEach((name, value) => host.note('> $name: $value'));
        if (payload != null) {
          host.note('> Content-Length: ${utf8.encode(payload).length}');
        }
        host.note('>');
      }

      response = await request.close().timeout(maxTime);

      final location = response.headers.value(HttpHeaders.locationHeader);
      final redirecting = response.statusCode >= 300 && response.statusCode < 400;
      if (!follow || !redirecting || location == null || redirects >= 8) break;

      redirects++;
      final next = current.resolve(location);
      if (verbose) host.note('* 跟随重定向 #$redirects -> $next');
      await response.drain<void>();
      current = next;
    }

    clock.stop();

    if (verbose || head) {
      final prefix = verbose ? '< ' : '';
      host.note('< HTTP/1.1 ${response.statusCode} ${response.reasonPhrase}');
      response.headers.forEach((name, values) {
        for (final value in values) {
          host.note('$prefix$name: $value');
        }
      });
      host.note('<');
    } else if (!silent) {
      host.note(
        'HTTP/1.1 ${response.statusCode} ${response.reasonPhrase} · '
        '${clock.elapsedMilliseconds} ms',
      );
    }

    if (head) {
      await response.drain<void>();
      return;
    }

    final buffer = BytesBuilder(copy: false);
    await for (final chunk in response) {
      buffer.add(chunk);
    }
    final bytes = buffer.takeBytes();

    if (output != null) {
      final file = File(host.resolvePath(output));
      await file.parent.create(recursive: true);
      await file.writeAsBytes(bytes);
      host.outLine('已保存 ${humanBytes(bytes.length)} → ${file.path}');
      return;
    }

    if (bytes.isEmpty) {
      if (!silent) host.note('（响应体为空）');
      return;
    }

    final body = utf8Decoder.convert(bytes);
    host.out(body.endsWith('\n') ? body : '$body\n');
  } finally {
    client.close(force: true);
    host.endTask();
  }
}

// ---------------------------------------------------------------------------
// wget
// ---------------------------------------------------------------------------

const String _wgetUsage = '''
用法: wget [选项] <url>

  -O, --output-document <文件>  保存到指定文件
  -q, --quiet                   静默模式，不显示进度
      --no-check-certificate    跳过 TLS 证书校验

不指定 -O 时按 URL 的最后一段命名，目录地址保存为 index.html。

示例: wget https://example.com
      wget -O page.html https://example.com
''';

Future<void> _wget(List<String> argv, NetHost host) async {
  if (argv.isEmpty || argv.first == '-h' || argv.first == '--help') {
    host.out(_wgetUsage);
    return;
  }

  var quiet = false;
  var insecure = false;
  String? output;
  var url = '';

  for (var i = 0; i < argv.length; i++) {
    final arg = argv[i];
    switch (arg) {
      case '-O':
      case '--output-document':
        output = valueAt(argv, ++i, arg);
      case '-q':
      case '--quiet':
        quiet = true;
      case '--no-check-certificate':
        insecure = true;
      default:
        if (arg.startsWith('-') && arg.length > 1) {
          throw UsageException('wget: 未知选项 $arg\n$_wgetUsage');
        }
        url = arg;
    }
  }

  if (url.isEmpty) throw UsageException('wget: 缺少 URL\n$_wgetUsage');

  final uri = parseUrl(url);
  final name = output ?? _fileNameFor(uri);
  final target = File(host.resolvePath(name));
  final client = httpClient(insecure: insecure);
  host.beginTask(() => client.close(force: true));

  try {
    final address = await firstAddress(uri.host);
    if (!quiet) {
      host.note('正在解析主机 ${uri.host}... ${address ?? uri.host}');
      host.note('正在连接 ${uri.host}|${address ?? uri.host}|:${uri.port}... 已连接。');
    }

    final response = await (await client.getUrl(uri)).close();
    if (!quiet) {
      host.note('已发出 HTTP 请求，正在等待回应... '
          '${response.statusCode} ${response.reasonPhrase}');
    }
    if (response.statusCode >= 400) {
      await response.drain<void>();
      host.errLine('${response.statusCode} ${response.reasonPhrase}');
      return;
    }

    final total = response.contentLength;
    await target.parent.create(recursive: true);

    if (!quiet) {
      final mime = response.headers.contentType?.mimeType ?? '未知类型';
      host.note('长度: ${total > 0 ? humanBytes(total) : '未知'} [$mime]');
      host.note('正在保存至: "$name"');
      host.out('\n');
    }

    final sink = target.openWrite();
    var received = 0;
    final clock = Stopwatch()..start();
    try {
      await for (final chunk in response) {
        sink.add(chunk);
        received += chunk.length;
        if (!quiet) _drawProgress(host, name, received, total, clock);
      }
    } finally {
      await sink.close();
    }
    clock.stop();

    if (!quiet) {
      _drawProgress(host, name, received, total, clock);
      host.out('\n\n');
      host.outLine('已保存 ${humanBytes(received)} → ${target.path}');
    }
  } finally {
    client.close(force: true);
    host.endTask();
  }
}

/// Redraws a wget-style progress bar. The leading `\r` rewinds the terminal to
/// the start of the row, which is what makes the bar animate in place.
void _drawProgress(
  NetHost host,
  String name,
  int received,
  int total,
  Stopwatch clock,
) {
  const int width = 24;
  final ratio = total > 0 ? (received / total).clamp(0.0, 1.0) : 0.0;
  final filled = (ratio * width).floor().clamp(0, width);
  final bar = '${'=' * filled}'
      '${filled < width ? '>' : ''}'
      '${' ' * (width - filled - (filled < width ? 1 : 0))}';

  final percent = total > 0
      ? '${(ratio * 100).toStringAsFixed(0).padLeft(3)}%'
      : ' --%';
  final seconds = clock.elapsedMilliseconds / 1000;
  final rate = seconds > 0.05
      ? '${humanBytes((received / seconds).round())}/s'
      : '--.-K/s';

  host.out(
    '\r${padRight(name, 24)} $percent [$bar] '
    '${humanBytes(received).padLeft(9)} $rate',
  );
}

String _fileNameFor(Uri uri) {
  final segments = uri.pathSegments.where((segment) => segment.isNotEmpty);
  if (segments.isEmpty) return 'index.html';
  final last = segments.last;
  return last.isEmpty || last.endsWith('/') ? 'index.html' : last;
}

// ---------------------------------------------------------------------------
// DNS
// ---------------------------------------------------------------------------

/// Record type name → numeric code.
const Map<String, int> _dnsTypes = <String, int>{
  'A': 1,
  'NS': 2,
  'CNAME': 5,
  'SOA': 6,
  'PTR': 12,
  'MX': 15,
  'TXT': 16,
  'AAAA': 28,
  'SRV': 33,
  'HTTPS': 65,
  'ANY': 255,
  'CAA': 257,
};

/// Numeric code → record type name.
const Map<int, String> _dnsTypeNames = <int, String>{
  1: 'A',
  2: 'NS',
  5: 'CNAME',
  6: 'SOA',
  12: 'PTR',
  15: 'MX',
  16: 'TXT',
  28: 'AAAA',
  33: 'SRV',
  65: 'HTTPS',
  255: 'ANY',
  257: 'CAA',
};

/// Response status code → RCODE mnemonic.
const Map<int, String> _dnsStatus = <int, String>{
  0: 'NOERROR',
  1: 'FORMERR',
  2: 'SERVFAIL',
  3: 'NXDOMAIN',
  4: 'NOTIMP',
  5: 'REFUSED',
  9: 'NOTAUTH',
};

/// DNS-over-HTTPS endpoints. A real DNS client would speak the wire protocol on
/// UDP/53, but Dart cannot send raw UDP packets with custom flags, so the tools
/// use the JSON API both Google and Cloudflare expose.
const List<({String label, String server, String endpoint})> _resolvers =
    <({String label, String server, String endpoint})>[
  (label: 'dns.google', server: '8.8.8.8', endpoint: 'https://dns.google/resolve'),
  (
    label: 'cloudflare-dns.com',
    server: '1.1.1.1',
    endpoint: 'https://cloudflare-dns.com/dns-query',
  ),
];

List<({String label, String server, String endpoint})> _resolversFor(
  String? requested,
) {
  if (requested == null) return _resolvers;
  final matches = _resolvers
      .where((resolver) =>
          resolver.label == requested ||
          resolver.server == requested ||
          resolver.label.startsWith(requested))
      .toList();
  return matches.isEmpty ? _resolvers : matches;
}

Future<Map<String, dynamic>> _dohQuery(
  NetHost host,
  ({String label, String server, String endpoint}) resolver,
  String name,
  int type, {
  required bool insecure,
}) async {
  final client = httpClient(insecure: insecure, timeout: const Duration(seconds: 12));
  host.beginTask(() => client.close(force: true));
  try {
    final uri = Uri.parse(resolver.endpoint).replace(
      queryParameters: <String, String>{'name': name, 'type': '$type'},
    );
    final request = await client.getUrl(uri);
    request.headers.set(HttpHeaders.acceptHeader, 'application/dns-json');
    final response = await request.close();
    final body = await utf8Decoder.bind(response).join();
    if (response.statusCode != 200) {
      throw HttpException('DNS 服务返回 HTTP ${response.statusCode}');
    }
    final decoded = jsonDecode(body);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('响应不是预期的 JSON 对象');
    }
    return decoded;
  } finally {
    client.close(force: true);
    host.endTask();
  }
}

/// Runs [query] against the DoH resolvers in order, falling back when the first
/// one is unreachable.
Future<({Map<String, dynamic> data, String label, String server})?> _resolve(
  NetHost host,
  String name,
  int type, {
  String? resolver,
  required bool insecure,
}) async {
  Object? lastError;
  for (final candidate in _resolversFor(resolver)) {
    try {
      final data = await _dohQuery(host, candidate, name, type, insecure: insecure);
      return (data: data, label: candidate.label, server: candidate.server);
    } catch (error) {
      lastError = error;
    }
  }
  if (lastError != null) {
    host.errLine('DNS 查询失败: $lastError');
    host.note('dig / nslookup 依赖 DNS-over-HTTPS，请确认网络可访问 dns.google 或 cloudflare-dns.com。');
  }
  return null;
}

List<Map<String, dynamic>> _answers(Map<String, dynamic> data, String key) {
  final raw = data[key];
  if (raw is! List) return const <Map<String, dynamic>>[];
  return raw.whereType<Map<String, dynamic>>().toList();
}

const String _digUsage = '''
用法: dig [@解析器] [-x] [类型] <域名> [类型]

  @dns.google / @8.8.8.8        指定解析器（支持 DoH 的解析器）
  -x <IP>                       反向解析（PTR）
  +short                        只输出结果值
  类型                           A / AAAA / CNAME / MX / TXT / NS / SOA / PTR / SRV / CAA / ANY

示例: dig example.com MX
      dig @1.1.1.1 +short github.com
      dig -x 8.8.8.8

说明: 查询走 DNS-over-HTTPS，不是本机 /etc/resolv.conf 里的服务器。
''';

Future<void> _dig(List<String> argv, NetHost host) async {
  if (argv.isEmpty || argv.first == '-h' || argv.first == '--help') {
    host.out(_digUsage);
    return;
  }

  var short = false;
  var insecure = false;
  var reverse = false;
  String? resolver;
  final positionals = <String>[];

  for (var i = 0; i < argv.length; i++) {
    final arg = argv[i];
    if (arg == '+short' || arg == 'short') {
      short = true;
    } else if (arg == '-x') {
      reverse = true;
    } else if (arg == '-k') {
      insecure = true;
    } else if (arg == '-4') {
      positionals.add('A');
    } else if (arg == '-6') {
      positionals.add('AAAA');
    } else if (arg.startsWith('@')) {
      resolver = arg.substring(1);
    } else if (arg.startsWith('+') || arg.startsWith('-')) {
      // Unsupported dig flag: ignore rather than fail the whole query.
      continue;
    } else {
      positionals.add(arg);
    }
  }

  if (positionals.isEmpty) throw UsageException('dig: 缺少域名\n$_digUsage');

  var type = 'A';
  var name = positionals.first;
  if (positionals.length >= 2) {
    // Both `dig example.com MX` and `dig MX example.com` are valid.
    if (_dnsTypes.containsKey(positionals.first.toUpperCase())) {
      type = positionals.first.toUpperCase();
      name = positionals[1];
    } else {
      type = positionals[1].toUpperCase();
    }
  }
  if (reverse) {
    type = 'PTR';
    name = _reverseName(name);
  }
  if (!_dnsTypes.containsKey(type)) {
    throw UsageException('dig: 不支持的记录类型 $type\n$_digUsage');
  }

  final clock = Stopwatch()..start();
  final result = await _resolve(
    host,
    name,
    _dnsTypes[type]!,
    resolver: resolver,
    insecure: insecure,
  );
  clock.stop();
  if (result == null) {
    await _digFallback(host, name, type, short: short);
    return;
  }

  final data = result.data;
  final status = (data['Status'] as num?)?.toInt() ?? 0;
  final statusText = _dnsStatus[status] ?? 'UNKNOWN($status)';
  final answers = _answers(data, 'Answer');
  final authority = _answers(data, 'Authority');

  if (short) {
    if (answers.isEmpty) {
      host.note(';; 没有 $type 记录 (status: $statusText)');
      return;
    }
    for (final record in answers) {
      host.outLine('${record['data']}');
    }
    return;
  }

  host.outLine('; <<>> Terminax DiG $kTerminaxVersion <<>> '
      '${name.replaceAll(RegExp(r'\.$'), '')}${type == 'A' ? '' : ' $type'}');
  host.outLine(';; global options: +cmd');
  host.outLine(';; Got answer:');
  host.outLine(';; ->>HEADER<<- opcode: QUERY, status: $statusText, '
      'id: ${(data['id'] as num?)?.toInt() ?? 0}');
  host.outLine(';; flags:${_digFlags(data)}; QUERY: 1, '
      'ANSWER: ${answers.length}, AUTHORITY: ${authority.length}, ADDITIONAL: 0');
  host.outLine('');
  host.outLine(';; QUESTION SECTION:');
  host.outLine(';${padRight(name, 32)}IN\t$type');
  host.outLine('');
  _digSection(host, 'ANSWER', answers);
  _digSection(host, 'AUTHORITY', authority);
  host.outLine(';; Query time: ${clock.elapsedMilliseconds} msec');
  host.outLine(';; SERVER: ${result.server}#53 (${result.label})');
  host.outLine(';; WHEN: ${timestamp()}');
  host.outLine(';; MSG SIZE  rcvd: ${jsonEncode(data).length}');
}

void _digSection(NetHost host, String title, List<Map<String, dynamic>> records) {
  if (records.isEmpty) return;
  host.outLine(';; $title SECTION:');
  for (final record in records) {
    final code = (record['type'] as num?)?.toInt() ?? 0;
    final label = _dnsTypeNames[code] ?? 'TYPE$code';
    host.outLine('${padRight('${record['name']}', 32)}'
        '${record['TTL']}\tIN\t$label\t${record['data']}');
  }
  host.outLine('');
}

String _digFlags(Map<String, dynamic> data) {
  final flags = <String>['qr'];
  if (data['RD'] == true) flags.add('rd');
  if (data['RA'] == true) flags.add('ra');
  if (data['AD'] == true) flags.add('ad');
  if (data['CD'] == true) flags.add('cd');
  if (data['TC'] == true) flags.add('tc');
  return ' ${flags.join(' ')}';
}

/// When DoH is unreachable, fall back to the platform resolver for the record
/// types it can answer. It has no notion of MX/TXT/SOA, so those just fail.
Future<void> _digFallback(
  NetHost host,
  String name,
  String type, {
  required bool short,
}) async {
  if (type != 'A' && type != 'AAAA') return;
  host.note('—— 回退到系统解析器（仅支持 A / AAAA）——');
  try {
    final addresses = await InternetAddress.lookup(name);
    final filtered = addresses
        .where((address) => type == 'AAAA'
            ? address.type == InternetAddressType.IPv6
            : address.type == InternetAddressType.IPv4)
        .toList();
    if (filtered.isEmpty) {
      host.note('没有 $type 记录');
      return;
    }
    for (final address in filtered) {
      if (short) {
        host.outLine(address.address);
      } else {
        host.outLine('${padRight('$name.', 32)}0\tIN\t$type\t${address.address}');
      }
    }
  } catch (error) {
    host.errLine('系统解析器也失败了: $error');
  }
}

String _reverseName(String ip) {
  final address = InternetAddress.tryParse(ip);
  if (address == null) return ip;
  if (address.type == InternetAddressType.IPv4) {
    return '${ip.split('.').reversed.join('.')}.in-addr.arpa';
  }
  final expanded = _expandIpv6(address.address);
  final nibbles = expanded.replaceAll(':', '').split('').reversed.join('.');
  return '$nibbles.ip6.arpa';
}

/// Expands `::` so every group is four hex digits, which the nibble-reversal
/// for `ip6.arpa` requires.
String _expandIpv6(String ip) {
  final parts = ip.split('::');
  final head = parts[0].isEmpty ? <String>[] : parts[0].split(':');
  final tail = parts.length > 1
      ? (parts[1].isEmpty ? <String>[] : parts[1].split(':'))
      : <String>[];
  final missing = math.max(0, 8 - head.length - tail.length);
  return <String>[
    ...head,
    ...List<String>.filled(missing, '0'),
    ...tail,
  ].map((group) => group.padLeft(4, '0')).join(':');
}

const String _nslookupUsage = '''
用法: nslookup [@解析器] [-type=类型] <域名>
      nslookup <IP>            反向解析

示例: nslookup example.com
      nslookup -type=MX gmail.com
      nslookup 8.8.8.8
''';

Future<void> _nslookup(List<String> argv, NetHost host) async {
  if (argv.isEmpty || argv.first == '-h' || argv.first == '--help') {
    host.out(_nslookupUsage);
    return;
  }

  String? resolver;
  String? explicitType;
  final positionals = <String>[];

  for (final arg in argv) {
    if (arg.startsWith('@')) {
      resolver = arg.substring(1);
    } else if (arg.startsWith('-type=') || arg.startsWith('-querytype=')) {
      explicitType = arg.split('=').last.toUpperCase();
    } else if (arg.startsWith('-')) {
      continue;
    } else {
      positionals.add(arg);
    }
  }

  if (positionals.isEmpty) throw UsageException('nslookup: 缺少域名\n$_nslookupUsage');

  final raw = positionals.first;
  final address = InternetAddress.tryParse(raw);
  final type = explicitType ?? (address != null ? 'PTR' : 'A');
  final name = (type == 'PTR' && address != null) ? _reverseName(raw) : raw;

  if (!_dnsTypes.containsKey(type)) {
    throw UsageException('nslookup: 不支持的记录类型 $type');
  }

  final result = await _resolve(
    host,
    name,
    _dnsTypes[type]!,
    resolver: resolver,
    insecure: false,
  );
  if (result == null) return;

  final data = result.data;
  final status = (data['Status'] as num?)?.toInt() ?? 0;
  final answers = _answers(data, 'Answer');

  host.outLine('服务器:  ${result.label}');
  host.outLine('Address:  ${result.server}');
  host.outLine('');

  if (answers.isEmpty) {
    host.outLine('*** ${result.label} 找不到 ${name.replaceAll(RegExp(r'\.$'), '')}: '
        '${_dnsStatus[status] ?? 'NOERROR'}');
    return;
  }

  host.outLine('非权威应答:');
  final display = name.replaceAll(RegExp(r'\.$'), '');
  final addresses = <String>[];
  for (final record in answers) {
    final code = (record['type'] as num?)?.toInt() ?? 0;
    final value = '${record['data']}';
    if (code == 1 || code == 28) {
      addresses.add(value);
    } else if (code == 15) {
      final parts = value.split(' ');
      host.outLine('$display\tMX preference = ${parts.first}, '
          'mail exchanger = ${parts.length > 1 ? parts[1] : value}');
    } else if (code == 5) {
      host.outLine('$display\tcanonical name = $value');
    } else if (code == 2) {
      host.outLine('$display\tnameserver = $value');
    } else if (code == 12) {
      host.outLine('$display\tname = $value');
    } else {
      final label = _dnsTypeNames[code] ?? 'TYPE$code';
      host.outLine('$display\t$label = $value');
    }
  }

  if (addresses.isNotEmpty) {
    host.outLine('名称:    $display');
    if (addresses.length == 1) {
      host.outLine('Address:  ${addresses.first}');
    } else {
      host.outLine('Addresses:  ${addresses.join(', ')}');
    }
  }
}

// ---------------------------------------------------------------------------
// nc / telnet
// ---------------------------------------------------------------------------

const String _ncUsage = '''
用法: nc [-vz] <主机> <端口>
      nc -l [-p] <端口>          监听模式
      nc -z <主机> <端口>        只探测端口是否开放

  -v, --verbose   打印连接过程
  -z, --scan      零 I/O 端口扫描
  -l, --listen    监听模式
  -p, --port <n>  端口
  -e, --no-echo   不回显输入（适合对端会回显的场景）

进入交互模式后，输入内容回车发送；输入 .exit 或按 Ctrl+C 断开。

示例: nc example.com 80
      nc -z github.com 443
      nc -l -p 8080
''';

const String _telnetUsage = '''
用法: telnet <主机> [端口]

端口默认 23。进入交互模式后输入内容回车发送；输入 .exit 或按 Ctrl+C 断开。

示例: telnet towel.blinkenlights.nl
      telnet example.com 80
''';

Future<void> _nc(List<String> argv, NetHost host) =>
    _connectTool(argv, host, tool: 'nc');

Future<void> _telnet(List<String> argv, NetHost host) =>
    _connectTool(argv, host, tool: 'telnet', defaultPort: 23);

Future<void> _connectTool(
  List<String> argv,
  NetHost host, {
  required String tool,
  int? defaultPort,
}) async {
  final usage = tool == 'telnet' ? _telnetUsage : _ncUsage;
  if (argv.isEmpty || argv.first == '-h' || argv.first == '--help') {
    host.out(usage);
    return;
  }

  var listen = false;
  var scanOnly = false;
  var verbose = false;
  var echo = true;
  var port = defaultPort;
  var target = '';

  for (var i = 0; i < argv.length; i++) {
    final arg = argv[i];
    if (arg == '-l' || arg == '--listen') {
      listen = true;
    } else if (arg == '-z' || arg == '--scan') {
      scanOnly = true;
    } else if (arg == '-v' || arg == '--verbose') {
      verbose = true;
    } else if (arg == '-e' || arg == '--no-echo') {
      echo = false;
    } else if (arg == '-p' || arg == '--port') {
      port = int.tryParse(valueAt(argv, ++i, arg));
    } else if (arg.startsWith('-p') && arg.length > 2) {
      port = int.tryParse(arg.substring(2));
    } else if (arg.startsWith('-')) {
      throw UsageException('$tool: 未知选项 $arg\n$usage');
    } else if (target.isEmpty) {
      target = arg;
    } else {
      port ??= int.tryParse(arg);
    }
  }

  if (listen) {
    final bindAddress = target.isEmpty ? '0.0.0.0' : target;
    if (port == null || port == 0) {
      throw UsageException('$tool: 监听模式需要端口，例如 `nc -l -p 8080`\n$usage');
    }
    ServerSocket server;
    try {
      server = await ServerSocket.bind(bindAddress, port);
    } on SocketException catch (error) {
      host.errLine('$tool: 无法监听 $bindAddress:$port — ${error.message}');
      return;
    }
    host.note('正在监听 $bindAddress:$port（Ctrl+C 结束）');
    host.beginTask(() => server.close());
    try {
      final socket = await server.first;
      host.note('来自 ${socket.remoteAddress.address}:${socket.remotePort} 的连接');
      await _attachSocket(
        host,
        socket,
        label: '$bindAddress:$port',
        echo: echo,
        tool: tool,
        // An inbound connection is answered by whatever the client sends; there
        // is no prompt of ours to usefully draw ahead of it.
        prompt: false,
      );
    } finally {
      await server.close();
      host.endTask();
    }
    return;
  }

  if (target.isEmpty || port == null) {
    host.out(usage);
    return;
  }

  host.beginTask(() {});
  try {
    final address = await firstAddress(target);
    if (verbose) {
      host.note('正在连接 $target${address == null ? '' : ' ($address)'}:$port ...');
    }
    final clock = Stopwatch()..start();
    final socket = await Socket.connect(
      target,
      port,
      timeout: const Duration(seconds: 10),
    );
    clock.stop();
    socket.setOption(SocketOption.tcpNoDelay, true);

    if (scanOnly) {
      host.outLine('$target:$port 已开放 (${clock.elapsedMilliseconds} ms)');
      socket.destroy();
      return;
    }

    host.note('已连接到 $target:$port (${clock.elapsedMilliseconds} ms)');
    await _attachSocket(
      host,
      socket,
      label: '$target:$port',
      echo: echo,
      tool: tool,
      // telnet prints a login banner and then a shell prompt of its own; a plain
      // nc session is usually talking to a service that prompts too. Either way
      // a label of ours would sit ahead of whatever the far end writes.
      prompt: false,
    );
  } on SocketException catch (error) {
    if (scanOnly) {
      host.outLine('$target:$port 已关闭或被过滤 (${error.message})');
    } else {
      host.errLine('$tool: 连接 $target:$port 失败 — ${error.message}');
    }
  } finally {
    host.endTask();
  }
}

/// Hands a live socket to the terminal and pumps both directions until either
/// side closes.
///
/// [label] doubles as the attachment's name; [prompt] is false for tools whose
/// far end prints its own prompt (a telnet login banner and shell prompt), so we
/// do not draw a second one in front of the cursor.
Future<void> _attachSocket(
  NetHost host,
  Socket socket, {
  required String label,
  required bool echo,
  required String tool,
  required bool prompt,
}) async {
  final closed = Completer<void>();

  void finish() {
    if (!closed.isCompleted) closed.complete();
  }

  final subscription = socket
      .cast<List<int>>()
      .transform(utf8Decoder)
      .listen(
        host.out,
        onError: (Object error) {
          host.errLine('$tool: $error');
          finish();
        },
        onDone: finish,
        cancelOnError: true,
      );

  host.attach(NetAttachment(
    label: label,
    echo: echo,
    prompt: prompt,
    onLine: (line) async {
      socket.write('$line\r\n');
      await socket.flush();
    },
    onClose: () {
      socket.destroy();
      finish();
    },
  ));

  host.note('—— 已连接 $label ——');
  host.note('输入内容回车发送；输入 .exit 或按 Ctrl+C 断开。');

  await closed.future;

  await subscription.cancel();
  socket.destroy();
  host.detach();
  host.note('—— 已断开 $label ——');
}

// ---------------------------------------------------------------------------
// ping / traceroute
// ---------------------------------------------------------------------------

const String _pingUsage = '''
用法: ping [-c 次数] [-W 超时毫秒] [-p 端口] <主机>

  这是 TCP ping：通过反复建立 TCP 连接测量往返时间。
  Dart 无法发送 ICMP 报文，所以没有 TTL / 丢包细节。
  默认依次探测 443 / 80 / 22 端口，连接被拒绝也算主机可达。

示例: ping example.com
      ping -c 6 -p 443 github.com
''';

Future<void> _ping(List<String> argv, NetHost host) async {
  if (argv.isEmpty || argv.first == '-h' || argv.first == '--help') {
    host.out(_pingUsage);
    return;
  }

  var count = 4;
  var timeout = const Duration(seconds: 3);
  int? port;
  var target = '';

  for (var i = 0; i < argv.length; i++) {
    final arg = argv[i];
    if (arg == '-c' || arg == '--count') {
      count = int.tryParse(valueAt(argv, ++i, arg)) ?? count;
    } else if (arg == '-W' || arg == '--timeout') {
      timeout = Duration(
        milliseconds: int.tryParse(valueAt(argv, ++i, arg)) ?? 3000,
      );
    } else if (arg == '-p' || arg == '--port') {
      port = int.tryParse(valueAt(argv, ++i, arg));
    } else if (arg.startsWith('-')) {
      throw UsageException('ping: 未知选项 $arg\n$_pingUsage');
    } else if (target.isEmpty) {
      target = arg;
    } else {
      port ??= int.tryParse(arg);
    }
  }

  if (target.isEmpty) throw UsageException('ping: 缺少主机\n$_pingUsage');
  count = count.clamp(1, 30);

  final address = await firstAddress(target);
  final ports = port != null ? <int>[port] : <int>[443, 80, 22];

  host.outLine('TCP PING $target (${address ?? target})'
      '${port == null ? '' : ':$port'}：');
  host.beginTask(() {});

  final times = <double>[];
  try {
    for (var i = 1; i <= count; i++) {
      final clock = Stopwatch()..start();
      var reachable = false;
      var refused = false;

      for (final candidate in ports) {
        try {
          final socket = await Socket.connect(target, candidate, timeout: timeout);
          socket.destroy();
          reachable = true;
          break;
        } on SocketException catch (error) {
          final code = error.osError?.errorCode;
          // 10061 Windows, 111 Linux, 61 macOS: the peer answered with RST, so
          // the host is up even though nothing is listening.
          if (code == 10061 || code == 111 || code == 61) {
            reachable = true;
            refused = true;
            break;
          }
        }
      }
      clock.stop();

      if (reachable) {
        final ms = clock.elapsedMicroseconds / 1000;
        times.add(ms);
        host.outLine('来自 ${address ?? target} 的回复: 时间=${ms.toStringAsFixed(1)} ms'
            '${refused ? '（连接被拒绝，主机可达）' : ''}');
      } else {
        host.outLine('请求超时。');
      }
      if (i < count) {
        await Future<void>.delayed(const Duration(milliseconds: 600));
      }
    }
  } finally {
    host.endTask();
  }

  final lost = count - times.length;
  host.outLine('');
  host.outLine('--- $target 的 TCP ping 统计 ---');
  host.outLine('    已发送 = $count，已接收 = ${times.length}，'
      '丢失 = $lost (${(lost * 100 / count).toStringAsFixed(0)}% 丢失)');
  if (times.isNotEmpty) {
    host.outLine('往返行程的估计时间(以毫秒为单位):');
    host.outLine('    最短 = ${times.reduce(math.min).toStringAsFixed(1)}ms，'
        '最长 = ${times.reduce(math.max).toStringAsFixed(1)}ms，'
        '平均 = ${(times.reduce((a, b) => a + b) / times.length).toStringAsFixed(1)}ms');
  }
}

const String _tracerouteUsage = '''
用法: traceroute <主机> [参数...]

参数会原样传给系统的 tracert (Windows) / traceroute (Unix) 命令。

为什么需要系统命令：逐跳探测要把 IP 包的 TTL 依次设为 1、2、3… 并接收
ICMP 超时报文，而 Dart 的 dart:io 没有暴露 TTL 或原始 ICMP 套接字，
纯 Dart 无法实现。系统命令存在时会直接调用并实时回显。

替代方案: ping <主机> 可以测量端到端 TCP 往返时间。
''';

Future<void> _traceroute(List<String> argv, NetHost host) async {
  if (argv.isEmpty || argv.first == '-h' || argv.first == '--help') {
    host.out(_tracerouteUsage);
    return;
  }

  final binary = await findBinary(<String>['tracert', 'traceroute']);
  if (binary == null) {
    host.errLine('traceroute: 系统中没有找到 tracert / traceroute 命令。');
    host.outLine('');
    host.note('为什么不能内置：逐跳探测需要设置 IP 包的 TTL 并接收 ICMP 超时报文。');
    host.note('Dart 的 dart:io 没有 TTL / 原始 ICMP 套接字接口，纯 Dart 实现不了。');
    host.outLine('');
    host.note('可以改用：');
    host.note('  ping <主机>            测量端到端 TCP 往返时间');
    host.note('  nc -z <主机> <端口>    探测某个端口是否可达');
    return;
  }

  host.note('使用系统命令: $binary');
  await runProcess(host, binary, argv, decoder: consoleDecoder());
}
