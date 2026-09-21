import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../state/terminal_manager.dart';

/// Asks the user which kind of terminal to open.
///
/// [localAvailable] comes from probing the platform: some sandboxes (Android,
/// HarmonyOS) have a `/bin/sh` that the app is not permitted to exec, so
/// offering a local terminal there would only produce failures.
Future<ShellKind?> showNewTerminalSheet(
  BuildContext context, {
  bool localAvailable = true,
}) {
  return showModalBottomSheet<ShellKind>(
    context: context,
    isScrollControlled: true,
    builder: (context) =>
        _NewTerminalSheet(localAvailable: localAvailable && !kIsWeb),
  );
}

class _NewTerminalSheet extends StatelessWidget {
  const _NewTerminalSheet({required this.localAvailable});

  final bool localAvailable;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text('新建终端', style: theme.textTheme.titleLarge),
            const SizedBox(height: 4),
            Text(
              '每个终端都有独立的工作目录、命令历史和输出缓冲，'
              '建好后左右滑动即可切换。',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 18),
            _OptionCard(
              icon: Icons.terminal_rounded,
              title: '本地终端',
              subtitle: localAvailable
                  ? '在真实系统上执行命令，可以读写真实文件。'
                      'Windows 走 PowerShell，其他平台走 \$SHELL。'
                  : '当前平台不允许应用启动系统进程（常见于 Web 与手机沙盒），'
                      '请选择沙盒终端。',
              enabled: localAvailable,
              onTap: () => Navigator.of(context).pop(ShellKind.local),
            ),
            const SizedBox(height: 10),
            _OptionCard(
              icon: Icons.science_outlined,
              title: '沙盒终端',
              subtitle: '完全运行在内存里的虚拟文件系统，不会碰到真实文件。',
              bullets: const <String>[
                '练习 shell 命令，改坏了重开一个就恢复',
                '可以放心执行 rm -rf 这类危险命令',
                '所有平台都能用，包括无法启动进程的环境',
              ],
              onTap: () => Navigator.of(context).pop(ShellKind.sandbox),
            ),
            const SizedBox(height: 16),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Icon(Icons.public_rounded, size: 16, color: scheme.primary),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '两种终端都能使用内置网络工具'
                    '（curl / wget / dig / nslookup / nc / telnet / '
                    'ping / traceroute / ssh / sftp / scp），'
                    '在终端里输入 help 可以看到完整列表。',
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.5,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _OptionCard extends StatelessWidget {
  const _OptionCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
    this.bullets = const <String>[],
    this.enabled = true,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;
  final List<String> bullets;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final radius = BorderRadius.circular(16);

    return Opacity(
      opacity: enabled ? 1 : 0.5,
      child: Material(
        color: scheme.surfaceContainerHigh,
        borderRadius: radius,
        child: InkWell(
          borderRadius: radius,
          onTap: enabled ? onTap : null,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: scheme.primaryContainer,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Icon(icon, color: scheme.onPrimaryContainer, size: 21),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        title,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        subtitle,
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.35,
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                      if (bullets.isNotEmpty) ...<Widget>[
                        const SizedBox(height: 8),
                        for (final bullet in bullets)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 4),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Padding(
                                  padding: const EdgeInsets.only(top: 5),
                                  child: Container(
                                    width: 4,
                                    height: 4,
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      color: scheme.primary,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    bullet,
                                    style: TextStyle(
                                      fontSize: 12,
                                      height: 1.4,
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                Padding(
                  padding: const EdgeInsets.only(top: 10),
                  child: Icon(
                    Icons.chevron_right_rounded,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
