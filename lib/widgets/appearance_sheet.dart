import 'package:flutter/material.dart';

import '../state/terminal_manager.dart';
import '../theme/app_theme.dart';

/// Appearance settings: theme mode, seed colour, font size and wrapping.
Future<void> showAppearanceSheet(
  BuildContext context,
  TerminalManager manager,
) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (context) => ListenableBuilder(
      listenable: manager,
      builder: (context, _) => _AppearanceSheet(manager: manager),
    ),
  );
}

class _AppearanceSheet extends StatelessWidget {
  const _AppearanceSheet({required this.manager});

  final TerminalManager manager;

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
            Text('外观', style: theme.textTheme.titleLarge),
            const SizedBox(height: 18),
            _Label('主题模式'),
            const SizedBox(height: 8),
            SegmentedButton<ThemeMode>(
              showSelectedIcon: false,
              segments: const <ButtonSegment<ThemeMode>>[
                ButtonSegment<ThemeMode>(
                  value: ThemeMode.system,
                  label: Text('跟随系统'),
                  icon: Icon(Icons.brightness_auto_rounded, size: 18),
                ),
                ButtonSegment<ThemeMode>(
                  value: ThemeMode.light,
                  label: Text('浅色'),
                  icon: Icon(Icons.light_mode_rounded, size: 18),
                ),
                ButtonSegment<ThemeMode>(
                  value: ThemeMode.dark,
                  label: Text('深色'),
                  icon: Icon(Icons.dark_mode_rounded, size: 18),
                ),
              ],
              selected: <ThemeMode>{manager.themeMode},
              onSelectionChanged: (selection) =>
                  manager.themeMode = selection.first,
            ),
            const SizedBox(height: 22),
            _Label('主题色'),
            const SizedBox(height: 10),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: <Widget>[
                for (final seed in AppTheme.seeds)
                  _SeedSwatch(
                    label: seed.label,
                    color: seed.color,
                    selected: manager.seedColor == seed.color,
                    onTap: () => manager.seedColor = seed.color,
                  ),
              ],
            ),
            const SizedBox(height: 22),
            _Label('终端字号 · ${manager.fontSize.toStringAsFixed(0)}'),
            Slider(
              value: manager.fontSize,
              min: TerminalManager.minFontSize,
              max: TerminalManager.maxFontSize,
              divisions:
                  (TerminalManager.maxFontSize - TerminalManager.minFontSize)
                      .round(),
              label: manager.fontSize.toStringAsFixed(0),
              onChanged: (value) => manager.fontSize = value,
            ),
            const SizedBox(height: 4),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: BoxDecoration(
                color: AppTheme.palette(context).background,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: scheme.outlineVariant),
              ),
              child: Text(
                r'~$ echo "你好, ShellCat"',
                style: AppTheme.mono(
                  manager.fontSize,
                  color: AppTheme.palette(context).foreground,
                ),
              ),
            ),
            const SizedBox(height: 12),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              value: manager.wrapLines,
              onChanged: (value) => manager.wrapLines = value,
              title: const Text('自动换行'),
              subtitle: Text(
                '关闭后长行会横向溢出，适合查看宽表格',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Label extends StatelessWidget {
  const _Label(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.4,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    );
  }
}

class _SeedSwatch extends StatelessWidget {
  const _SeedSwatch({
    required this.label,
    required this.color,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final Color color;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return Tooltip(
      message: label,
      child: InkWell(
        borderRadius: BorderRadius.circular(30),
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 180),
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: color,
            border: Border.all(
              color: selected ? scheme.onSurface : Colors.transparent,
              width: 3,
            ),
          ),
          child: selected
              ? const Icon(Icons.check_rounded, color: Colors.white, size: 20)
              : null,
        ),
      ),
    );
  }
}
