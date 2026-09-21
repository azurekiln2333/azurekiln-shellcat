import 'package:flutter_test/flutter_test.dart';
import 'package:terminax/models/terminal_session.dart';
import 'package:terminax/net/net_host.dart';
import 'package:terminax/shell/local_shell.dart';
import 'package:terminax/shell/virtual_shell.dart';

/// Collects everything a backend emits for one command.
Future<String> run(VirtualShellBackend shell, String command) async {
  final buffer = StringBuffer();
  final subscription = shell.output.listen((chunk) => buffer.write(chunk.text));
  await shell.execute(command);
  await Future<void>.delayed(Duration.zero);
  await subscription.cancel();
  return buffer.toString();
}

void main() {
  group('prompt shows the home directory as ~', () {
    test('sandbox shell compacts home and leaves other paths alone', () async {
      final shell = VirtualShellBackend();

      expect(shell.cwd, '/home/guest');
      expect(shell.displayCwd, '~');
      expect(shell.prompt, r'~$');

      await shell.execute('cd /etc');
      expect(shell.cwd, '/etc');
      expect(shell.displayCwd, '/etc');
      expect(shell.prompt, r'/etc$');

      // A path *inside* home keeps the rest of the path after the tilde.
      await shell.execute('cd /home/guest/projects');
      expect(shell.displayCwd, '~/projects');

      // `cd` with no argument goes home.
      await shell.execute('cd');
      expect(shell.displayCwd, '~');
    });

    test('a path that merely starts with the home name is not compacted', () {
      final shell = VirtualShellBackend();
      // `/home/guestbook` must not become `~book`.
      expect(shell.compactPath('/home/guestbook'), '/home/guestbook');
      expect(shell.compactPath('/home/guest/x'), '~/x');
      expect(shell.compactPath('/home/guest'), '~');
      expect(shell.compactPath('/home'), '/home');
    });

    test('pwd still prints the absolute path', () async {
      final shell = VirtualShellBackend();
      expect(await run(shell, 'pwd'), contains('/home/guest'));
    });

    test('the local shell starts in a home directory shown as ~', () {
      final shell = createLocalShell();
      expect(shell.cwd, isNotEmpty);
      // The whole point: a long device path such as /storage/Users/me must not
      // be dumped into the prompt.
      expect(shell.displayCwd, '~');
      expect(shell.prompt, contains('~'));
    });
  });

  group('an unknown command', () {
    test('is reported the way a real shell reports it', () async {
      final shell = VirtualShellBackend();
      final output = await run(shell, 'git status');

      // One line, in the same `program: message` shape `ls` and `cd` use. The
      // reply used to append a paragraph explaining that this is a sandbox —
      // which the banner had already said, and which the built-in network
      // tools made untrue anyway.
      expect(output.trim(), 'git: command not found');
    });
  });

  group('ssh usage', () {
    test('documents the automatic password prompt and --batch', () async {
      final shell = VirtualShellBackend();
      final help = await run(shell, 'ssh -h');

      expect(help, contains('--batch'));
      expect(help, contains('提示输入'));
      // `--askpass` used to be required; the help must no longer imply that.
      expect(help, isNot(contains('--askpass')));
    });

    test('sftp and scp document the same behaviour', () async {
      final shell = VirtualShellBackend();
      expect(await run(shell, 'sftp -h'), contains('--batch'));
      expect(await run(shell, 'scp -h'), contains('--batch'));
    });
  });

  group('line splitting', () {
    /// A session with an empty buffer, ready to be fed raw output.
    TerminalSession blankSession() {
      final session = TerminalSession(
        id: 'test',
        title: 'test',
        backend: VirtualShellBackend(),
      );
      // The constructor appends a "ready" notice; start from nothing.
      session.clear();
      return session;
    }

    List<String> committed(TerminalSession session) =>
        session.lines.map((line) => line.text).toList();

    String pending(TerminalSession session) =>
        session.pendingSegments.map((segment) => segment.text).join();

    test('a CRLF-terminated line is committed, not swallowed', () async {
      final session = blankSession();
      addTearDown(session.dispose);

      // Regression guard: treating `\r` as a row restart clears the row that
      // was appended a moment earlier, so every CRLF line vanished and the
      // buffer filled with blank rows. CRLF is what a PTY — and therefore SSH,
      // telnet and most network protocols — actually sends.
      (session.backend as NetHost).out('Last login: now\r\n');
      (session.backend as NetHost).out('root@server:~# ');
      await Future<void>.delayed(Duration.zero);

      expect(committed(session), <String>['Last login: now']);
      expect(pending(session), 'root@server:~# ');
    });

    test('a CRLF split across chunks still commits one line', () async {
      final session = blankSession();
      addTearDown(session.dispose);

      // The `\r` and the `\n` can land in different chunks, so the decision
      // cannot be made when the `\r` is seen.
      (session.backend as NetHost).out('half a line\r');
      (session.backend as NetHost).out('\nnext\r\n');
      await Future<void>.delayed(Duration.zero);

      expect(committed(session), <String>['half a line', 'next']);
      expect(pending(session), isEmpty);
    });

    test('a bare CR restarts the row instead of committing it', () async {
      final session = blankSession();
      addTearDown(session.dispose);

      // A progress bar redraws in place: no new line, the row is replaced.
      (session.backend as NetHost).out(' 40%\r');
      (session.backend as NetHost).out(' 80%\r');
      (session.backend as NetHost).out('100% done\n');
      await Future<void>.delayed(Duration.zero);

      expect(committed(session), <String>['100% done']);
    });

    test('a blank line is preserved', () async {
      final session = blankSession();
      addTearDown(session.dispose);

      (session.backend as NetHost).out('a\n\nb\n');
      await Future<void>.delayed(Duration.zero);

      expect(committed(session), <String>['a', '', 'b']);
    });
  });
}
