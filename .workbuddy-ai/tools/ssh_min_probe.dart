// Minimal dartssh2-only probe: no Terminax code involved.
//
// Wraps the socket so that any `addStream` on it — the thing that binds the
// sink and makes the next `add` throw "StreamSink is bound to a stream" —
// prints the stack trace of its caller.
//
//   dart run .workbuddy-ai/tools/ssh_min_probe.dart <port>

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';

class LoggingSink implements StreamSink<List<int>> {
  LoggingSink(this._inner);

  final StreamSink<List<int>> _inner;

  @override
  void add(List<int> data) => _inner.add(data);

  @override
  void addError(Object error, [StackTrace? stackTrace]) =>
      _inner.addError(error, stackTrace);

  @override
  Future<void> addStream(Stream<List<int>> stream) {
    print('!!!! addStream CALLED ON THE SOCKET');
    print(StackTrace.current);
    return _inner.addStream(stream);
  }

  @override
  Future<void> close() => _inner.close();

  @override
  Future<void> get done => _inner.done;
}

class LoggingSocket implements SSHSocket {
  LoggingSocket(this._inner);

  final SSHSocket _inner;
  late final StreamSink<List<int>> _sink = LoggingSink(_inner.sink);

  @override
  Stream<Uint8List> get stream => _inner.stream;

  @override
  StreamSink<List<int>> get sink => _sink;

  @override
  Future<void> get done => _inner.done;

  @override
  Future<void> close() => _inner.close();

  @override
  void destroy() => _inner.destroy();

  @override
  Future<void> flush() => _inner.flush();
}

Future<void> main(List<String> argv) async {
  final port = argv.isEmpty ? 2222 : int.parse(argv.first);

  final inner = await SSHSocket.connect('127.0.0.1', port);
  final client = SSHClient(
    LoggingSocket(inner),
    username: 'demo',
    onPasswordRequest: () => 'demo',
  );

  await client.authenticated;
  print('authenticated');

  final session = await client.shell(
    pty: const SSHPtyConfig(type: 'xterm-256color', width: 120, height: 40),
  );
  print('shell opened');

  session.stdout.listen(
    (bytes) => stdout.write(utf8.decode(bytes, allowMalformed: true)),
    onError: (Object error) => print('stdout error: $error'),
  );
  session.stderr.listen(
    (bytes) => print('stderr: ${utf8.decode(bytes, allowMalformed: true)}'),
    onError: (Object error) => print('stderr error: $error'),
  );
  unawaited(session.done.then(
    (_) => print('!!! SESSION DONE (exitCode=${session.exitCode})'),
    onError: (Object error) => print('!!! SESSION DONE WITH ERROR: $error'),
  ));

  await Future<void>.delayed(const Duration(seconds: 1));
  print('\n--- writing a command (CR), NO flush ---');
  session.write(Uint8List.fromList(<int>[...utf8.encode('echo hello'), 0x0d]));

  await Future<void>.delayed(const Duration(seconds: 2));
  print('\n--- still alive? writing again, NO flush ---');
  try {
    session.write(Uint8List.fromList(<int>[...utf8.encode('echo again'), 0x0d]));
  } catch (error) {
    print('second write threw: $error');
  }

  await Future<void>.delayed(const Duration(seconds: 1));
  print('\n--- now WITH flush, to see if it breaks the next write ---');
  try {
    session.write(Uint8List.fromList(<int>[...utf8.encode('echo third'), 0x0d]));
    await session.flush();
    print('write+flush returned normally');
  } catch (error) {
    print('write+flush threw: $error');
  }

  await Future<void>.delayed(const Duration(seconds: 2));
  client.close();
}
