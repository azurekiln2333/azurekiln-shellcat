// Drives the app's real `sshCommand` against the local fake SSH server, so the
// interactive-shell path can be reproduced and observed without a real host.
//
//   dart run .workbuddy-ai/tools/ssh_probe.dart <port>
//
// Prints everything the backend emits, and reports whether the session survived
// the first command.

import 'dart:async';
import 'dart:io';

import 'package:terminax/net/net_host.dart';
import 'package:terminax/net/net_ssh.dart';

/// Records everything the backend writes, and lets the script act as the user.
class ProbeHost implements NetHost {
  final List<String> log = <String>[];
  NetAttachment? attachment;
  bool busy = false;

  void _add(String text) {
    log.add(text);
    stdout.write(text);
  }

  @override
  String get cwd => '.';

  @override
  String resolvePath(String path) => path;

  @override
  void out(String text) => _add(text);

  @override
  void outLine(String text) => _add('$text\n');

  @override
  void errLine(String text) => _add('[err] $text\n');

  @override
  void note(String text) => _add('[note] $text\n');

  @override
  void beginTask(void Function() cancel) => busy = true;

  @override
  void endTask() => busy = false;

  @override
  void attach(NetAttachment attachment) {
    this.attachment = attachment;
  }

  @override
  void detach() {
    attachment = null;
  }
}

Future<void> main(List<String> argv) async {
  final port = argv.isEmpty ? '2222' : argv.first;
  final host = ProbeHost();

  final running = sshCommand(
    <String>['-p', port, '--password', 'demo', 'demo@127.0.0.1'],
    host,
  );

  // Wait for the shell to come up and hand us the input line.
  for (var i = 0; i < 100 && host.attachment == null; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }

  final attachment = host.attachment;
  if (attachment == null) {
    print('\n*** PROBE: no attachment — the shell never opened ***');
    await running.timeout(const Duration(seconds: 5), onTimeout: () {});
    return;
  }

  print('\n*** PROBE: attached, label=${attachment.label} '
      'echo=${attachment.echo} ***');

  print('\n*** PROBE: sending a command ***');
  await attachment.onLine('echo hello');

  await Future<void>.delayed(const Duration(seconds: 2));

  print('\n*** PROBE: still attached? ${host.attachment != null} ***');
  if (host.attachment == null) {
    print('*** PROBE: the session ended after one command ***');
  }

  host.attachment?.onClose();
  await running.timeout(const Duration(seconds: 5), onTimeout: () {});

  print('\n*** PROBE: transcript ***');
  for (final line in host.log) {
    print('  | $line');
  }
}
