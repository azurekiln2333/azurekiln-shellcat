import 'package:flutter/material.dart';

import 'screens/terminal_screen.dart';
import 'state/terminal_manager.dart';
import 'theme/app_theme.dart';

void main() {
  runApp(const TerminaxApp());
}

class TerminaxApp extends StatefulWidget {
  const TerminaxApp({super.key});

  @override
  State<TerminaxApp> createState() => _TerminaxAppState();
}

class _TerminaxAppState extends State<TerminaxApp> {
  final TerminalManager _manager = TerminalManager();

  @override
  void dispose() {
    _manager.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _manager,
      builder: (context, _) => MaterialApp(
        title: 'ShellCat',
        debugShowCheckedModeBanner: false,
        themeMode: _manager.themeMode,
        theme: AppTheme.light(_manager.seedColor),
        darkTheme: AppTheme.dark(_manager.seedColor),
        home: TerminalScreen(manager: _manager),
      ),
    );
  }
}
