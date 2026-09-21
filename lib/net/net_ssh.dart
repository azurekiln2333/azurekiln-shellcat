import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';

import 'net_host.dart';
import 'net_internal.dart';

// ---------------------------------------------------------------------------
// Target parsing
// ---------------------------------------------------------------------------

/// A parsed `[user@]host[:port][:path]` specification.
class _Target {
  const _Target({
    required this.host,
    this.user,
    this.port = 22,
    this.path = '',
  });

  final String? user;
  final String host;
  final int port;
  final String path;
}

/// True when `value` is a Windows drive letter (`C`), not a host name. Without
/// this, `scp C:\file.txt host:/tmp` would read `C` as the host.
bool _isDriveLetter(String value) =>
    value.length == 1 && RegExp(r'[a-zA-Z]').hasMatch(value);

/// True when [value] looks like `host:path` rather than a local path.
bool _isRemoteSpec(String value) {
  final colon = value.indexOf(':');
  if (colon <= 0) return false;
  return !_isDriveLetter(value.substring(0, colon));
}

_Target _parseTarget(String raw, {int defaultPort = 22, String? user}) {
  var text = raw.trim();
  var path = '';

  final colon = text.indexOf(':');
  if (colon > 0 && !_isDriveLetter(text.substring(0, colon))) {
    path = text.substring(colon + 1);
    text = text.substring(0, colon);
  }

  var parsedUser = user;
  final at = text.indexOf('@');
  if (at >= 0) {
    parsedUser = text.substring(0, at);
    text = text.substring(at + 1);
  }

  return _Target(user: parsedUser, host: text, port: defaultPort, path: path);
}

String? _homeDir() {
  final home = Platform.environment['USERPROFILE'] ??
      Platform.environment['HOME'];
  return (home == null || home.isEmpty) ? null : home;
}

String _expandHome(String path) {
  if (!path.startsWith('~')) return path;
  final home = _homeDir();
  if (home == null) return path;
  return '$home${path.substring(1).replaceAll('/', Platform.pathSeparator)}';
}

// ---------------------------------------------------------------------------
// Known hosts (trust on first use)
// ---------------------------------------------------------------------------

File? _knownHostsFile() {
  final home = _homeDir();
  if (home == null) return null;
  return File(
    '$home${Platform.pathSeparator}.terminax'
    '${Platform.pathSeparator}known_hosts.json',
  );
}

Future<Map<String, String>> _loadKnownHosts() async {
  final file = _knownHostsFile();
  if (file == null || !await file.exists()) return <String, String>{};
  try {
    final decoded = jsonDecode(await file.readAsString());
    if (decoded is Map) {
      return decoded.map((key, value) => MapEntry('$key', '$value'));
    }
  } catch (_) {
    // A corrupt store is rebuilt from scratch rather than blocking the login.
  }
  return <String, String>{};
}

Future<void> _saveKnownHosts(Map<String, String> entries) async {
  final file = _knownHostsFile();
  if (file == null) return;
  try {
    await file.parent.create(recursive: true);
    await file.writeAsString(jsonEncode(entries));
  } catch (_) {
    // Best effort: losing the store only costs a fingerprint prompt next time.
  }
}

Future<bool> _verifyHostKey(
  NetHost host,
  String hostName,
  int port,
  String type,
  Uint8List fingerprint,
) async {
  final value = utf8Decoder.convert(fingerprint);
  final key = '$hostName:$port';
  final store = await _loadKnownHosts();
  final known = store[key];

  if (known == null) {
    store[key] = value;
    await _saveKnownHosts(store);
    host.note('* 首次连接 $key，已记录主机密钥 $type $value');
    return true;
  }
  if (known != value) {
    host.errLine('主机密钥已变更，连接已中止！');
    host.errLine('  $key  期望 $known  实际 $value');
    host.note('这可能是中间人攻击，也可能是服务器重装过。');
    host.note('确认安全后，删除 ~/.terminax/known_hosts.json 里的 "$key" 条目再重试。');
    return false;
  }
  return true;
}

// ---------------------------------------------------------------------------
// Connection
// ---------------------------------------------------------------------------

Future<List<SSHKeyPair>> _loadIdentities(NetHost host, String? keyPath) async {
  final candidates = <File>[];
  if (keyPath != null) {
    candidates.add(File(_expandHome(keyPath)));
  } else {
    final home = _homeDir();
    if (home != null) {
      for (final name in <String>['id_ed25519', 'id_ecdsa', 'id_rsa']) {
        final file = File(
          '$home${Platform.pathSeparator}.ssh'
          '${Platform.pathSeparator}$name',
        );
        if (await file.exists()) candidates.add(file);
      }
    }
  }

  final identities = <SSHKeyPair>[];
  for (final file in candidates) {
    try {
      final pem = await file.readAsString();
      final pairs = SSHKeyPair.fromPem(pem);
      identities.addAll(pairs);
      host.note('* 已加载私钥 ${file.path}');
    } on SSHKeyDecryptError {
      host.note('* 跳过加密私钥 ${file.path}（暂不支持口令保护的私钥）');
    } catch (error) {
      host.note('* 跳过 ${file.path}: $error');
    }
  }
  return identities;
}

/// Prompts for a secret on the terminal's own input line, with echo off so the
/// characters never reach the scrollback.
Future<String?> _promptSecret(NetHost host, String label) async {
  final completer = Completer<String?>();
  host.attach(NetAttachment(
    label: label,
    echo: false,
    secret: true,
    onLine: (line) async {
      if (!completer.isCompleted) completer.complete(line);
    },
    onClose: () {
      if (!completer.isCompleted) completer.complete(null);
    },
  ));
  final value = await completer.future;
  host.detach();
  return value;
}

/// Connects and authenticates. Returns null (after reporting) on any failure.
Future<SSHClient?> _openClient(
  NetHost host, {
  required _Target target,
  String? password,
  bool batchMode = false,
  String? keyPath,
  bool insecure = false,
}) async {
  final user = target.user;
  if (user == null || user.isEmpty) {
    throw UsageException('需要用户名，请写成 用户@主机 的形式，或用 -l 指定。');
  }

  final identities = await _loadIdentities(host, keyPath);

  // Password auth, in the order OpenSSH does it: keys are tried first, and only
  // if none of them work does the client ask for a password. Prompting lazily
  // like this is what makes `ssh root@host` work with no keys and no flags —
  // asking up front would nag users whose key auth succeeds.
  final provided = password;
  var prompts = 0;

  Future<String> requestPassword() async {
    if (provided != null) return provided;
    if (batchMode) {
      throw StateError(
        '批量模式（--batch）下不会提示输入密码，且没有可用的私钥。',
      );
    }
    if (prompts >= 3) {
      throw StateError('已连续 3 次密码认证失败。');
    }
    prompts++;
    final label = prompts == 1
        ? '$user@${target.host} 的密码: '
        : '$user@${target.host} 的密码（第 $prompts 次）: ';
    final value = await _promptSecret(host, label);
    if (value == null || value.isEmpty) {
      throw StateError('已取消密码输入。');
    }
    return value;
  }

  final SSHSocket socket;
  try {
    socket = await SSHSocket.connect(
      target.host,
      target.port,
      timeout: const Duration(seconds: 15),
    );
  } catch (error) {
    host.errLine('无法连接 ${target.host}:${target.port} — $error');
    return null;
  }

  final client = SSHClient(
    socket,
    username: user,
    identities: identities.isEmpty ? null : identities,
    onPasswordRequest: requestPassword,
    onVerifyHostKey: insecure
        ? null
        : (type, fingerprint) =>
            _verifyHostKey(host, target.host, target.port, type, fingerprint),
    onUserauthBanner: (banner) => host.note(banner.trimRight()),
    handshakeTimeout: const Duration(seconds: 20),
    authTimeout: const Duration(seconds: 30),
    ident: 'Terminax_1.0',
  );

  try {
    await client.authenticated;
  } catch (error) {
    host.errLine('认证失败 — $error');
    if (prompts > 0) {
      host.note('密码认证没有通过，请确认用户名和密码。');
    } else if (provided == null) {
      if (identities.isEmpty) {
        host.note(
          keyPath == null
              ? '没有找到可用的私钥（~/.ssh/id_ed25519、id_ecdsa、id_rsa）。'
              : '无法加载私钥 $keyPath。',
        );
      }
      if (batchMode) {
        host.note('当前是 --batch 模式，不会提示输入密码；去掉它即可交互输入。');
      }
    }
    host.note('可以指定私钥：ssh -i ~/.ssh/deploy_key 用户@主机');
    host.note('也可以先生成一对密钥：ssh-keygen -t ed25519');
    await client.close();
    return null;
  }

  return client;
}

// ---------------------------------------------------------------------------
// ssh
// ---------------------------------------------------------------------------

const String _sshUsage = '''
用法: ssh [选项] [用户@]主机 [远程命令...]

  -p <端口>          端口，默认 22
  -l <用户>          用户名（等价于 用户@主机）
  -i <私钥文件>      指定私钥，默认依次尝试 ~/.ssh/id_ed25519 / id_ecdsa / id_rsa
      --password <p> 直接给出密码（会留在命令历史里，仅建议临时使用）
      --batch        不提示输入密码，认证失败就直接返回（适合脚本）
  -k, --insecure     跳过主机密钥校验

先尝试私钥认证；没有可用的私钥、或私钥被拒绝时，会直接在终端里提示输入
密码（不回显、不写入历史、不进命令历史）。所以 `ssh root@主机` 开箱即用，
不需要额外加参数。

不带远程命令时打开交互式 shell；带上则执行单条命令并回显输出。

示例: ssh user@example.com
      ssh -p 2222 user@example.com "uname -a"
      ssh -i ~/.ssh/deploy_key user@10.0.0.5

主机密钥采用 TOFU（首次信任）策略，记录在 ~/.terminax/known_hosts.json，
指纹变化时会中止连接。
''';

Future<void> sshCommand(List<String> argv, NetHost host) async {
  if (argv.isEmpty || argv.first == '-h' || argv.first == '--help') {
    host.out(_sshUsage);
    return;
  }

  var port = 22;
  String? user;
  String? keyPath;
  String? password;
  var batchMode = false;
  var insecure = false;
  final positional = <String>[];

  for (var i = 0; i < argv.length; i++) {
    final arg = argv[i];
    if (arg == '-p') {
      port = int.tryParse(valueAt(argv, ++i, arg)) ?? 22;
    } else if (arg == '-l') {
      user = valueAt(argv, ++i, arg);
    } else if (arg == '-i') {
      keyPath = valueAt(argv, ++i, arg);
    } else if (arg == '--password') {
      password = valueAt(argv, ++i, arg);
    } else if (arg == '--batch') {
      batchMode = true;
    } else if (arg == '--askpass') {
      // Accepted for compatibility: prompting is now the default.
    } else if (arg == '-k' || arg == '--insecure') {
      insecure = true;
    } else if (arg.startsWith('-')) {
      throw UsageException('ssh: 未知选项 $arg\n$_sshUsage');
    } else {
      positional.add(arg);
    }
  }

  if (positional.isEmpty) throw UsageException('ssh: 缺少主机\n$_sshUsage');

  final target = _parseTarget(positional.first, defaultPort: port, user: user);
  final command = positional.length > 1 ? positional.sublist(1).join(' ') : null;

  host.beginTask(() {});
  final client = await _openClient(
    host,
    target: target,
    password: password,
    batchMode: batchMode,
    keyPath: keyPath,
    insecure: insecure,
  );
  host.endTask();
  if (client == null) return;

  try {
    if (command == null) {
      await _runShell(host, client, target);
    } else {
      await _runRemoteCommand(host, client, command);
    }
  } finally {
    // The session has already reported how it ended. Tearing the transport down
    // can still fail when the peer hung up first; that is not actionable, and
    // letting it escape would surface as an unhandled async error.
    try {
      await client.close();
    } catch (_) {
      // Nothing useful to tell the user this late.
    }
  }
}

/// Opens a PTY-backed shell and hands it to the terminal. The remote side
/// echoes what we type, so local echo stays off.
Future<void> _runShell(NetHost host, SSHClient client, _Target target) async {
  final SSHSession session;
  try {
    session = await client.shell(
      pty: const SSHPtyConfig(type: 'xterm-256color', width: 120, height: 40),
    );
  } catch (error) {
    host.errLine('无法打开远程 shell — $error');
    return;
  }

  final label = '${target.user}@${target.host}';
  final closed = Completer<void>();

  /// Set when the far end hung up normally, so the teardown below can tell a
  /// deliberate logout apart from a connection that broke.
  String? failure;

  void finish() {
    if (!closed.isCompleted) closed.complete();
  }

  void writeBytes(List<int> bytes) {
    session.write(Uint8List.fromList(bytes));
  }

  // Note: do NOT call `session.flush()` after a write.
  //
  // `SSHSession.flush()` ends up in `dart:io`'s `Socket.flush()`, which sets
  // `_isBound` on the socket's sink for as long as the flush is in flight
  // (`io_sink.dart`: `_isBound = true; ... whenComplete(() => _isBound = false)`).
  // The channel's own async upload loop sends through the *same* sink, so a
  // `write()` followed by a `flush()` races: the upload lands inside the flush
  // window and `socket.sink.add()` throws
  // `Bad state: StreamSink is bound to a stream`. That error is raised inside
  // dartssh2's `_uploadLoop` future, so it cannot be caught here — it takes the
  // whole session down, which is exactly what "SSH 会话已结束" was.
  //
  // `write()` already reaches the wire on its own: the upload loop sends as soon
  // as the byte is queued. There is nothing to flush.

  // `allowMalformed` is already set on the decoder, but an error anywhere in
  // the pipeline would otherwise be an unhandled async error *and* silently
  // stop the output. Surface it instead, and keep the session alive.
  final stdoutSub = session.stdout
      .cast<List<int>>()
      .transform(utf8Decoder)
      .listen(
        host.out,
        onError: (Object error) => host.errLine('[输出流错误] $error'),
      );
  final stderrSub = session.stderr
      .cast<List<int>>()
      .transform(utf8Decoder)
      .listen(
        host.out,
        onError: (Object error) => host.errLine('[错误流错误] $error'),
      );

  unawaited(
    session.done.then(
      (_) => finish(),
      onError: (Object error) {
        failure = '$error';
        finish();
      },
    ),
  );

  host.attach(NetAttachment(
    label: label,
    // Not `secret`: the remote PTY echoes what we send, so the characters do
    // reach the screen — they just must not be echoed a second time locally.
    echo: false,
    // The remote shell prints its own prompt (`root@server:~$ `) with no
    // trailing newline, so it becomes the start of the input row. Drawing our
    // `root@server` label in front of it would put the cursor after two
    // prompts.
    prompt: false,
    onLine: (line) async {
      // A real terminal's Enter key sends CR, not LF. Both end a line in
      // canonical mode, but only CR is understood once the remote is in raw
      // mode — inside `vi`, `less`, or any other full-screen program.
      writeBytes(<int>[...utf8.encode(line), 0x0d]);
    },
    // Ctrl+C belongs to the remote shell; only `.exit` hangs up.
    onInterrupt: () async {
      writeBytes(const <int>[0x03]);
    },
    // `finish()` alone: the caller's `client.close()` tears the connection down,
    // and that future is awaited so a failure can be handled. `session.close()`
    // is deliberately avoided — see the teardown note below.
    onClose: finish,
  ));

  host.note('—— SSH 会话已建立：$label ——');
  host.note('输入 .exit 断开，Ctrl+C 发送到远端。');

  await closed.future;

  await stdoutSub.cancel();
  await stderrSub.cancel();
  host.detach();

  // Deliberately no `session.close()`.
  //
  // `SSHSession.close()` is `void` and throws away the future it starts, so
  // anything that fails inside it becomes an unhandled async error. Sending the
  // channel's EOF/CLOSE to a peer that has already hung up does exactly that —
  // the packet is buffered and the real socket write lands afterwards, on a
  // socket the peer has closed, producing
  // `SocketException: Write failed (errno = 10053)` out of nowhere, long after
  // the session ended. The connection is closed by the caller's
  // `client.close()` instead, and that future *is* awaited.

  final code = session.exitCode;
  if (failure != null) {
    host.errLine('—— SSH 连接中断：$failure ——');
  } else if (code != null && code != 0) {
    host.errLine('—— SSH 会话已结束（远端退出码 $code）——');
  } else {
    host.note('—— SSH 会话已结束 ——');
  }
}

/// Runs a single remote command and streams its output.
Future<void> _runRemoteCommand(
  NetHost host,
  SSHClient client,
  String command,
) async {
  final SSHSession session;
  try {
    session = await client.execute(command);
  } catch (error) {
    host.errLine('远程命令执行失败 — $error');
    return;
  }

  host.beginTask(() => session.close());
  final stdoutDone =
      session.stdout.cast<List<int>>().transform(utf8Decoder).listen(host.out).asFuture<void>();
  final stderrDone =
      session.stderr.cast<List<int>>().transform(utf8Decoder).listen(host.out).asFuture<void>();

  try {
    await session.done;
    await stdoutDone;
    await stderrDone;
  } catch (error) {
    host.errLine('连接中断 — $error');
  } finally {
    host.endTask();
  }

  final code = session.exitCode;
  if (code != null && code != 0) host.note('远程命令退出码: $code');
}

// ---------------------------------------------------------------------------
// sftp
// ---------------------------------------------------------------------------

const String _sftpUsage = '''
用法: sftp [选项] [用户@]主机

  -P <端口>          端口，默认 22
  -l <用户>          用户名
  -i <私钥文件>      指定私钥
      --password <p> 直接给出密码
      --batch        不提示输入密码，认证失败就直接返回
  -k, --insecure     跳过主机密钥校验

先尝试私钥认证；没有可用的私钥、或私钥被拒绝时，会直接在终端里提示输入密码。

连接后进入 sftp 提示符，可用命令：

  ls [路径]              列出远程目录（-l 显示详情）
  cd <路径>              切换远程目录
  pwd                    显示远程当前目录
  cat <路径>             查看远程文本文件
  get <远程> [本地]      下载文件
  put <本地> [远程]      上传文件
  rm <路径>              删除远程文件
  mkdir <路径>           新建远程目录
  rmdir <路径>           删除远程目录
  rename <旧> <新>       重命名
  lls [路径]             列出本地目录
  lcd <路径>             切换本地目录
  lpwd                   显示本地当前目录
  help                   显示本帮助
  exit / .exit           断开连接
''';

Future<void> sftpCommand(List<String> argv, NetHost host) async {
  if (argv.isEmpty || argv.first == '-h' || argv.first == '--help') {
    host.out(_sftpUsage);
    return;
  }

  var port = 22;
  String? user;
  String? keyPath;
  String? password;
  var batchMode = false;
  var insecure = false;
  var targetArg = '';

  for (var i = 0; i < argv.length; i++) {
    final arg = argv[i];
    if (arg == '-P' || arg == '-p') {
      port = int.tryParse(valueAt(argv, ++i, arg)) ?? 22;
    } else if (arg == '-l') {
      user = valueAt(argv, ++i, arg);
    } else if (arg == '-i') {
      keyPath = valueAt(argv, ++i, arg);
    } else if (arg == '--password') {
      password = valueAt(argv, ++i, arg);
    } else if (arg == '--batch') {
      batchMode = true;
    } else if (arg == '--askpass') {
      // Accepted for compatibility: prompting is now the default.
    } else if (arg == '-k' || arg == '--insecure') {
      insecure = true;
    } else if (arg.startsWith('-')) {
      throw UsageException('sftp: 未知选项 $arg\n$_sftpUsage');
    } else {
      targetArg = arg;
    }
  }

  if (targetArg.isEmpty) throw UsageException('sftp: 缺少主机\n$_sftpUsage');

  final target = _parseTarget(targetArg, defaultPort: port, user: user);

  host.beginTask(() {});
  final client = await _openClient(
    host,
    target: target,
    password: password,
    batchMode: batchMode,
    keyPath: keyPath,
    insecure: insecure,
  );
  host.endTask();
  if (client == null) return;

  SftpClient sftp;
  try {
    sftp = await client.sftp();
  } catch (error) {
    host.errLine('无法启动 SFTP 子系统 — $error');
    await client.close();
    return;
  }

  final label = 'sftp:${target.user}@${target.host}';

  final String home;
  try {
    home = await sftp.absolute(target.path.isEmpty ? '.' : target.path);
  } catch (error) {
    host.errLine('无法进入远程目录 ${target.path}: $error');
    await sftp.close();
    await client.close();
    return;
  }

  var remoteCwd = home;
  var localCwd = host.cwd;

  Future<String> resolveRemote(String path) async {
    if (path.isEmpty || path == '.') return remoteCwd;
    if (path == '~') return home;
    if (path.startsWith('~/')) {
      return sftp.absolute('$home/${path.substring(2)}');
    }
    if (path.startsWith('/')) return sftp.absolute(path);
    final joined =
        remoteCwd.endsWith('/') ? '$remoteCwd$path' : '$remoteCwd/$path';
    return sftp.absolute(joined);
  }

  final closed = Completer<void>();
  void finish() {
    if (!closed.isCompleted) closed.complete();
  }

  host.note('—— 已连接 $label ——');
  host.note('输入 help 查看命令，exit 断开。');

  host.attach(NetAttachment(
    label: label,
    onLine: (line) async {
      final parts = tokenize(line);
      if (parts.isEmpty) return;
      final verb = parts.first.toLowerCase();
      final args = parts.sublist(1);

      try {
        switch (verb) {
          case 'exit':
          case 'quit':
          case '.exit':
            host.detach();
          case 'help':
          case '?':
            host.out(_sftpUsage);
          case 'pwd':
            host.outLine(remoteCwd);
          case 'lpwd':
            host.outLine(localCwd);
          case 'cd':
            final next = await resolveRemote(args.isEmpty ? '.' : args.first);
            final attrs = await sftp.stat(next);
            if (!attrs.isDirectory) {
              host.errLine('$next 不是目录');
            } else {
              remoteCwd = next;
            }
          case 'lcd':
            final next = args.isEmpty
                ? localCwd
                : host.resolvePath(args.first);
            final dir = Directory(next);
            if (await dir.exists()) {
              localCwd = dir.path;
            } else {
              host.errLine('本地目录不存在: $next');
            }
          case 'ls':
          case 'dir':
            final detailed = args.contains('-l') || args.contains('-la');
            final path = args.where((arg) => !arg.startsWith('-')).toList();
            final next = await resolveRemote(path.isEmpty ? '.' : path.first);
            final entries = await sftp.listdir(next);
            entries.sort((a, b) => a.filename.compareTo(b.filename));
            for (final entry in entries) {
              if (entry.filename == '.' || entry.filename == '..') continue;
              host.outLine(detailed
                  ? (entry.longname.isNotEmpty
                      ? entry.longname
                      : '${_permissions(entry.attr)}  ${entry.attr.size ?? 0}  ${entry.filename}')
                  : entry.filename);
            }
          case 'lls':
            final next = args.isEmpty ? localCwd : host.resolvePath(args.first);
            final entries = Directory(next).listSync();
            for (final entry in entries) {
              host.outLine(entry.path.split(Platform.pathSeparator).last);
            }
          case 'cat':
            if (args.isEmpty) throw UsageException('cat 需要文件路径');
            final next = await resolveRemote(args.first);
            final file = await sftp.open(next);
            try {
              final bytes = await file.readBytes();
              final text = utf8Decoder.convert(bytes);
              host.out(text.endsWith('\n') ? text : '$text\n');
            } finally {
              await file.close();
            }
          case 'stat':
            if (args.isEmpty) throw UsageException('stat 需要路径');
            final next = await resolveRemote(args.first);
            final attrs = await sftp.stat(next);
            host.outLine('路径:   $next');
            host.outLine('类型:   ${attrs.isDirectory ? '目录' : '文件'}');
            host.outLine('权限:   ${_permissions(attrs)}');
            host.outLine('大小:   ${humanBytes(attrs.size ?? 0)}');
            if (attrs.modifyTime != null) {
              host.outLine(
                '修改于: ${DateTime.fromMillisecondsSinceEpoch(attrs.modifyTime! * 1000)}',
              );
            }
          case 'get':
            if (args.isEmpty) throw UsageException('get 需要远程路径');
            final remotePath = await resolveRemote(args.first);
            final localName = args.length > 1
                ? args[1]
                : args.first.split('/').last;
            final localFile = File(host.resolvePath(localName));
            await localFile.parent.create(recursive: true);
            final bytes = await _download(sftp, remotePath, host, _baseName(localFile.path));
            await localFile.writeAsBytes(bytes);
            host.outLine('已下载 ${humanBytes(bytes.length)} → ${localFile.path}');
          case 'put':
            if (args.isEmpty) throw UsageException('put 需要本地路径');
            final localFile = File(host.resolvePath(args.first));
            if (!await localFile.exists()) {
              host.errLine('本地文件不存在: ${localFile.path}');
              break;
            }
            final remotePath = args.length > 1
                ? await resolveRemote(args[1])
                : await resolveRemote(args.first.split(Platform.pathSeparator).last);
            final sent = await _upload(sftp, localFile, remotePath);
            host.outLine('已上传 ${humanBytes(sent)} → $remotePath');
          case 'rm':
            if (args.isEmpty) throw UsageException('rm 需要路径');
            await sftp.remove(await resolveRemote(args.first));
            host.outLine('已删除 ${args.first}');
          case 'mkdir':
            if (args.isEmpty) throw UsageException('mkdir 需要路径');
            await sftp.mkdir(await resolveRemote(args.first));
            host.outLine('已创建 ${args.first}');
          case 'rmdir':
            if (args.isEmpty) throw UsageException('rmdir 需要路径');
            await sftp.rmdir(await resolveRemote(args.first));
            host.outLine('已删除目录 ${args.first}');
          case 'rename':
            if (args.length < 2) throw UsageException('rename 需要两个路径');
            await sftp.rename(
              await resolveRemote(args[0]),
              await resolveRemote(args[1]),
            );
            host.outLine('已重命名 ${args[0]} → ${args[1]}');
          default:
            host.errLine('未知命令: $verb（输入 help 查看可用命令）');
        }
      } catch (error) {
        host.errLine('$verb: $error');
      }
    },
    onClose: finish,
  ));

  // Also end the session if the transport drops on its own.
  unawaited(client.done.then((_) => finish(), onError: (Object _) => finish()));

  await closed.future;

  await sftp.close();
  await client.close();
  host.detach();
  host.note('—— SFTP 会话已结束 ——');
}

Future<Uint8List> _download(
  SftpClient sftp,
  String remotePath,
  NetHost host,
  String label,
) async {
  final file = await sftp.open(remotePath);
  try {
    final buffer = BytesBuilder(copy: false);
    var received = 0;
    final clock = Stopwatch()..start();
    await for (final chunk in file.read()) {
      buffer.add(chunk);
      received += chunk.length;
      final seconds = clock.elapsedMilliseconds / 1000;
      final rate =
          seconds > 0.05 ? humanBytes((received / seconds).round()) : '--';
      host.out('\r${padRight(label, 24)} ${humanBytes(received).padLeft(10)} '
          '$rate/s');
    }
    clock.stop();
    host.out('\n');
    return buffer.takeBytes();
  } finally {
    await file.close();
  }
}

Future<int> _upload(SftpClient sftp, File local, String remotePath) async {
  final total = await local.length();
  final file = await sftp.open(
    remotePath,
    mode: SftpFileOpenMode.create |
        SftpFileOpenMode.write |
        SftpFileOpenMode.truncate,
  );
  try {
    await file
        .write(local.openRead().map(Uint8List.fromList))
        .done;
  } finally {
    await file.close();
  }
  return total;
}

/// Last path segment, for either separator.
String _baseName(String path) =>
    path.split(RegExp(r'[/\\]')).where((part) => part.isNotEmpty).lastOrNull ??
    path;

String _permissions(SftpFileAttrs attrs) {
  final mode = attrs.mode;
  String flag(bool? value, String letter) => (value ?? false) ? letter : '-';
  return '${attrs.isDirectory ? 'd' : attrs.isSymbolicLink ? 'l' : '-'}'
      '${flag(mode?.userRead, 'r')}'
      '${flag(mode?.userWrite, 'w')}'
      '${flag(mode?.userExecute, 'x')}'
      '${flag(mode?.groupRead, 'r')}'
      '${flag(mode?.groupWrite, 'w')}'
      '${flag(mode?.groupExecute, 'x')}'
      '${flag(mode?.otherRead, 'r')}'
      '${flag(mode?.otherWrite, 'w')}'
      '${flag(mode?.otherExecute, 'x')}';
}

// ---------------------------------------------------------------------------
// scp
// ---------------------------------------------------------------------------

const String _scpUsage = '''
用法: scp [选项] <源> <目标>

  -P <端口>          端口，默认 22
  -l <用户>          用户名
  -i <私钥文件>      指定私钥
      --password <p> 直接给出密码
      --batch        不提示输入密码，认证失败就直接返回
  -k, --insecure     跳过主机密钥校验

先尝试私钥认证；没有可用的私钥、或私钥被拒绝时，会直接在终端里提示输入密码。

远端写成 [用户@]主机:路径。支持本地上传与下载；不支持远端到远端的直传。

示例: scp ./app.tar.gz user@example.com:/tmp/
      scp user@example.com:/var/log/syslog ./syslog.txt
''';

Future<void> scpCommand(List<String> argv, NetHost host) async {
  if (argv.isEmpty || argv.first == '-h' || argv.first == '--help') {
    host.out(_scpUsage);
    return;
  }

  var port = 22;
  String? user;
  String? keyPath;
  String? password;
  var batchMode = false;
  var insecure = false;
  final positional = <String>[];

  for (var i = 0; i < argv.length; i++) {
    final arg = argv[i];
    if (arg == '-P' || arg == '-p') {
      port = int.tryParse(valueAt(argv, ++i, arg)) ?? 22;
    } else if (arg == '-l') {
      user = valueAt(argv, ++i, arg);
    } else if (arg == '-i') {
      keyPath = valueAt(argv, ++i, arg);
    } else if (arg == '--password') {
      password = valueAt(argv, ++i, arg);
    } else if (arg == '--batch') {
      batchMode = true;
    } else if (arg == '--askpass') {
      // Accepted for compatibility: prompting is now the default.
    } else if (arg == '-k' || arg == '--insecure') {
      insecure = true;
    } else if (arg.startsWith('-')) {
      throw UsageException('scp: 未知选项 $arg\n$_scpUsage');
    } else {
      positional.add(arg);
    }
  }

  if (positional.length < 2) throw UsageException('scp: 需要源和目标\n$_scpUsage');

  final source = positional[0];
  final destination = positional[1];
  final sourceRemote = _isRemoteSpec(source);
  final destinationRemote = _isRemoteSpec(destination);

  if (sourceRemote && destinationRemote) {
    host.errLine('scp: 暂不支持远端到远端的直传。');
    host.note('请先下载到本地，再上传到另一台主机。');
    return;
  }
  if (!sourceRemote && !destinationRemote) {
    host.errLine('scp: 源和目标都是本地路径。');
    host.note('至少有一端要写成 用户@主机:路径。');
    return;
  }

  final spec = sourceRemote ? source : destination;
  final target = _parseTarget(spec, defaultPort: port, user: user);
  if (target.path.isEmpty) {
    throw UsageException('scp: 远端路径为空，请写成 主机:/路径 的形式。\n$_scpUsage');
  }

  host.beginTask(() {});
  final client = await _openClient(
    host,
    target: target,
    password: password,
    batchMode: batchMode,
    keyPath: keyPath,
    insecure: insecure,
  );
  host.endTask();
  if (client == null) return;

  SftpClient sftp;
  try {
    sftp = await client.sftp();
  } catch (error) {
    host.errLine('无法启动 SFTP 子系统 — $error');
    await client.close();
    return;
  }

  try {
    var remotePath = target.path;
    if (remotePath.endsWith('/')) {
      final name = sourceRemote
          ? source.split('/').last
          : source.split(RegExp(r'[/\\]')).last;
      remotePath = '$remotePath$name';
    }

    if (sourceRemote) {
      final localFile = File(host.resolvePath(destination));
      await localFile.parent.create(recursive: true);
      final bytes = await _download(sftp, remotePath, host, _baseName(localFile.path));
      await localFile.writeAsBytes(bytes);
      host.outLine('已下载 ${humanBytes(bytes.length)} → ${localFile.path}');
    } else {
      final localFile = File(host.resolvePath(source));
      if (!await localFile.exists()) {
        host.errLine('本地文件不存在: ${localFile.path}');
        return;
      }
      final sent = await _upload(sftp, localFile, remotePath);
      host.outLine('已上传 ${humanBytes(sent)} → '
          '${target.user}@${target.host}:$remotePath');
    }
  } catch (error) {
    host.errLine('scp: $error');
  } finally {
    await sftp.close();
    await client.close();
  }
}
