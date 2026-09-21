import 'net_host.dart';

/// Reports that the network tools need a real socket stack.
///
/// The browser sandbox cannot open raw TCP connections, resolve arbitrary DNS
/// record types, or run the system OpenSSH client, so every tool degrades to a
/// clear explanation instead of silently doing nothing.
bool isNetworkCommand(String command) {
  final argv = tokenize(command);
  if (argv.isEmpty) return false;
  return kNetworkToolNames.contains(argv.first.toLowerCase());
}

/// Returns true when [command] names a network tool, after explaining that this
/// platform cannot run it.
Future<bool> runNetworkCommand(String command, NetHost host) async {
  final argv = tokenize(command);
  if (argv.isEmpty) return false;

  final tool = argv.first.toLowerCase();
  if (!kNetworkToolNames.contains(tool)) return false;

  host.errLine('$tool: 当前平台（Web）无法运行网络工具。');
  host.note('浏览器沙箱不允许建立原始 TCP / UDP 连接，也无法调用系统命令。');
  host.note('请在桌面端或移动端运行 Terminax 使用这些工具。');
  return true;
}
