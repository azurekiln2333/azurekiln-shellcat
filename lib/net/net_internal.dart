import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'net_host.dart';

/// Thrown for malformed command lines. The message is printed verbatim, so it
/// doubles as the usage text for the tool that raised it.
class UsageException implements Exception {
  UsageException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Reads `argv[index]`, reporting a missing operand for [option].
String valueAt(List<String> argv, int index, String option) {
  if (index >= argv.length) throw UsageException('$option 需要一个参数');
  return argv[index];
}

/// Adds a scheme when the user typed a bare host, then validates the result.
Uri parseUrl(String raw, {String scheme = 'http'}) {
  var text = raw.trim();
  if (text.isEmpty) throw UsageException('缺少 URL');
  if (!text.contains('://')) text = '$scheme://$text';
  final uri = Uri.parse(text);
  if (uri.host.isEmpty) throw UsageException('无法解析 URL: $raw');
  return uri;
}

/// An [HttpClient] configured for one tool invocation.
HttpClient httpClient({bool insecure = false, Duration? timeout}) {
  final client = HttpClient()
    ..connectionTimeout = timeout ?? const Duration(seconds: 20)
    ..userAgent = 'terminax/$kTerminaxVersion';
  if (insecure) {
    client.badCertificateCallback = (cert, host, port) => true;
  }
  return client;
}

/// Resolves [host] to its first IP address, or null when DNS fails.
Future<String?> firstAddress(String host) async {
  try {
    final addresses = await InternetAddress.lookup(host);
    if (addresses.isNotEmpty) return addresses.first.address;
  } catch (_) {
    // Callers report the failure with tool-specific wording.
  }
  return null;
}

/// Locates an executable, trying each candidate name in order.
Future<String?> findBinary(List<String> names) async {
  final locator = Platform.isWindows ? 'where' : 'which';
  for (final name in names) {
    try {
      final result = await Process.run(locator, <String>[name]);
      if (result.exitCode != 0) continue;
      final first =
          '${result.stdout}'.trim().split(RegExp(r'\r?\n')).first.trim();
      if (first.isNotEmpty) return first;
    } catch (_) {
      continue;
    }
  }
  return null;
}

/// Windows console tools (`tracert`, `ping`, `nslookup`) emit bytes in the
/// system ANSI code page, not UTF-8, so decoding them as UTF-8 would produce
/// mojibake on a Chinese Windows install.
Converter<List<int>, String> consoleDecoder() => systemEncoding.decoder;

/// OpenSSH, SFTP servers and the network tools themselves all speak UTF-8.
const Converter<List<int>, String> utf8Decoder =
    Utf8Decoder(allowMalformed: true);

/// Streams a child process into [host], wiring Ctrl+C to a graceful kill.
Future<int> runProcess(
  NetHost host,
  String binary,
  List<String> args, {
  required Converter<List<int>, String> decoder,
}) async {
  final Process process;
  try {
    process = await Process.start(binary, args);
  } catch (error) {
    host.errLine('无法启动 $binary: $error');
    return -1;
  }

  host.beginTask(() => process.kill(ProcessSignal.sigterm));

  final stdoutDone =
      process.stdout.transform(decoder).listen(host.out).asFuture<void>();
  final stderrDone = process.stderr
      .transform(decoder)
      .listen((text) => host.errLine(text.trimRight()))
      .asFuture<void>();

  final code = await process.exitCode;
  try {
    await stdoutDone;
    await stderrDone;
  } catch (_) {
    // A killed process tears its pipes down mid-stream; not worth reporting.
  }
  host.endTask();
  return code;
}
