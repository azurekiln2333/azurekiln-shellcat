import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:terminax/main.dart';
import 'package:terminax/net/net_host.dart';
import 'package:terminax/screens/terminal_screen.dart';
import 'package:terminax/shell/local_shell.dart';
import 'package:terminax/state/terminal_manager.dart';
import 'package:terminax/widgets/key_cap.dart';
import 'package:terminax/widgets/shortcut_bar.dart';
import 'package:terminax/widgets/terminal_tabs.dart';

/// Pumps the whole app and waits for the auto-created terminal to settle.
///
/// The app boots into full chrome: app bar, tab strip (from two terminals on)
/// and a permanent key row.
Future<void> pumpApp(WidgetTester tester) async {
  await tester.pumpWidget(const TerminaxApp());
  await tester.pumpAndSettle();
}

/// A phone-sized viewport with [count] sandbox terminals, each holding enough
/// output that the inner scrollback list is scrollable too.
///
/// The default 800x600 test window with an empty terminal is not
/// representative: on a real device the page is narrower and there is a long
/// scrollback competing for the same drags.
Future<TerminalManager> phoneTerminals(
  WidgetTester tester, {
  int count = 3,
  int commands = 12,
}) async {
  tester.view.physicalSize = const Size(1200, 2400);
  tester.view.devicePixelRatio = 3.0;
  addTearDown(tester.view.reset);

  // Pump something else first. Re-pumping the same widget type reuses the
  // element, and therefore the PageController, so the pager would still be on
  // whichever page the previous case left it.
  await tester.pumpWidget(const SizedBox.shrink());

  final manager = TerminalManager();
  addTearDown(manager.dispose);
  for (var i = 0; i < count; i++) {
    manager.create(kind: ShellKind.sandbox);
  }
  for (var i = 0; i < commands; i++) {
    await manager.sessions.first.submit('ls -la');
  }

  await tester.pumpWidget(MaterialApp(home: TerminalScreen(manager: manager)));
  await tester.pumpAndSettle();
  manager.selectIndex(0);
  await tester.pumpAndSettle();
  return manager;
}

/// Lifts the viewport by a software keyboard, so tests that need the key row
/// can see it with the keyboard up.
void raiseKeyboard(WidgetTester tester, {double logicalHeight = 300}) {
  tester.view.viewInsets = FakeViewPadding(bottom: logicalHeight * 3);
}

void main() {
  testWidgets('full chrome shows the app bar, tab strip and key row', (
    WidgetTester tester,
  ) async {
    final manager = TerminalManager();
    addTearDown(manager.dispose);
    manager.create(kind: ShellKind.sandbox);
    manager.create(kind: ShellKind.sandbox);

    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(home: TerminalScreen(manager: manager)),
    );
    await tester.pumpAndSettle();

    expect(find.byType(AppBar), findsOneWidget);
    expect(find.byType(TerminalTabStrip), findsOneWidget);
    // The key row is permanent here: no keyboard is raised, and it is on
    // screen anyway.
    expect(find.text('Esc'), findsOneWidget);
    expect(find.text('更多'), findsOneWidget);

    // And the canvas starts below the app bar rather than at the very top.
    expect(
      tester.getTopLeft(find.byType(ListView)).dy,
      greaterThan(tester.getBottomRight(find.byType(AppBar)).dy - 1),
    );
  });

  testWidgets('the key row is flat, not a row of filled boxes', (
    WidgetTester tester,
  ) async {
    // A row of filled rounded boxes reads as a row of form fields rather than
    // as part of the terminal. The flat variant keeps the keys usable without
    // introducing that chrome.
    final manager = TerminalManager();
    addTearDown(manager.dispose);
    manager.create(kind: ShellKind.sandbox);

    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 3.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(home: TerminalScreen(manager: manager)),
    );
    await tester.pumpAndSettle();
    raiseKeyboard(tester);
    await tester.pumpAndSettle();

    final caps = tester.widgetList<KeyCap>(find.byType(KeyCap));
    expect(caps, isNotEmpty);
    expect(
      caps.every((cap) => cap.flat),
      isTrue,
      reason: 'every key cap in the terminal layout is flat',
    );

    // The row itself paints the canvas colour, not a separate surface.
    final bar = tester.widget<ShortcutBar>(find.byType(ShortcutBar));
    expect(bar.flat, isTrue);
  });

  testWidgets('the input line lives inside the terminal canvas', (
    WidgetTester tester,
  ) async {
    await pumpApp(tester);

    // The prompt/input row is the last item of the scrollback list, not a
    // separate bar pinned to the bottom of the screen.
    expect(
      find.descendant(
        of: find.byType(ListView),
        matching: find.byType(TextField),
      ),
      findsOneWidget,
    );

    // And there is no send button anywhere.
    expect(find.byIcon(Icons.keyboard_return_rounded), findsNothing);
  });

  testWidgets('tapping the canvas focuses the inline input', (
    WidgetTester tester,
  ) async {
    await pumpApp(tester);

    final field = tester.widget<TextField>(find.byType(TextField));
    final node = field.focusNode!;

    node.unfocus();
    await tester.pump();
    expect(node.hasFocus, isFalse);

    await tester.tapAt(const Offset(180, 320));
    await tester.pump();
    expect(node.hasFocus, isTrue);
  });

  testWidgets(
    'the expanded panel reveals symbols, commands and network tools',
    (WidgetTester tester) async {
      await pumpApp(tester);
      raiseKeyboard(tester);
      await tester.pumpAndSettle();

      expect(find.text('pwd'), findsNothing);

      await tester.tap(find.text('更多'));
      await tester.pumpAndSettle();

      expect(find.text('收起'), findsOneWidget);
      expect(find.text('pwd'), findsOneWidget);
      expect(find.text('|'), findsOneWidget);

      // The network tools are surfaced as one-tap chips.
      expect(find.text('网络工具'), findsOneWidget);
      expect(find.text('curl'), findsOneWidget);
      expect(find.text('dig'), findsOneWidget);
      expect(find.text('ssh'), findsOneWidget);
    },
  );

  testWidgets('the expanded panel packs its chips into rows', (
    WidgetTester tester,
  ) async {
    await pumpApp(tester);
    raiseKeyboard(tester);
    await tester.pumpAndSettle();

    await tester.tap(find.text('更多'));
    await tester.pumpAndSettle();

    // Regression guard: `KeyCap` used to centre its content with a bare
    // `alignment:`, which wraps the child in an `Align` that expands to the
    // widest size it is offered. A Row offers unbounded width so the primary
    // bar was fine, but the expanded panel's `Wrap` offers a bounded width —
    // so every chip stretched to the full panel width and took a row of its
    // own, making the panel scroll for pages.
    final curl = tester.getCenter(find.text('curl'));
    final wget = tester.getCenter(find.text('wget'));
    expect(
      curl.dy,
      closeTo(wget.dy, 1),
      reason: 'curl and wget should share a row',
    );
    expect(curl.dx, lessThan(wget.dx), reason: 'and be laid out left to right');

    // No chip may be anywhere near the full width of the panel.
    final width = tester.getSize(find.byType(KeyCap).first).width;
    final screen =
        tester.view.physicalSize.width / tester.view.devicePixelRatio;
    expect(width, lessThan(screen / 3));
  });

  testWidgets('typing a command echoes the prompt in the buffer', (
    WidgetTester tester,
  ) async {
    await pumpApp(tester);

    await tester.enterText(find.byType(TextField), 'help');
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await tester.pumpAndSettle();

    // `help` is handled by the backend itself, so no process is spawned. The
    // buffer auto-scrolls, so the tail of the help text is what is on screen.
    expect(find.textContaining('查看某个工具的完整用法'), findsWidgets);

    // Scrolling back up reveals the header. The canvas is the whole window, so
    // it shows a lot of lines at once — drag far enough in two passes rather
    // than guessing a distance that happens to land on the first line.
    await tester.drag(find.byType(ListView), const Offset(0, 2000));
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView), const Offset(0, 2000));
    await tester.pumpAndSettle();
    expect(find.textContaining('Welcome to ShellCat!'), findsWidgets);
  });

  testWidgets('network tools without arguments print their usage', (
    WidgetTester tester,
  ) async {
    await pumpApp(tester);

    await tester.enterText(find.byType(TextField), 'dig');
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await tester.pumpAndSettle();

    // The buffer auto-scrolls to the tail, and the usage block starts higher
    // up than a full-chrome canvas can show — scroll back to the head first.
    await tester.drag(find.byType(ListView), const Offset(0, 2000));
    await tester.pumpAndSettle();
    expect(find.textContaining('用法: dig'), findsWidgets);
  });

  testWidgets('swiping the canvas switches terminals', (
    WidgetTester tester,
  ) async {
    final manager = TerminalManager();
    addTearDown(manager.dispose);

    await tester.pumpWidget(
      MaterialApp(home: TerminalScreen(manager: manager)),
    );
    await tester.pumpAndSettle();

    manager.create();
    await tester.pumpAndSettle();
    expect(manager.activeIndex, 1);

    // Swipe right-to-left: the second page is showing, so this goes back.
    await tester.drag(find.byType(PageView), const Offset(500, 0));
    await tester.pumpAndSettle();
    expect(manager.activeIndex, 0);

    await tester.drag(find.byType(PageView), const Offset(-500, 0));
    await tester.pumpAndSettle();
    expect(manager.activeIndex, 1);
  });

  testWidgets('each terminal keeps its own half-typed draft', (
    WidgetTester tester,
  ) async {
    final manager = TerminalManager();
    addTearDown(manager.dispose);

    await tester.pumpWidget(
      MaterialApp(home: TerminalScreen(manager: manager)),
    );
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'git sta');
    await tester.pump();

    manager.create();
    await tester.pumpAndSettle();

    // The new terminal starts empty...
    expect(find.text('git sta'), findsNothing);

    // ...and switching back restores the draft.
    manager.selectIndex(0);
    await tester.pumpAndSettle();
    expect(find.text('git sta'), findsOneWidget);
  });

  testWidgets('swiping switches terminals on a phone-sized viewport', (
    WidgetTester tester,
  ) async {
    final manager = await phoneTerminals(tester);
    expect(manager.activeIndex, 0);

    // A finger-like drag: many small moves, not one giant jump.
    await _swipe(tester, -260);
    expect(manager.activeIndex, 1);

    await _swipe(tester, 260);
    expect(manager.activeIndex, 0);
  });

  testWidgets('a deliberate quarter-screen swipe turns the page', (
    WidgetTester tester,
  ) async {
    // Regression guard for the commit threshold. `PageView`'s own physics want
    // more than half a page — measured at ~70% for a slow drag — so a
    // deliberate swipe used to spring back, which reads as "swiping between
    // terminals does nothing at all".
    final manager = await phoneTerminals(tester);
    final width = tester.getSize(find.byType(PageView)).width;

    await _swipe(tester, -width * 0.25);
    expect(manager.activeIndex, 1);

    await _swipe(tester, width * 0.25);
    expect(manager.activeIndex, 0);
  });

  testWidgets('a tiny drag springs back instead of turning the page', (
    WidgetTester tester,
  ) async {
    final manager = await phoneTerminals(tester);
    final width = tester.getSize(find.byType(PageView)).width;

    await _swipe(tester, -width * 0.05);
    expect(manager.activeIndex, 0);
  });

  testWidgets('a mouse drag turns the page', (WidgetTester tester) async {
    // `MaterialScrollBehavior` leaves `PointerDeviceKind.mouse` out of
    // `dragDevices` so that a mouse drag selects text. On desktop and web that
    // is the only pointer the user has, so swiping did nothing whatsoever until
    // the pager opted the mouse back in.
    final manager = await phoneTerminals(tester);
    final width = tester.getSize(find.byType(PageView)).width;

    await _swipe(tester, -width * 0.25, kind: PointerDeviceKind.mouse);
    expect(manager.activeIndex, 1);
  });

  testWidgets('a horizontal wheel turns the page, a vertical one does not', (
    WidgetTester tester,
  ) async {
    final manager = await phoneTerminals(tester);
    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(
      pointer.hover(tester.getCenter(find.byType(PageView))),
    );

    // Short, rapid steps so the whole burst lands inside one wheel session.
    for (var i = 0; i < 6; i++) {
      await tester.sendEventToBinding(pointer.scroll(const Offset(-40, 0)));
      await tester.pump(const Duration(milliseconds: 8));
    }
    await tester.pumpAndSettle();
    expect(manager.activeIndex, 1, reason: 'a horizontal wheel is a page turn');

    // A vertical wheel belongs to the terminal output, not the pager.
    for (var i = 0; i < 6; i++) {
      await tester.sendEventToBinding(pointer.scroll(const Offset(0, -40)));
      await tester.pump(const Duration(milliseconds: 8));
    }
    await tester.pumpAndSettle();
    expect(
      manager.activeIndex,
      1,
      reason: 'a vertical wheel must leave the pager alone',
    );
  });

  testWidgets('tapping a tab drives the pager and vice versa', (
    WidgetTester tester,
  ) async {
    final manager = await phoneTerminals(tester);
    final width = tester.getSize(find.byType(PageView)).width;

    // Tab -> pager.
    await tester.tap(
      find.descendant(
        of: find.byType(TerminalTabStrip),
        matching: find.text('沙盒 3'),
      ),
    );
    await tester.pumpAndSettle();
    expect(manager.activeIndex, 2);

    // Pager -> tab. Swiping is the other direction of the same link, and the
    // indicator has to follow the canvas rather than the other way round.
    // 沙盒 3 is the last page, so back to 沙盒 2 is a rightward drag.
    await _swipe(tester, width * 0.25);
    expect(manager.activeIndex, 1);
    final controller = tester.widget<TabBar>(find.byType(TabBar)).controller!;
    expect(controller.index, 1);
  });

  testWidgets('the overflow menu lists every open terminal', (
    WidgetTester tester,
  ) async {
    final manager = await phoneTerminals(tester);
    expect(manager.sessionCount, 3);

    await tester.tap(find.byIcon(Icons.more_vert_rounded));
    await tester.pumpAndSettle();

    // The strip is the primary switcher, but the menu is the one place that
    // names every terminal in full, so all of them have to be listed there.
    // Scoped to the menu: each title also exists once in the strip.
    // `byType` cannot be used here: the items are `PopupMenuItem<_MenuAction>`
    // and `byType` demands an exact `runtimeType` match.
    final menu = find.byWidgetPredicate((widget) => widget is PopupMenuItem);
    for (final title in <String>['沙盒 1', '沙盒 2', '沙盒 3']) {
      expect(
        find.descendant(of: menu, matching: find.text(title)),
        findsOneWidget,
      );
    }

    // Picking one switches to it.
    await tester.tap(find.descendant(of: menu, matching: find.text('沙盒 2')));
    await tester.pumpAndSettle();
    expect(manager.activeIndex, 1);
  });

  testWidgets('the terminal list only appears when there is a choice', (
    WidgetTester tester,
  ) async {
    final manager = TerminalManager();
    addTearDown(manager.dispose);
    manager.create(kind: ShellKind.sandbox);

    await tester.pumpWidget(
      MaterialApp(home: TerminalScreen(manager: manager)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.more_vert_rounded));
    await tester.pumpAndSettle();
    expect(find.text('终端列表'), findsNothing);

    // ...and appears once a second one exists. The menu has to be reopened:
    // it builds its items on open, so it does not pick up a terminal created
    // while it is already on screen.
    manager.create(kind: ShellKind.sandbox);
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(200, 500)); // dismiss
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.more_vert_rounded));
    await tester.pumpAndSettle();
    expect(find.text('终端列表'), findsOneWidget);
  });

  testWidgets('a vertical drag scrolls output instead of switching', (
    WidgetTester tester,
  ) async {
    final manager = await phoneTerminals(tester);

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(PageView)),
    );
    for (var i = 0; i < 20; i++) {
      await gesture.moveBy(const Offset(0, -20));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await gesture.up();
    await tester.pumpAndSettle();

    expect(manager.activeIndex, 0);
  });

  testWidgets('pinching zooms the font without switching terminals', (
    WidgetTester tester,
  ) async {
    final manager = TerminalManager();
    addTearDown(manager.dispose);

    await tester.pumpWidget(
      MaterialApp(home: TerminalScreen(manager: manager)),
    );
    await tester.pumpAndSettle();
    manager.create();
    await tester.pumpAndSettle();

    final before = manager.fontSize;
    final index = manager.activeIndex;

    final center = tester.getCenter(find.byType(PageView));
    final a = await tester.startGesture(center - const Offset(40, 0));
    final b = await tester.startGesture(center + const Offset(40, 0));
    await tester.pump(const Duration(milliseconds: 16));

    // Fingers travelling apart, which is what a zoom-out gesture looks like.
    for (var i = 0; i < 8; i++) {
      await a.moveBy(const Offset(-14, 0));
      await b.moveBy(const Offset(14, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await a.up();
    await b.up();
    await tester.pumpAndSettle();

    expect(manager.fontSize, greaterThan(before));
    // A pinch must never be read as a page turn.
    expect(manager.activeIndex, index);
  });

  testWidgets('one finger still swipes when a pinch recognizer is present', (
    WidgetTester tester,
  ) async {
    // Regression guard: the pinch recognizer sits above the page view, so if it
    // ever claimed single-finger drags the swipe would stop working entirely.
    final manager = TerminalManager();
    addTearDown(manager.dispose);

    await tester.pumpWidget(
      MaterialApp(home: TerminalScreen(manager: manager)),
    );
    await tester.pumpAndSettle();
    manager.create();
    await tester.pumpAndSettle();
    expect(manager.activeIndex, 1);

    await tester.drag(find.byType(PageView), const Offset(500, 0));
    await tester.pumpAndSettle();
    expect(manager.activeIndex, 0);
  });

  testWidgets('the strip leaves new terminals to the app bar and Ctrl+T', (
    WidgetTester tester,
  ) async {
    final manager = TerminalManager();
    addTearDown(manager.dispose);
    manager.create(kind: ShellKind.sandbox);
    manager.create(kind: ShellKind.sandbox);

    await tester.pumpWidget(
      MaterialApp(home: TerminalScreen(manager: manager)),
    );
    await tester.pumpAndSettle();

    // The strip carries no `+`: the app bar and `Ctrl+T` already own the
    // action, and a third button there was the clutter the strip was
    // rewritten to get rid of.
    final strip = find.byType(TerminalTabStrip);
    expect(strip, findsOneWidget);
    expect(
      find.descendant(of: strip, matching: find.byIcon(Icons.add_rounded)),
      findsNothing,
    );
    // The single `+` lives in the app bar.
    expect(find.byIcon(Icons.add_rounded), findsOneWidget);
    expect(find.byIcon(Icons.close_rounded), findsNWidgets(2));
  });

  testWidgets('a single tab still opens its menu with the bulk closes greyed', (
    WidgetTester tester,
  ) async {
    final manager = TerminalManager();
    addTearDown(manager.dispose);
    manager.create(kind: ShellKind.sandbox);

    await tester.pumpWidget(
      MaterialApp(home: TerminalScreen(manager: manager)),
    );
    await tester.pumpAndSettle();

    // The strip is the entry point to the long-press menu, so it stays for a
    // single terminal too — that tab is how you rename or close it.
    expect(find.byType(TerminalTabStrip), findsOneWidget);

    await tester.longPress(find.text('沙盒 1'));
    await tester.pumpAndSettle();

    expect(find.text('重命名'), findsOneWidget);
    expect(find.text('关闭终端'), findsOneWidget);
    expect(find.text('关闭其他终端'), findsOneWidget);
    expect(find.text('关闭所有终端'), findsOneWidget);

    // With only one terminal there is nothing else to close, so the two bulk
    // actions are present but disabled rather than hidden.
    expect(_menuItemEnabled(tester, '关闭终端'), isTrue);
    expect(_menuItemEnabled(tester, '关闭其他终端'), isFalse);
    expect(_menuItemEnabled(tester, '关闭所有终端'), isFalse);
  });

  testWidgets('the tab menu offers every close action once a second exists', (
    WidgetTester tester,
  ) async {
    final manager = TerminalManager();
    addTearDown(manager.dispose);
    manager.create(kind: ShellKind.sandbox);
    manager.create(kind: ShellKind.sandbox);

    await tester.pumpWidget(
      MaterialApp(home: TerminalScreen(manager: manager)),
    );
    await tester.pumpAndSettle();

    await tester.longPress(find.text('沙盒 1'));
    await tester.pumpAndSettle();

    expect(_menuItemEnabled(tester, '关闭其他终端'), isTrue);
    expect(_menuItemEnabled(tester, '关闭所有终端'), isTrue);
  });

  testWidgets('closing the others from the tab menu keeps that terminal', (
    WidgetTester tester,
  ) async {
    final manager = TerminalManager();
    addTearDown(manager.dispose);
    manager.create(kind: ShellKind.sandbox);
    manager.create(kind: ShellKind.sandbox);
    manager.create(kind: ShellKind.sandbox);

    await tester.pumpWidget(
      MaterialApp(home: TerminalScreen(manager: manager)),
    );
    await tester.pumpAndSettle();

    await tester.longPress(find.text('沙盒 2'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('关闭其他终端'));
    await tester.pumpAndSettle();

    expect(manager.sessionCount, 1);
    expect(manager.active?.title, '沙盒 2');
  });

  testWidgets('closing all from the tab menu recreates a single terminal', (
    WidgetTester tester,
  ) async {
    final manager = TerminalManager();
    addTearDown(manager.dispose);
    manager.create(kind: ShellKind.sandbox);
    manager.create(kind: ShellKind.sandbox);

    await tester.pumpWidget(
      MaterialApp(home: TerminalScreen(manager: manager)),
    );
    await tester.pumpAndSettle();

    await tester.longPress(find.text('沙盒 1'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('关闭所有终端'));
    await tester.pumpAndSettle();

    // "Always keep one": closing all leaves a freshly created terminal.
    expect(manager.sessionCount, 1);
    expect(manager.active?.title, isNot('沙盒 1'));
    expect(find.text('Welcome to ShellCat!'), findsOneWidget);
  });

  testWidgets('creating a terminal lands the view on the new tab', (
    WidgetTester tester,
  ) async {
    final manager = TerminalManager();
    addTearDown(manager.dispose);
    for (var i = 0; i < 3; i++) {
      manager.create(kind: ShellKind.sandbox);
    }

    await tester.pumpWidget(
      MaterialApp(home: TerminalScreen(manager: manager)),
    );
    await tester.pumpAndSettle();
    manager.selectIndex(0);
    await tester.pumpAndSettle();

    manager.create(kind: ShellKind.sandbox);
    await tester.pump();
    await tester.pumpAndSettle();

    // Regression guard: creating used to leave the view on the *previous*
    // terminal. The scroll position learns the new page count one layout after
    // the jump, so `.page` read at jump time was the old clamped value — and a
    // pure dimension change fires no notification, so nothing corrected it.
    expect(manager.activeIndex, 3);
    // The strip swaps in a fresh TabController when the count changes, so the
    // controller has to be read after that rebuild.
    final controller = tester.widget<TabBar>(find.byType(TabBar)).controller!;
    expect(
      controller.index,
      3,
      reason: 'the TabBar must select the new terminal',
    );
    final pager = tester.widget<PageView>(find.byType(PageView)).controller!;
    expect(pager.page, 3, reason: 'the canvas must show the new terminal');
  });

  testWidgets('closing the last terminal opens a fresh one', (
    WidgetTester tester,
  ) async {
    final manager = TerminalManager();
    addTearDown(manager.dispose);
    final first = manager.create(kind: ShellKind.sandbox);

    await tester.pumpWidget(
      MaterialApp(home: TerminalScreen(manager: manager)),
    );
    await tester.pumpAndSettle();

    manager.close(first.id);
    await tester.pumpAndSettle();

    // There is no empty-state page: the workspace immediately shows a new
    // terminal with its own welcome line.
    expect(manager.sessionCount, 1);
    expect(manager.sessions.first.id, isNot(first.id));
    expect(find.byType(TextField), findsOneWidget);
    expect(find.text('Welcome to ShellCat!'), findsOneWidget);
  });

  testWidgets('a secret prompt masks the input and never records the value', (
    WidgetTester tester,
  ) async {
    final manager = TerminalManager();
    addTearDown(manager.dispose);
    final session = manager.create(kind: ShellKind.sandbox);

    await tester.pumpWidget(
      MaterialApp(home: TerminalScreen(manager: manager)),
    );
    await tester.pumpAndSettle();

    final seen = <String>[];
    (session.backend as NetHost).attach(
      NetAttachment(
        label: 'root@example.com 的密码: ',
        echo: false,
        secret: true,
        onLine: (line) async => seen.add(line),
        onClose: () {},
      ),
    );
    await tester.pumpAndSettle();

    expect(
      tester.widget<TextField>(find.byType(TextField)).obscureText,
      isTrue,
    );
    // Nothing echoes a secret prompt, so its label is the only thing telling
    // the user what is being asked for.
    expect(find.text('root@example.com 的密码: '), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'hunter2');
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await tester.pumpAndSettle();

    // The secret reaches the far end...
    expect(seen, <String>['hunter2']);

    // ...but nothing local keeps a copy. `obscureText` only masks the
    // *painting* — the field still holds the real text, so a tree-wide
    // `find.textContaining` would just match the field itself. Check the
    // scrollback, the recall history, and the text actually painted.
    expect(
      session.lines.map((line) => line.text).join('\n'),
      isNot(contains('hunter2')),
    );
    expect(session.history, isNot(contains('hunter2')));
    expect(
      find.byWidgetPredicate((Widget widget) {
        if (widget is! Text) return false;
        final text = widget.data ?? widget.textSpan?.toPlainText() ?? '';
        return text.contains('hunter2');
      }),
      findsNothing,
    );
  });

  testWidgets('an echoing connection is not masked and not echoed twice', (
    WidgetTester tester,
  ) async {
    final manager = TerminalManager();
    addTearDown(manager.dispose);
    final session = manager.create(kind: ShellKind.sandbox);

    await tester.pumpWidget(
      MaterialApp(home: TerminalScreen(manager: manager)),
    );
    await tester.pumpAndSettle();

    final lines = <String>[];
    (session.backend as NetHost).attach(
      NetAttachment(
        label: 'example.com:80',
        echo: true,
        onLine: (line) async => lines.add(line),
        onClose: () {},
      ),
    );
    await tester.pumpAndSettle();

    expect(
      tester.widget<TextField>(find.byType(TextField)).obscureText,
      isFalse,
    );

    await session.submit('GET / HTTP/1.0');
    await tester.pumpAndSettle();

    expect(lines, <String>['GET / HTTP/1.0']);
    // The far end echoes the command, so printing it locally as well would show
    // every command twice — the giveaway that this is not a real terminal.
    expect(find.textContaining('example.com:80>'), findsNothing);
  });

  testWidgets('an ssh shell is not masked even though it does not echo', (
    WidgetTester tester,
  ) async {
    // Regression guard: `obscureText` used to be driven by `!attachEcho`, which
    // conflated two different things. An interactive `ssh` shell turns local
    // echo off because the *remote PTY* echoes — that is not a secret, and
    // masking it hid the user's own typing behind dots. Only `secret` masks.
    final manager = TerminalManager();
    addTearDown(manager.dispose);
    final session = manager.create(kind: ShellKind.sandbox);

    await tester.pumpWidget(
      MaterialApp(home: TerminalScreen(manager: manager)),
    );
    await tester.pumpAndSettle();

    final sent = <String>[];
    (session.backend as NetHost).attach(
      NetAttachment(
        label: 'root@server',
        echo: false,
        onLine: (line) async => sent.add(line),
        onClose: () {},
      ),
    );
    await tester.pumpAndSettle();

    expect(
      tester.widget<TextField>(find.byType(TextField)).obscureText,
      isFalse,
      reason: 'an ssh shell is not a password prompt',
    );

    await tester.enterText(find.byType(TextField), 'uname -a');
    await tester.pumpAndSettle();
    // The typed characters are held as real text and painted in the clear —
    // there is no `Text` widget to look for, an unobscured `TextField` paints
    // through `RenderEditable`. So the `obscureText: false` above is the check
    // that matters; this confirms the field really is the live one.
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller?.text,
      'uname -a',
    );

    await session.submit('uname -a');
    await tester.pumpAndSettle();

    expect(sent, <String>['uname -a']);
    // The remote echoes, so the local label must not be printed as well.
    expect(
      session.lines.map((line) => line.text).join('\n'),
      isNot(contains('root@server')),
    );
    // ...but the command is still recallable with `↑`, unlike a secret.
    expect(session.history, contains('uname -a'));
  });

  testWidgets('an ssh shell draws no prompt of ours', (
    WidgetTester tester,
  ) async {
    // The remote shell prints `root@server:~$ ` as ordinary output with no
    // trailing newline, so it is already the start of the input row. Drawing
    // our own `root@server` label in front of it would leave the cursor after
    // *two* prompts — which is not what any real terminal looks like.
    final manager = TerminalManager();
    addTearDown(manager.dispose);
    final session = manager.create(kind: ShellKind.sandbox);

    await tester.pumpWidget(
      MaterialApp(home: TerminalScreen(manager: manager)),
    );
    await tester.pumpAndSettle();

    final host = session.backend as NetHost;
    host.attach(
      NetAttachment(
        label: 'root@server',
        echo: false,
        prompt: false,
        onLine: (line) async {},
        onClose: () {},
      ),
    );
    // The remote prompt, printed without a newline.
    host.out('root@server:~# ');
    await tester.pumpAndSettle();

    expect(session.backend.attachPrompt, isFalse);

    // Exactly one `root@server` on screen: the remote one. Ours is absent.
    expect(find.text('root@server'), findsNothing);
    expect(find.text('root@server:~# '), findsOneWidget);

    // The row is still the live input row.
    expect(find.byType(TextField), findsOneWidget);
  });

  testWidgets('an sftp session still shows its own prompt', (
    WidgetTester tester,
  ) async {
    // The counter-example: SFTP's prompt is ours, and nothing else prints one,
    // so hiding it would leave the user with no idea what they are typing into.
    final manager = TerminalManager();
    addTearDown(manager.dispose);
    final session = manager.create(kind: ShellKind.sandbox);

    await tester.pumpWidget(
      MaterialApp(home: TerminalScreen(manager: manager)),
    );
    await tester.pumpAndSettle();

    (session.backend as NetHost).attach(
      NetAttachment(
        label: 'sftp:root@server',
        echo: false,
        onLine: (line) async {},
        onClose: () {},
      ),
    );
    await tester.pumpAndSettle();

    expect(session.backend.attachPrompt, isTrue);
    expect(find.text('sftp:root@server'), findsOneWidget);
  });

  testWidgets('a platform without a local shell creates a sandbox directly', (
    WidgetTester tester,
  ) async {
    // HarmonyOS and Android commonly ship a `/bin/sh` the app may not exec, and
    // Web has no processes at all. There the sandbox is the only usable backend,
    // so asking which kind to open would be a dialog with one real option (plus
    // a disabled card explaining a restriction the user cannot act on).
    //
    // `localShellAvailable()` only looks at the platform, so overriding the
    // target platform is enough to exercise the branch.
    debugDefaultTargetPlatformOverride = TargetPlatform.fuchsia;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    expect(localShellAvailable(), isFalse);

    final manager = TerminalManager();
    addTearDown(manager.dispose);

    await tester.pumpWidget(
      MaterialApp(home: TerminalScreen(manager: manager)),
    );
    await tester.pumpAndSettle();

    // Auto-created on boot: a sandbox, silently.
    expect(manager.sessionCount, 1);
    expect(manager.sessions.first.title, startsWith('沙盒'));

    // The rest of this test only needs a synchronous check: a test-local
    // override must be cleared before the body returns, or the binding trips
    // its "a foundation debug variable was changed by the test" assertion.
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('creating another terminal on such a platform skips the picker', (
    WidgetTester tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.fuchsia;
    final manager = TerminalManager();
    addTearDown(manager.dispose);

    await tester.pumpWidget(
      MaterialApp(home: TerminalScreen(manager: manager)),
    );
    await tester.pumpAndSettle();

    expect(manager.sessionCount, 1);
    expect(manager.sessions.first.title, startsWith('沙盒'));

    // Opening the menu at all is fine; the picker is only skipped when we
    // actually act on an entry. Then confirm the new terminal appeared without
    // any sheet having been shown in between.
    await tester.tap(find.byIcon(Icons.more_vert_rounded));
    await tester.pumpAndSettle();
    expect(find.text('复制全部输出'), findsOneWidget);
    await tester.tapAt(const Offset(20, 700)); // dismiss the menu
    await tester.pumpAndSettle();

    manager.create(kind: ShellKind.sandbox);
    await tester.pumpAndSettle();

    expect(manager.sessionCount, 2);
    expect(find.byType(BottomSheet), findsNothing);

    // Restored inside the body: the binding checks foundations variables before
    // tear-downs run, so `addTearDown` here would be too late.
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('the trailing partial line shares the input row', (
    WidgetTester tester,
  ) async {
    final manager = TerminalManager();
    addTearDown(manager.dispose);
    final session = manager.create(kind: ShellKind.sandbox);

    await tester.pumpWidget(
      MaterialApp(home: TerminalScreen(manager: manager)),
    );
    await tester.pumpAndSettle();

    // A remote shell's prompt is output with no trailing newline. The cursor
    // has to sit at the end of it, not on a line of its own underneath.
    (session.backend as NetHost).out('root@server:~# ');
    await tester.pumpAndSettle();

    final prompt = tester.getCenter(find.textContaining('root@server:~#'));
    final field = tester.getCenter(find.byType(TextField));
    expect(
      prompt.dy,
      closeTo(field.dy, 1),
      reason: 'the prompt and the cursor should be on the same line',
    );
    expect(prompt.dx, lessThan(field.dx));
  });
}

/// Drags like a finger does: many small moves with time between them, rather
/// than `tester.drag`'s single large jump.
Future<void> _swipe(
  WidgetTester tester,
  double dx, {
  int steps = 20,
  PointerDeviceKind kind = PointerDeviceKind.touch,
}) async {
  final gesture = await tester.startGesture(
    tester.getCenter(find.byType(PageView)),
    kind: kind,
  );
  for (var i = 0; i < steps; i++) {
    await gesture.moveBy(Offset(dx / steps, 0));
    await tester.pump(const Duration(milliseconds: 16));
  }
  await gesture.up();
  await tester.pumpAndSettle();
}

/// Whether the open menu's entry labelled `label` is live.
///
/// A disabled action stays in the menu greyed out, so finding its text proves
/// nothing — only the entry's own `enabled` says whether it would do anything.
/// `find.byType` cannot name the entry (its value type is private to the
/// strip), hence the predicate.
bool _menuItemEnabled(WidgetTester tester, String label) {
  final entry = find.ancestor(
    of: find.text(label),
    matching: find.byWidgetPredicate((widget) => widget is PopupMenuItem),
  );
  expect(entry, findsOneWidget, reason: 'no "$label" entry in the open menu');
  return tester.widget<PopupMenuItem>(entry).enabled;
}
