// End-to-end test of the interactive `ssh` shell against a real SSH server.
//
// This exists because the bug it guards against is invisible to unit tests: the
// shell looked correct, and the failure only appeared when a command was
// actually sent down a live connection. Sending a line used to throw
// `Bad state: StreamSink is bound to a stream` from inside dartssh2's upload
// loop — which cannot be caught from application code — and that took the whole
// session down ("—— SSH 会话已结束 ——" the moment you ran anything).
//
// The server is `fake_sshd.py` (paramiko), so no external host is needed. When
// the Python tooling is not present the test skips rather than fails: it is a
// useful guard, not a prerequisite for running the suite.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:terminax/net/net_host.dart';
import 'package:terminax/net/net_ssh.dart';

/// Collects what the backend writes and lets the test act as the user.
class _ProbeHost implements NetHost {
  final StringBuffer output = StringBuffer();
  NetAttachment? attachment;
  bool busy = false;

  @override
  String get cwd => '.';

  @override
  String resolvePath(String path) => path;

  @override
  void out(String text) => output.write(text);

  @override
  void outLine(String text) => output.write('$text\n');

  @override
  void errLine(String text) => output.write('[err] $text\n');

  @override
  void note(String text) => output.write('[note] $text\n');

  @override
  void beginTask(void Function() cancel) => busy = true;

  @override
  void endTask() => busy = false;

  @override
  void attach(NetAttachment attachment) => this.attachment = attachment;

  @override
  void detach() => attachment = null;
}

/// Finds a Python interpreter that has paramiko, or null.
Future<String?> _findServerPython(List<String> candidates) async {
  for (final candidate in candidates) {
    if (!File(candidate).existsSync()) continue;
    try {
      final probe = await Process.run(candidate, <String>['-c', 'import paramiko']);
      if (probe.exitCode == 0) return candidate;
    } catch (_) {
      // Try the next candidate.
    }
  }
  return null;
}

/// An unused local port. There is a small race between closing this and the
/// server binding it, which is acceptable for a local test.
Future<int> _freePort() async {
  final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  final port = socket.port;
  await socket.close();
  return port;
}

void main() {
  final home = Platform.environment['USERPROFILE'] ??
      Platform.environment['HOME'] ??
      '';
  final venvPython = '$home\\.workbuddy-ai\\binaries\\python\\envs\\default'
      '\\Scripts\\python.exe';
  final serverScript =
      '${Directory.current.path}\\.workbuddy-ai\\tools\\fake_sshd.py';

  late String python;
  late Process server;
  late int port;
  late File logFile;

  setUpAll(() async {
    python = await _findServerPython(<String>[venvPython, 'python', 'python3']) ??
        '';
  });

  setUp(() async {
    if (python.isEmpty || !File(serverScript).existsSync()) return;
    port = await _freePort();
    logFile = File(
      '${Directory.systemTemp.path}${Platform.pathSeparator}'
      'terminax_fake_sshd_$port.log',
    );
    server = await Process.start(python, <String>[
      serverScript,
      '$port',
      logFile.path,
    ]);

    // Wait for the listener by watching the server's own log. Do not probe with
    // a throwaway socket: opening and immediately destroying one mid-handshake
    // leaves paramiko in a state that makes the next real connection fail with
    // "Write failed (errno 10053)".
    final deadline = DateTime.now().add(const Duration(seconds: 30));
    while (DateTime.now().isBefore(deadline)) {
      if (logFile.existsSync() &&
          logFile.readAsStringSync().contains('listening on')) {
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    fail('the fake SSH server never started listening');
  });

  tearDown(() async {
    if (python.isEmpty || !File(serverScript).existsSync()) return;
    server.kill();
    await server.exitCode.timeout(
      const Duration(seconds: 10),
      onTimeout: () => -1,
    );
  });

  test('a command sent to an interactive shell does not kill the session', () async {
    if (python.isEmpty || !File(serverScript).existsSync()) {
      markTestSkipped('paramiko or fake_sshd.py not available');
      return;
    }

    final host = _ProbeHost();
    final running = sshCommand(
      <String>['-p', '$port', '--password', 'demo', 'demo@127.0.0.1'],
      host,
    );

    // Wait for the shell to hand us the input line.
    final deadline = DateTime.now().add(const Duration(seconds: 30));
    while (host.attachment == null && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }

    final attachment = host.attachment;
    expect(attachment, isNotNull, reason: 'the ssh shell never opened');

    await attachment!.onLine('echo hello');
    await Future<void>.delayed(const Duration(milliseconds: 800));

    // The regression: the session must survive the first command. Previously
    // the write+flush race threw inside dartssh2 and tore the session down.
    expect(
      host.attachment,
      isNotNull,
      reason: 'the session ended after one command — the write path is broken',
    );
    expect(host.output.toString(), contains('ran: echo hello'));
    expect(host.output.toString(), isNot(contains('会话已结束')));

    // And a second command still works, so the connection is genuinely alive.
    await attachment.onLine('echo again');
    await Future<void>.delayed(const Duration(milliseconds: 800));

    expect(host.attachment, isNotNull);
    expect(host.output.toString(), contains('ran: echo again'));

    host.attachment?.onClose();
    await running.timeout(const Duration(seconds: 15), onTimeout: () {});
  });

  test('a non-echoing shell is not treated as a secret prompt', () async {
    if (python.isEmpty || !File(serverScript).existsSync()) {
      markTestSkipped('paramiko or fake_sshd.py not available');
      return;
    }

    final host = _ProbeHost();
    final running = sshCommand(
      <String>['-p', '$port', '--password', 'demo', 'demo@127.0.0.1'],
      host,
    );

    final deadline = DateTime.now().add(const Duration(seconds: 30));
    while (host.attachment == null && DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }

    final attachment = host.attachment;
    expect(attachment, isNotNull);
    // The remote PTY echoes, so local echo is off — but that must not be read
    // as "this is a password", or the user's own typing gets masked.
    expect(attachment!.echo, isFalse);
    expect(attachment.secret, isFalse);

    host.attachment?.onClose();
    await running.timeout(const Duration(seconds: 15), onTimeout: () {});
  });
}
