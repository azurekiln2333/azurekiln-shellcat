// Terminax preview harness: rasterises the real widget tree to PNG with no
// display, so the UI can be eyeballed without an emulator or a desktop build.
//
// Regenerate the previews with:
//
//   cp .workbuddy-ai/tools/preview_harness.dart test/_preview.dart
//   no_proxy=127.0.0.1,localhost \
//     flutter test --no-pub --update-goldens test/_preview.dart
//   cp test/goldens/*.png preview/
//   rm test/_preview.dart && rm -rf test/goldens
//
// It lives here rather than in `test/` because a golden test fails on any
// machine whose fonts or rasteriser differ — it is a tool, not a suite.
//
// See the `flutter-headless-ui-preview` skill for why each piece is here.

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:terminax/net/net_host.dart';
import 'package:terminax/screens/terminal_screen.dart';
import 'package:terminax/shell/shell_backend.dart';
import 'package:terminax/state/terminal_manager.dart';
import 'package:terminax/theme/app_theme.dart';

// ---------------------------------------------------------------------------
// Fonts
// ---------------------------------------------------------------------------

Future<void> _loadFont(String family, String path) async {
  final file = File(path);
  if (!file.existsSync()) return; // machine-specific: degrade, don't crash
  final bytes = file.readAsBytesSync();
  final loader = FontLoader(family)
    ..addFont(Future<ByteData>.value(ByteData.sublistView(bytes)));
  await loader.load();
}

const String _monoFont = r'C:\Windows\Fonts\consola.ttf';
const String _cjkFont = r'C:\Windows\Fonts\Deng.ttf';

/// Icons are a font too — without this every `Icon` is a tofu box and the app
/// bar, tab strip and key caps all look broken.
const String _iconFont =
    r'D:\ProgramFiles\flutter_ohos\bin\cache\artifacts\material_fonts\materialicons-regular.otf';

/// The families `Typography.material2021` hands to app-chrome text on Windows.
/// The test font manager has no automatic fallback, so the CJK face has to be
/// registered *as* the chrome family or every Chinese glyph in the app bar and
/// tab strip is a box while the canvas (explicit fallback chain) looks fine.
const List<String> _uiFamilies = <String>['Segoe UI', 'Roboto'];

/// Every name in `AppTheme._monoFallback`. Any unregistered name resolves to
/// the built-in placeholder font, so these must each be backed by a real file.
const List<String> _monoFallback = <String>[
  'JetBrains Mono',
  'Cascadia Mono',
  'Cascadia Code',
  'SF Mono',
  'Menlo',
  'Roboto Mono',
  'DejaVu Sans Mono',
  'Noto Sans Mono',
  'monospace',
];

const List<String> _cjkFallback = <String>[
  'Microsoft YaHei',
  'PingFang SC',
  'Noto Sans CJK SC',
];

Future<void> _loadAllFonts() async {
  await _loadFont('MaterialIcons', _iconFont);

  for (final family in _uiFamilies) {
    await _loadFont(family, _cjkFont);
  }

  // `AppTheme._monoFamily` on Windows.
  await _loadFont('Consolas', _monoFont);

  for (final family in _monoFallback) {
    await _loadFont(family, _monoFont);
  }
  for (final family in _cjkFallback) {
    await _loadFont(family, _cjkFont);
  }
}

// ---------------------------------------------------------------------------
// Capture
// ---------------------------------------------------------------------------

/// Mirrors `TerminaxApp`: the root `ListenableBuilder` is what makes a theme
/// change rebuild the `MaterialApp`. Capturing without it silently produces a
/// light screenshot when dark was asked for.
Widget _buildApp(TerminalManager manager) {
  return ListenableBuilder(
    listenable: manager,
    builder: (context, _) => MaterialApp(
      debugShowCheckedModeBanner: false,
      themeMode: manager.themeMode,
      theme: AppTheme.light(manager.seedColor),
      darkTheme: AppTheme.dark(manager.seedColor),
      home: TerminalScreen(manager: manager),
    ),
  );
}

Future<void> _capture(
  WidgetTester tester,
  String name, {
  required TerminalManager manager,
  Future<void> Function(WidgetTester tester)? act,
  double keyboard = 0,
}) async {
  tester.view.physicalSize = const Size(1200, 2400);
  tester.view.devicePixelRatio = 3.0;
  // Logical px; `FakeViewPadding` is physical, hence the dpr multiply. The key
  // row only exists while the keyboard does, so this is what makes it show up.
  tester.view.viewInsets = FakeViewPadding(bottom: keyboard * 3);
  addTearDown(tester.view.reset);

  // Must be reset inside the body: tear-downs run *after* the framework's
  // "foundation debug variable was changed" invariant check.
  debugDefaultTargetPlatformOverride = TargetPlatform.windows;
  try {
    await tester.pumpWidget(_buildApp(manager));
    await tester.pumpAndSettle();

    if (act != null) {
      await act(tester);
      await tester.pumpAndSettle();
    }

    await expectLater(
      find.byType(MaterialApp).last,
      matchesGoldenFile('goldens/$name.png'),
    );
  } finally {
    debugDefaultTargetPlatformOverride = null;
  }
}

/// Three sandbox terminals with real output on the first one.
///
/// The app has one layout: app bar, tab strip, canvas and a permanent key bar.
/// What these shots pin is the *palette* and the **canvas colour** behind the
/// chrome: `01` / `02` / `03` are the light / dark / tinted references.
///
/// The `neofetch` output prints `Cwd : ~`, which is what exercises the home
/// compaction; `cat Documents/notes.md` brings in Chinese, which exercises the
/// font coverage. One shot, two checks.
TerminalManager _seedWorkspace() {
  final manager = TerminalManager();
  for (var i = 0; i < 3; i++) {
    manager.create(kind: ShellKind.sandbox);
  }
  return manager;
}

void main() {
  setUpAll(_loadAllFonts);

  testWidgets('01 light', (WidgetTester tester) async {
    final manager = _seedWorkspace();
    addTearDown(manager.dispose);

    final first = manager.sessions.first;
    await first.submit('neofetch');
    await first.submit('cat Documents/notes.md');
    await first.submit('ls -la');

    await _capture(
      tester,
      '01-light',
      manager: manager,
      // Sessions created before `pumpWidget` fire no listener, so the pager
      // would still be showing whatever page it started on. Select explicitly.
      act: (tester) async {
        manager.selectIndex(0);
        await tester.pumpAndSettle();
      },
    );
  });

  testWidgets('02 light keybar expanded', (WidgetTester tester) async {
    // The key row is permanent, so this shot raises the keyboard on top of it
    // and expands the symbol/command drawer — the bar has to sit above the
    // keyboard without a seam, and the drawer has to wrap into rows.
    final manager = _seedWorkspace();
    addTearDown(manager.dispose);

    await manager.sessions.first.submit('neofetch');

    await _capture(
      tester,
      '02-light-keybar-expanded',
      manager: manager,
      keyboard: 300,
      act: (tester) async {
        manager.selectIndex(0);
        await tester.pumpAndSettle();
        await tester.tap(find.text('更多'));
        await tester.pumpAndSettle();
      },
    );
  });

  testWidgets('03 dark', (WidgetTester tester) async {
    final manager = _seedWorkspace();
    addTearDown(manager.dispose);
    manager.themeMode = ThemeMode.dark;

    final first = manager.sessions.first;
    await first.submit('neofetch');
    await first.submit('cat Documents/notes.md');

    await _capture(
      tester,
      '03-dark',
      manager: manager,
      act: (tester) async {
        manager.selectIndex(0);
        await tester.pumpAndSettle();
      },
    );
  });

  testWidgets('04 inline prompt', (WidgetTester tester) async {
    // The point of this shot: a remote shell prints its prompt with no trailing
    // newline, and the cursor has to sit at the end of that same line rather
    // than on a row of its own underneath. One session, so exactly one
    // `TextField` is alive and the pager keeps no neighbours.
    //
    // `prompt: false` is what an `ssh` shell passes: the remote's own
    // `root@server:~# ` is already the tail of the scrollback, so drawing our
    // label in front of it would leave the cursor after two prompts.
    final manager = TerminalManager();
    addTearDown(manager.dispose);
    final session = manager.create(kind: ShellKind.sandbox);

    final host = session.backend as NetHost;
    host.attach(
      NetAttachment(
        label: 'root@server',
        echo: true,
        prompt: false,
        onLine: (line) async {},
        onClose: () {},
      ),
    );
    // An echoing shell: the remote prints the command and the prompt, the app
    // must not print a second copy of either.
    host.out('Last login: Mon Sep 15 09:12:04 2026 from 10.0.0.7\r\n');
    host.out('root@server:~# uptime\r\n');
    host.out(' 09:14:02 up 41 days,  3:22,  2 users,  load average: 0.08\r\n');
    host.out('root@server:~# ');

    await _capture(
      tester,
      '04-inline-prompt',
      manager: manager,
      act: (tester) async {
        await tester.enterText(find.byType(TextField), 'docker ps --format');
        await tester.pumpAndSettle();
      },
    );
  });

  testWidgets('05 session look', (WidgetTester tester) async {
    // A session that has been used for a while, with the cursor parked on the
    // last line. The point of this shot is the *vertical rhythm*: history rows
    // and the live prompt row have to share one line height, or the canvas
    // reads as a stack of separate input boxes rather than one continuous
    // terminal. Commands are chosen to cover a short output, a wrapped one and
    // Chinese text.
    final manager = TerminalManager();
    addTearDown(manager.dispose);
    final session = manager.create(kind: ShellKind.sandbox);

    for (final command in <String>[
      'pwd',
      'ls',
      'cd Documents',
      'cat notes.md',
      'echo hello world',
    ]) {
      await session.submit(command);
    }

    await _capture(
      tester,
      '05-session-look',
      manager: manager,
      act: (tester) async {
        await tester.enterText(find.byType(TextField), 'git status');
        await tester.pumpAndSettle();
      },
    );
  });

  /// A session that has been used for a while.
  Future<TerminalManager> seedSession() async {
    final manager = TerminalManager();
    final session = manager.create(kind: ShellKind.sandbox);
    for (final command in <String>[
      'pwd',
      'ls',
      'cd Documents',
      'cat notes.md',
    ]) {
      await session.submit(command);
    }
    return manager;
  }

  testWidgets('06 several terminals', (WidgetTester tester) async {
    // What several open terminals look like now: the tab strip floats over the
    // canvas with no app bar above it. The strip is the only way to see how
    // many terminals exist without opening the menu, so it has to read clearly
    // against the canvas colour — that is the check here.
    final manager = await seedSession();
    addTearDown(manager.dispose);
    manager.create(kind: ShellKind.sandbox);
    manager.create(kind: ShellKind.sandbox);

    await _capture(
      tester,
      '06-several-terminals',
      manager: manager,
      act: (tester) async {
        manager.selectIndex(0);
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(TextField), 'git status');
        await tester.pumpAndSettle();
      },
    );
  });

  testWidgets('07 keyboard key row', (WidgetTester tester) async {
    // Keyboard up. The key row has to look like the last band of the terminal —
    // flat glyphs on the canvas colour — not like a toolbar of rounded buttons,
    // and there must be no seam of a different colour between the canvas and
    // the keyboard.
    final manager = await seedSession();
    addTearDown(manager.dispose);

    await _capture(
      tester,
      '07-keyboard-key-row',
      manager: manager,
      keyboard: 300,
      act: (tester) async {
        await tester.enterText(find.byType(TextField), 'git status');
        await tester.pumpAndSettle();
      },
    );
  });
}
