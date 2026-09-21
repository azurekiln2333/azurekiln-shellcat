/// Platform-neutral contracts shared by the network tools and the shell
/// backend that hosts them.
///
/// Nothing in this file may import `dart:io`: it is compiled for Web as well,
/// where the real implementations live behind `net.dart`.
library;

/// Version string used in `User-Agent` headers and tool banners.
const String kTerminaxVersion = '1.0.0';

/// Every command name (and alias) owned by the network toolkit.
///
/// `isNetworkCommand` recognises exactly these, so the shell backend can tell
/// "unknown command" apart from "network tool that this platform can't run".
const Set<String> kNetworkToolNames = <String>{
  'curl',
  'wget',
  'dig',
  'nslookup',
  'host',
  'nc',
  'netcat',
  'telnet',
  'ping',
  'traceroute',
  'tracert',
  'ssh',
  'sftp',
  'scp',
};

/// Block appended to every backend's `help` output.
const String kNetworkToolsHelp = '''
网络工具（应用内置，不依赖系统是否安装）:
  curl [选项] <url>           HTTP 客户端：-X -H -d -I -o -L -u -k -s -v -m
  wget [-O 文件] <url>        下载文件，带进度条
  dig [@解析器] [类型] <域名>  DNS 查询：A AAAA CNAME MX TXT NS SOA PTR SRV CAA
  nslookup [-type=类型] <域名> DNS 查询，nslookup 风格输出
  nc [-vz] <主机> <端口>      原始 TCP 连接；-z 只探测，-l 监听
  telnet <主机> [端口]        Telnet 客户端，默认端口 23
  ping [-c 次数] <主机>       TCP 往返延迟探测
  traceroute <主机>           逐跳路由（调用系统 tracert / traceroute）
  ssh [用户@]主机 [命令]      SSH 登录 / 执行远程命令
  sftp [用户@]主机            SFTP 交互式文件传输
  scp <源> <目标>             基于 SFTP 的单次文件传输

用 `<工具> -h` 查看某个工具的完整用法，例如 `curl -h`。''';

/// A hand-off from the toolkit to the terminal while an interactive connection
/// (netcat, telnet, an SSH shell, an SFTP prompt) owns the input line.
class NetAttachment {
  const NetAttachment({
    required this.label,
    required this.onLine,
    required this.onClose,
    this.echo = true,
    this.secret = false,
    this.prompt = true,
    this.onInterrupt,
  });

  /// What Ctrl+C should do while attached.
  ///
  /// A real terminal sends the interrupt character (0x03) down the wire and
  /// lets the far end deal with it — that is how `^C` stops a runaway command
  /// inside an `ssh` session. Only when this is null does the terminal treat
  /// Ctrl+C as "leave interactive mode and hang up".
  final Future<void> Function()? onInterrupt;

  /// Shown as the prompt while attached, e.g. `example.com:80`.
  final String label;

  /// Echo the typed line into the terminal buffer. Turn off when the far end
  /// echoes it back itself, so it is not printed twice.
  final bool echo;

  /// Whether to draw a prompt of our own on the input row.
  ///
  /// Off when the far end supplies its own and prints it as ordinary output —
  /// an `ssh` shell prints `root@server:~$ ` with no newline, so that text
  /// already sits at the start of the input row. Drawing [label] in front of it
  /// as well leaves the cursor sitting after two prompts, which is not what any
  /// real terminal looks like.
  final bool prompt;

  /// Mask the typed characters as they are entered, and keep the value out of
  /// the scrollback and the command history.
  ///
  /// Separate from [echo] on purpose. An interactive `ssh` shell has
  /// `echo: false` (the remote PTY echoes, so echoing locally would double
  /// every command) but is *not* a secret — masking it would hide the user's
  /// own typing. A password prompt is both: `echo: false, secret: true`.
  final bool secret;

  /// Receives one submitted line.
  final Future<void> Function(String line) onLine;

  /// Tears the connection down when the user leaves interactive mode.
  final void Function() onClose;
}

/// Everything a network tool needs from the shell backend that owns it.
abstract class NetHost {
  /// Directory used to resolve relative file paths (`curl -o`, `wget -O`).
  String get cwd;

  /// Resolves [path] against [cwd] using the backend's own rules.
  String resolvePath(String path);

  /// Writes [text] verbatim; no newline is appended. A leading `\r` restarts
  /// the current row, which is how the progress bars redraw themselves.
  void out(String text);

  /// Writes a stdout line.
  void outLine(String text);

  /// Writes a stderr line.
  void errLine(String text);

  /// Writes a dimmed, app-generated note: status lines, progress, hints.
  void note(String text);

  /// Marks the backend busy and registers the Ctrl+C handler.
  void beginTask(void Function() cancel);

  /// Clears the busy flag and the cancel handler.
  void endTask();

  /// Switches the terminal into interactive mode.
  void attach(NetAttachment attachment);

  /// Leaves interactive mode, running the attachment's teardown.
  void detach();
}

/// Quote-aware whitespace splitter shared by every network tool.
///
/// Handles both quote styles, keeps empty quoted strings (`""` yields `''`),
/// and never throws on an unterminated quote — it just runs to the end.
List<String> tokenize(String input) {
  final tokens = <String>[];
  final buffer = StringBuffer();
  var quote = '';
  var hasToken = false;

  for (var i = 0; i < input.length; i++) {
    final char = input[i];

    if (quote.isNotEmpty) {
      if (char == quote) {
        quote = '';
      } else {
        buffer.write(char);
      }
      continue;
    }

    if (char == '"' || char == "'") {
      quote = char;
      hasToken = true;
      continue;
    }

    if (char == ' ' || char == '\t') {
      if (hasToken) {
        tokens.add(buffer.toString());
        buffer.clear();
        hasToken = false;
      }
      continue;
    }

    buffer.write(char);
    hasToken = true;
  }

  if (hasToken) tokens.add(buffer.toString());
  return tokens;
}

/// Renders a byte count the way `wget` / `curl` do.
String humanBytes(int bytes) {
  if (bytes < 0) return '未知';
  if (bytes < 1024) return '$bytes B';
  const List<String> units = <String>['KB', 'MB', 'GB', 'TB'];
  var value = bytes / 1024;
  var unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  return '${value.toStringAsFixed(value >= 100 ? 0 : 1)} ${units[unit]}';
}

/// Left-aligns [text] inside [width] columns, truncating with an ellipsis when
/// it does not fit. Used instead of tab characters, which Flutter's text
/// engine renders inconsistently.
String padRight(String text, int width) {
  if (text.length >= width) {
    if (width <= 3) return text.substring(0, width);
    return '${text.substring(0, width - 3)}...';
  }
  return text.padRight(width);
}

/// `YYYY-MM-DD HH:MM:SS` for tool banners.
String timestamp() {
  final now = DateTime.now();
  String two(int value) => value.toString().padLeft(2, '0');
  return '${now.year}-${two(now.month)}-${two(now.day)} '
      '${two(now.hour)}:${two(now.minute)}:${two(now.second)}';
}
