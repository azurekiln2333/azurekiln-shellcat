import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../models/terminal_session.dart';
import '../net/net_host.dart';
import '../shell/local_shell.dart';
import '../state/terminal_manager.dart';
import '../theme/app_theme.dart';
import '../widgets/appearance_sheet.dart';
import '../widgets/new_terminal_sheet.dart';
import '../widgets/shortcut_bar.dart';
import '../widgets/terminal_output.dart';
import '../widgets/terminal_tabs.dart';

/// The single screen of the app: an app bar, a tab strip, swipeable terminal
/// pages and a bottom shortcut bar.
///
/// The layout is deliberately *not* an [AppBar] + body + `bottomNavigationBar`,
/// because a `bottomNavigationBar` is not lifted by the software keyboard and
/// would end up hidden behind it. Instead everything lives in one [Column]
/// inside the body, padded by the keyboard inset, so the key row always
/// sits directly above the keyboard.
class TerminalScreen extends StatefulWidget {
  const TerminalScreen({super.key, required this.manager});

  final TerminalManager manager;

  @override
  State<TerminalScreen> createState() => _TerminalScreenState();
}

enum _MenuAction {
  selectTerminal,
  copyAll,
  clear,
  rename,
  closeCurrent,
  closeAll,
  shortcuts,
  appearance,
  networkTools,
  about,
}

/// Per-terminal editing state. Each terminal needs its own controller and focus
/// node: a half-typed command has to survive switching tabs, and a [PageView]
/// keeps neighbouring pages alive so two [TextField]s can exist at once.
class _SessionEditor {
  final TextEditingController controller = TextEditingController();
  final FocusNode focusNode = FocusNode(debugLabel: 'terminax-input');
  final TerminalScrollController scroll = TerminalScrollController();

  void dispose() {
    controller.dispose();
    focusNode.dispose();
    scroll.dispose();
  }
}

class _TerminalScreenState extends State<TerminalScreen> {
  final PageController _pages = PageController();
  final Map<String, _SessionEditor> _editors = <String, _SessionEditor>{};

  /// Fractional page position, published so the tab strip's selection pill can
  /// follow the drag frame by frame instead of snapping when the page settles.
  final ValueNotifier<double> _pagePosition = ValueNotifier<double>(0);

  /// True while the user is dragging the page view, so the tab-strip sync does
  /// not yank the page back mid-gesture.
  bool _pagesDragging = false;

  /// Page the current drag started from, so the settle can tell how far the
  /// finger actually travelled.
  double _dragStartPage = 0;

  /// Recent `(frame time, page pixels)` samples from the drag in progress, used
  /// to estimate the release speed.
  ///
  /// [ScrollEndNotification] carries no usable velocity — its `dragDetails` is
  /// null here — and `DragUpdateDetails.sourceTimeStamp` is zero under the test
  /// binding. The scheduler's frame timestamp is exact in both, and is what the
  /// drag actually advanced on.
  final List<(Duration, double)> _dragSamples = <(Duration, double)>[];

  /// Fraction of a page a drag has to cover before the pager commits to the
  /// neighbouring terminal.
  ///
  /// `PageView`'s built-in physics insist on 50% — measured: a slow drag over
  /// 55% of the width still springs back — and that threshold cannot be
  /// overridden, because `PageView` wraps any supplied physics in its own
  /// `_kPagePhysics` and only consults it as a fallback. So the pager runs with
  /// `pageSnapping: false` and [_settlePage] makes the call instead.
  static const double _commitFraction = 0.10;

  /// Release speed (logical px/s) at which a drag counts as a flick and turns
  /// the page even though it never covered [_commitFraction] of the width.
  static const double _flingVelocity = 320;

  /// Horizontal wheel/trackpad-scroll pixels banked since the burst began.
  double _wheelPending = 0;

  /// Page the current wheel burst started on, so a burst always moves exactly
  /// one terminal no matter how many notches it contained.
  double _wheelStartPage = 0;

  /// Non-null while a wheel burst is still arriving.
  Timer? _wheelTimer;

  TerminalManager get _manager => widget.manager;

  bool _ctrl = false;
  bool _alt = false;
  bool _expanded = false;

  /// Height the canvas keeps for itself whatever the shortcut bar wants.
  ///
  /// A terminal with no room to show a line is not worth opening, so the
  /// expanded panel gives way to this rather than the reverse.
  static const double _minCanvasHeight = 96;

  /// True while a two-finger pinch is in progress, which shows the size HUD.
  bool _zooming = false;

  /// Font size the current pinch started from. Scaling from a fixed base keeps
  /// the gesture absolute instead of compounding on every update event.
  double _pinchBaseFont = 13;

  @override
  void initState() {
    super.initState();
    _manager.addListener(_handleManagerChanged);
    _pages.addListener(_handlePageOffset);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (_manager.sessionCount == 0) {
        _createSession(defaultShellKind());
      } else {
        _focusActive();
      }
    });
  }

  /// Backend for a brand-new terminal.
  ///
  /// The local shell is preferred because it is the real thing. A platform that
  /// will not let the app exec a shell is better served by the sandbox than by
  /// a terminal whose every command fails with "Permission denied" — and the
  /// sandbox is picked silently. Offering the choice there would mean showing
  /// the user a disabled card explaining a restriction they cannot act on, and
  /// then making them tap through a dialog to reach the only usable option.
  ShellKind defaultShellKind() =>
      localShellAvailable() ? ShellKind.local : ShellKind.sandbox;

  @override
  void dispose() {
    _manager.removeListener(_handleManagerChanged);
    _pages.removeListener(_handlePageOffset);
    _wheelTimer?.cancel();
    _pages.dispose();
    _pagePosition.dispose();
    for (final editor in _editors.values) {
      editor.dispose();
    }
    _editors.clear();
    super.dispose();
  }

  void _handlePageOffset() {
    if (!_pages.hasClients) return;
    _pagePosition.value = _pages.page ?? 0;
  }

  // --------------------------------------------------------------- lifecycle

  _SessionEditor _editorFor(String id) =>
      _editors.putIfAbsent(id, _SessionEditor.new);

  _SessionEditor? get _activeEditor {
    final session = _manager.active;
    return session == null ? null : _editorFor(session.id);
  }

  void _handleManagerChanged() {
    if (!mounted) return;

    // Release the editing state of terminals that have been closed.
    final live = _manager.sessions.map((session) => session.id).toSet();
    _editors.removeWhere((id, editor) {
      if (live.contains(id)) return false;
      editor.dispose();
      return true;
    });

    // The app never sits on an empty workspace: closing the last terminal
    // immediately opens a fresh one. Post-frame so this notification (which
    // can still be inside `closeAll`'s loop) finishes before `create` fires
    // its own.
    if (_manager.sessionCount == 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _manager.sessionCount == 0) {
          _createSession(defaultShellKind());
        }
      });
    }

    // Keep the PageView aligned with the tab strip. Scheduled for after the
    // frame because the page count may have just changed underneath it.
    _syncPages();

    setState(() {});
  }

  /// Drives the [PageView] to whichever terminal the tab strip made active.
  ///
  /// Skipped while the user is mid-swipe: `onPageChanged` fires halfway through
  /// a drag, and jumping then would fight the gesture instead of following it.
  void _syncPages() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_pages.hasClients || _pagesDragging) return;
      final target = _manager.activeIndex;
      if (target < 0) return;
      if ((_pages.page?.round() ?? 0) != target) {
        _pages.jumpToPage(target);
        _verifyPagerPosition(target);
      }
    });
  }

  /// Confirms the pager actually rests on [target] and tells the tab strip.
  ///
  /// The scroll position learns the new page count on the layout *after* the
  /// jump, so the `.page` read at jump time can still be the old, clamped
  /// value — and a dimension change fires no scroll notification, so nothing
  /// would ever republish the corrected position. Without this, the pager
  /// shows the new terminal while the strip keeps the previous tab selected.
  void _verifyPagerPosition(int target) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_pages.hasClients || _pagesDragging) return;
      final value = _pages.page ?? 0;
      if (value.round() == target) {
        if (_pagePosition.value != value) _pagePosition.value = value;
        return;
      }
      _pages.jumpToPage(target);
      _verifyPagerPosition(target);
    });
  }

  // ------------------------------------------------------------- page settling

  bool _handleScrollNotification(ScrollNotification notification) {
    if (notification.depth != 0) return false;

    if (notification is ScrollStartNotification) {
      if (notification.dragDetails != null) {
        _pagesDragging = true;
        _dragStartPage = _pages.page ?? 0;
        _dragSamples.clear();
        _dragSamples.add((
          WidgetsBinding.instance.currentSystemFrameTimeStamp,
          notification.metrics.pixels,
        ));
      }
    } else if (notification is ScrollUpdateNotification) {
      if (!_pagesDragging) return false;
      _dragSamples.add((
        WidgetsBinding.instance.currentSystemFrameTimeStamp,
        notification.metrics.pixels,
      ));
      // Only the tail of the gesture decides how fast the finger was moving.
      if (_dragSamples.length > 10) _dragSamples.removeAt(0);
    } else if (notification is ScrollEndNotification) {
      final fromDrag = _pagesDragging;
      _pagesDragging = false;
      // A programmatic jumpToPage also ends with a ScrollEnd, and its metrics
      // can still be read mid-jump — before the position has picked up the new
      // item count — so the fractional page it reports may be a stale clamp.
      // Adopting that would drag the selection back to the previous terminal.
      // Only a real drag gets to decide where the pager settles.
      if (fromDrag) _settlePage(_dragStartPage);
      _dragSamples.clear();
    }
    return false;
  }

  /// Speed of the drag at the moment it was released, in logical px/s.
  ///
  /// Positive means the page index is increasing (the finger moved left).
  /// Falls back to 0 when there is nothing to measure, which simply disables
  /// the flick shortcut and leaves the distance threshold in charge.
  ///
  /// Only the last [_velocityWindow] is used. Averaging over the whole gesture
  /// would include the frames before the drag crossed the touch slop — where
  /// the page has not started moving yet — and dilute a genuine flick down to
  /// nothing.
  double _releaseVelocity() {
    if (_dragSamples.length < 2) return 0;

    final (lastTime, lastPixels) = _dragSamples.last;
    var (startTime, startPixels) = _dragSamples.first;
    for (final sample in _dragSamples) {
      if (lastTime - sample.$1 <= _velocityWindow) {
        startTime = sample.$1;
        startPixels = sample.$2;
        break;
      }
    }

    final seconds = (lastTime - startTime).inMicroseconds / 1e6;
    if (seconds <= 0.001) return 0;
    return (lastPixels - startPixels) / seconds;
  }

  static const Duration _velocityWindow = Duration(milliseconds: 80);

  /// Decides which terminal the pager should come to rest on and animates there.
  ///
  /// [dragStartPage] is the page the finger went down on, or null when the
  /// scroll came from something else (a wheel, or a programmatic jump) — in
  /// which case the nearest page is the sensible target.
  ///
  /// This exists because `PageView`'s own snapping is far too reluctant. It
  /// demands more than half a page even for a slow, deliberate drag, so a
  /// half-screen swipe springs back and reads as "swiping does nothing at all".
  /// Its physics cannot be replaced either: `PageView` wraps whatever it is
  /// given in `_kPagePhysics` and only falls back to it, so overriding
  /// `createBallisticSimulation` there is dead code. Hence `pageSnapping: false`
  /// plus this method.
  Future<void> _settlePage(double? dragStartPage) async {
    if (!mounted || !_pages.hasClients) return;
    // A wheel burst owns the pager until it stops arriving; settling after each
    // individual notch would make a single flick of the wheel page through
    // several terminals.
    if (_wheelTimer != null) return;

    final last = _manager.sessionCount - 1;
    if (last <= 0) return;

    final current = _pages.page ?? 0;
    final from = (dragStartPage ?? current).round().clamp(0, last);
    final travel = current - from;

    final velocity = dragStartPage == null ? 0.0 : _releaseVelocity();
    final flick = velocity.abs() > _flingVelocity;

    final int target;
    if (flick) {
      target = (from + velocity.sign.toInt()).clamp(0, last);
    } else if (travel.abs() >= _commitFraction) {
      target = (from + travel.sign.toInt()).clamp(0, last);
    } else {
      target = from;
    }

    // Nothing to animate when the drag already landed on a whole page.
    if (target == from && travel.abs() < 0.001) {
      _adoptPage(target);
      return;
    }

    await _pages.animateToPage(
      target,
      duration: Duration(milliseconds: (target - from).abs() > 0 ? 220 : 160),
      curve: Curves.easeOutCubic,
    );
    if (!mounted) return;
    _adoptPage(target);
  }

  /// Makes the tab strip follow the pager, rather than the other way round.
  ///
  /// `onPageChanged` is deliberately unused: it fires the moment the rounding
  /// flips, which would highlight the next terminal while the finger is still
  /// deciding whether it meant it.
  void _adoptPage(int index) {
    if (index >= 0 && _manager.activeIndex != index) {
      _manager.selectIndex(index);
    }
  }

  // -------------------------------------------------------------- wheel paging

  /// Turns a horizontal wheel or trackpad swipe into a page turn.
  ///
  /// This cannot go through the pager's own `Scrollable`: pointer signals are
  /// dispatched through `GestureBinding`'s signal resolver, which lets exactly
  /// one handler win, and the terminal output's vertical list is deeper in the
  /// hit-test path so it registers first. It then computes a delta of zero for
  /// a horizontal scroll and swallows the event, leaving the pager nothing.
  /// Hence a [Listener] above the pager, which sees the event regardless.
  void _handlePointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    final dx = event.scrollDelta.dx;
    // A vertical wheel belongs to the output list.
    if (dx.abs() < 1) return;
    // `page` asserts when the controller has no positions attached yet.
    if (!_pages.hasClients) return;

    if (_wheelTimer == null) _wheelStartPage = _pages.page ?? 0;
    _wheelPending += dx;
    _wheelTimer?.cancel();
    _wheelTimer = Timer(const Duration(milliseconds: 90), _flushWheel);
  }

  void _flushWheel() {
    _wheelTimer = null;
    if (!mounted || !_pages.hasClients) return;

    final pending = _wheelPending;
    _wheelPending = 0;
    if (pending == 0) return;

    final last = _manager.sessionCount - 1;
    if (last <= 0) return;

    final from = _wheelStartPage.round().clamp(0, last);
    // Wheel notches are coarse and arrive in bursts, so a burst moves exactly
    // one terminal in the direction it was pushed, however many notches landed.
    final target = (from - pending.sign.toInt()).clamp(0, last);
    if (target == from) return;

    unawaited(
      _pages.animateToPage(
        target,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      ),
    );
    _adoptPage(target);
  }

  void _createSession(ShellKind kind) {
    final session = _manager.create(kind: kind);
    _editorFor(session.id).controller.clear();
    // The pager jump itself is `_handleManagerChanged`'s job, through
    // `_syncPages`; here the new terminal only needs the keyboard.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focusActive();
    });
  }

  void _focusActive() {
    if (!mounted) return;
    _activeEditor?.focusNode.requestFocus();
  }

  /// Creates a terminal, asking which kind only where there is a real choice.
  ///
  /// On a platform that can run a local shell the sheet is worth showing: local
  /// and sandbox are both usable and they do different things. Where it cannot,
  /// there is exactly one option, so the dialog is skipped entirely and a
  /// sandbox terminal is created directly.
  Future<void> _openNewTerminal() async {
    if (!localShellAvailable()) {
      _createSession(ShellKind.sandbox);
      return;
    }
    final kind = await showNewTerminalSheet(context, localAvailable: true);
    if (kind == null || !mounted) return;
    _createSession(kind);
  }

  Future<void> _renameSession(TerminalSession session) async {
    final controller = TextEditingController(text: session.title);
    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('重命名终端'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(hintText: '终端名称'),
          onSubmitted: (value) => Navigator.of(context).pop(value),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (result != null) _manager.rename(session.id, result);
  }

  // ------------------------------------------------------------------ actions

  Future<void> _submit(TerminalSession session, String raw) async {
    final editor = _editorFor(session.id);
    if (session.busy && !session.backend.attached) {
      _showSnack('上一条命令仍在运行，可点输入行右侧的「中断」或按 Ctrl+C');
      return;
    }
    editor.controller.clear();
    if (session.id == _manager.active?.id) {
      setState(() {
        _ctrl = false;
        _alt = false;
      });
    }
    await session.submit(raw);
    if (mounted) editor.focusNode.requestFocus();
  }

  void _showSnack(String message) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(message), duration: const Duration(seconds: 2)),
      );
  }

  // -------------------------------------------------------------- pinch zoom

  void _handlePinchStart(ScaleStartDetails details) {
    _pinchBaseFont = _manager.fontSize;
    if (!_zooming) setState(() => _zooming = true);
  }

  void _handlePinchUpdate(ScaleUpdateDetails details) {
    // The recognizer claims the gesture as soon as the second finger lands, but
    // guard anyway: after one finger lifts `details.scale` is meaningless.
    if (details.pointerCount < 2) return;
    _manager.fontSize = _pinchBaseFont * details.scale;
  }

  void _handlePinchEnd(ScaleEndDetails details) {
    if (!_zooming) return;
    setState(() => _zooming = false);
  }

  // ----------------------------------------------------------- text editing

  void _refocus() {
    if (!mounted) return;
    final editor = _activeEditor;
    if (editor != null && !editor.focusNode.hasFocus) {
      editor.focusNode.requestFocus();
    }
  }

  void _setInput(_SessionEditor editor, String text) {
    editor.controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }

  void _insertText(_SessionEditor editor, String text) {
    final value = editor.controller.value;
    final selection = value.selection;
    final start = selection.isValid ? selection.start : value.text.length;
    final end = selection.isValid ? selection.end : value.text.length;
    final next = value.text.replaceRange(start, end, text);
    editor.controller.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: start + text.length),
    );
  }

  void _moveCursor(_SessionEditor editor, int delta) {
    final text = editor.controller.text;
    final selection = editor.controller.selection;
    final current = selection.isValid ? selection.baseOffset : text.length;
    final target = (current + delta).clamp(0, text.length);
    editor.controller.selection = TextSelection.collapsed(offset: target);
  }

  void _moveTo(_SessionEditor editor, int offset) {
    final clamped = offset.clamp(0, editor.controller.text.length);
    editor.controller.selection = TextSelection.collapsed(offset: clamped);
  }

  void _selectAll(_SessionEditor editor) {
    editor.controller.selection = TextSelection(
      baseOffset: 0,
      extentOffset: editor.controller.text.length,
    );
  }

  void _backspace(_SessionEditor editor) {
    final value = editor.controller.value;
    final selection = value.selection;
    final start = selection.isValid ? selection.start : value.text.length;
    final end = selection.isValid ? selection.end : value.text.length;

    if (start == end) {
      if (start == 0) return;
      editor.controller.value = TextEditingValue(
        text: value.text.replaceRange(start - 1, start, ''),
        selection: TextSelection.collapsed(offset: start - 1),
      );
    } else {
      editor.controller.value = TextEditingValue(
        text: value.text.replaceRange(start, end, ''),
        selection: TextSelection.collapsed(offset: start),
      );
    }
  }

  void _deleteForward(_SessionEditor editor) {
    final value = editor.controller.value;
    final selection = value.selection;
    final start = selection.isValid ? selection.start : value.text.length;
    final end = selection.isValid ? selection.end : value.text.length;

    if (start != end) {
      editor.controller.value = TextEditingValue(
        text: value.text.replaceRange(start, end, ''),
        selection: TextSelection.collapsed(offset: start),
      );
      return;
    }
    if (start >= value.text.length) return;
    editor.controller.value = TextEditingValue(
      text: value.text.replaceRange(start, start + 1, ''),
      selection: TextSelection.collapsed(offset: start),
    );
  }

  void _killToEnd(_SessionEditor editor) {
    final value = editor.controller.value;
    final selection = value.selection;
    final start = selection.isValid ? selection.start : value.text.length;
    editor.controller.value = TextEditingValue(
      text: value.text.substring(0, start),
      selection: TextSelection.collapsed(offset: start),
    );
  }

  void _deletePreviousWord(_SessionEditor editor) {
    final value = editor.controller.value;
    final text = value.text;
    final selection = value.selection;
    final start = selection.isValid ? selection.start : text.length;
    if (start == 0) return;

    var index = start;
    while (index > 0 && text[index - 1] == ' ') {
      index--;
    }
    while (index > 0 && text[index - 1] != ' ') {
      index--;
    }

    editor.controller.value = TextEditingValue(
      text: text.substring(0, index) + text.substring(start),
      selection: TextSelection.collapsed(offset: index),
    );
  }

  // ------------------------------------------------------------- key routing

  void _handleText(String text) {
    final editor = _activeEditor;
    if (editor == null) return;
    _insertText(editor, text);
    _refocus();
  }

  void _handleKey(ShortcutKey key) {
    final session = _manager.active;
    final editor = _activeEditor;
    if (editor == null) return;

    switch (key) {
      case ShortcutKey.escape:
        editor.controller.clear();
        FocusScope.of(context).unfocus();
        return;
      case ShortcutKey.toggleKeyboard:
        if (editor.focusNode.hasFocus) {
          FocusScope.of(context).unfocus();
        } else {
          editor.focusNode.requestFocus();
        }
        return;
      case ShortcutKey.tab:
        _insertText(editor, '\t');
      case ShortcutKey.arrowLeft:
        _moveCursor(editor, -1);
      case ShortcutKey.arrowRight:
        _moveCursor(editor, 1);
      case ShortcutKey.arrowUp:
        final previous = session?.historyPrevious();
        if (previous != null) _setInput(editor, previous);
      case ShortcutKey.arrowDown:
        final next = session?.historyNext();
        if (next != null) _setInput(editor, next);
      case ShortcutKey.home:
        _moveTo(editor, 0);
      case ShortcutKey.end:
        _moveTo(editor, editor.controller.text.length);
      case ShortcutKey.pageUp:
        editor.scroll.pageUp();
        return;
      case ShortcutKey.pageDown:
        editor.scroll.pageDown();
        return;
      case ShortcutKey.enter:
        if (session != null) _submit(session, editor.controller.text);
        return;
      case ShortcutKey.backspace:
        _backspace(editor);
      case ShortcutKey.delete:
        _deleteForward(editor);
      case ShortcutKey.clear:
        session?.clear();
        // The half-typed command lives in the editor, not the session buffer,
        // so "clear" has to drop it too or the text survives the wipe.
        editor.controller.clear();
        editor.scroll.toBottom();
      case ShortcutKey.interrupt:
        session?.interrupt();
      case ShortcutKey.paste:
        _paste();
        return;
      case ShortcutKey.selectAll:
        _selectAll(editor);
        return;
      case ShortcutKey.copyAll:
        _copyAll();
        return;
    }
    _refocus();
  }

  /// Sticky-modifier path, driven by the "更多" panel of the shortcut bar.
  void _handleCtrlLetter(String letter) {
    final editor = _activeEditor;
    if (editor == null) return;

    final useAlt = _alt;
    final useCtrl = _ctrl;

    setState(() {
      _ctrl = false;
      _alt = false;
    });

    if (useAlt) {
      _insertText(editor, '\u001B${letter.toLowerCase()}');
      _refocus();
      return;
    }
    if (!useCtrl) {
      _insertText(editor, letter.toLowerCase());
      _refocus();
      return;
    }
    _applyCtrlAction(editor, letter);
    _refocus();
  }

  /// Readline-style Ctrl shortcuts applied to the input line.
  void _applyCtrlAction(_SessionEditor editor, String letter) {
    final session = _manager.active;

    switch (letter) {
      case 'A':
        _moveTo(editor, 0);
      case 'E':
        _moveTo(editor, editor.controller.text.length);
      case 'U':
        editor.controller.clear();
      case 'K':
        _killToEnd(editor);
      case 'W':
        _deletePreviousWord(editor);
      case 'H':
        _backspace(editor);
      case 'C':
        if (session != null && session.busy) {
          session.interrupt();
        } else {
          editor.controller.clear();
          session?.appendNotice('^C');
        }
      case 'D':
        if (editor.controller.text.isEmpty) {
          _manager.closeActive();
        } else {
          _deleteForward(editor);
        }
      case 'L':
        session?.clear();
        editor.scroll.toBottom();
      case 'Z':
        session?.interrupt();
    }
  }

  /// Hardware Ctrl / Alt combos. Only reacts while the physical modifier is
  /// held, so it never conflicts with the sticky Ctrl of the shortcut bar.
  KeyEventResult _handleHardwareKey(
    TerminalSession session,
    FocusNode node,
    KeyEvent event,
  ) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;

    final keyboard = HardwareKeyboard.instance;
    final physicalCtrl = keyboard.isControlPressed;
    final physicalAlt = keyboard.isAltPressed;
    if (!physicalCtrl && !physicalAlt) return KeyEventResult.ignored;

    final label = event.logicalKey.keyLabel;
    if (label.length != 1) return KeyEventResult.ignored;
    final letter = label.toUpperCase();
    if (letter.codeUnitAt(0) < 0x41 || letter.codeUnitAt(0) > 0x5A) {
      return KeyEventResult.ignored;
    }

    final editor = _editorFor(session.id);
    if (physicalAlt && !physicalCtrl) {
      _insertText(editor, '\u001B${label.toLowerCase()}');
    } else {
      _applyCtrlAction(editor, letter);
    }
    return KeyEventResult.handled;
  }

  // --------------------------------------------------------------- clipboard

  Future<void> _paste() async {
    final editor = _activeEditor;
    if (editor == null) return;
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (text == null || text.isEmpty) return;
    _insertText(editor, text.replaceAll('\r\n', ' ').replaceAll('\n', ' '));
    _refocus();
  }

  Future<void> _copyAll() async {
    final session = _manager.active;
    if (session == null) return;

    final buffer = StringBuffer();
    for (final line in session.lines) {
      buffer.writeln(line.text);
    }
    await Clipboard.setData(ClipboardData(text: buffer.toString()));
    if (!mounted) return;
    _showSnack('已复制 ${session.lines.length} 行输出');
  }

  // ------------------------------------------------------------------ dialogs

  void _handleMenu(_MenuAction action) {
    final session = _manager.active;

    switch (action) {
      case _MenuAction.selectTerminal:
        // Handled by the row's own `onTap`, which knows which terminal it is.
        break;
      case _MenuAction.copyAll:
        _copyAll();
      case _MenuAction.clear:
        session?.clear();
        // The half-typed command lives in the editor, not the session buffer,
        // so clearing the screen has to drop it too or the text survives the wipe.
        final editor = _activeEditor;
        editor?.controller.clear();
        editor?.scroll.toBottom();
      case _MenuAction.rename:
        if (session != null) _renameSession(session);
      case _MenuAction.closeCurrent:
        _manager.closeActive();
      case _MenuAction.closeAll:
        _manager.closeAll();
      case _MenuAction.shortcuts:
        _showShortcutHelp();
      case _MenuAction.appearance:
        showAppearanceSheet(context, _manager);
      case _MenuAction.networkTools:
        _showNetworkTools();
      case _MenuAction.about:
        _showAbout();
    }
  }

  void _showShortcutHelp() {
    const rows = <(String, String)>[
      ('Esc', '收起软键盘并清空当前输入'),
      ('Tab', '在输入框中插入制表符'),
      ('Ctrl', '粘滞修饰键，配合下方字母行使用一次后自动解锁'),
      ('Alt', '粘滞修饰键，发送 ESC + 字母（readline 的 Meta 键）'),
      ('↑ / ↓', '在命令历史中前后翻阅'),
      ('← / →', '移动输入光标'),
      ('Home / End', '跳到输入行首 / 行尾'),
      ('PgUp / PgDn', '上下翻页浏览输出'),
      ('^C', '中断正在运行的命令；空闲时清空当前输入'),
      ('^L', '清屏'),
      ('^A / ^E', '跳到行首 / 行尾'),
      ('^U / ^K / ^W', '清空输入 / 删除光标之后 / 删除前一个单词'),
      ('^D', '输入为空时关闭当前终端'),
      ('点按画布', '任意位置点按都能聚焦输入行'),
      ('左右滑动', '在多个终端之间切换（等同于点标签页）'),
      ('双指捏合', '缩放终端字号（10–22）'),
      ('更多', '展开符号、常用命令与 Ctrl 组合键'),
    ];

    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('快捷键说明'),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                for (final row in rows)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        SizedBox(
                          width: 96,
                          child: Text(
                            row.$1,
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 12.5,
                            ),
                          ),
                        ),
                        Expanded(
                          child: Text(
                            row.$2,
                            style: const TextStyle(fontSize: 12.5, height: 1.4),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
        actions: <Widget>[
          FilledButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  void _showNetworkTools() {
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('内置网络工具'),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  kNetworkToolsHelp,
                  style: const TextStyle(
                    fontSize: 12.5,
                    height: 1.6,
                    fontFamily: 'monospace',
                  ),
                ),
                const SizedBox(height: 14),
                const Text(
                  '这些工具由应用自己实现，在任意终端里都能直接用，'
                  '包括沙盒终端。ssh / sftp / scp 用纯 Dart 的 SSH 客户端，'
                  '所以手机上也能用。',
                  style: TextStyle(fontSize: 12.5, height: 1.5),
                ),
              ],
            ),
          ),
        ),
        actions: <Widget>[
          FilledButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
  }

  void _showAbout() {
    showAboutDialog(
      context: context,
      applicationName: 'ShellCat',
      applicationVersion: '1.0.0',
      applicationIcon: const Icon(Icons.terminal_rounded, size: 36),
      children: <Widget>[
        const SizedBox(height: 8),
        const Text(
          'Material 3 风格的多终端应用：全屏终端画布、多终端标签与左右滑动切换、'
          'ANSI 颜色输出、命令历史，以及底部可展开的快捷键栏。\n\n'
          '内置 curl / wget / dig / nslookup / nc / telnet / ping / '
          'traceroute / ssh / sftp / scp 等网络工具。',
        ),
      ],
    );
  }

  // ------------------------------------------------------------------- build

  @override
  Widget build(BuildContext context) {
    final sessions = _manager.sessions;
    final session = _manager.active;
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;

    return Scaffold(
      // The body handles the keyboard itself so the key row can ride above it
      // instead of being covered.
      resizeToAvoidBottomInset: false,
      // The window is painted in the *canvas* colour rather than the seeded
      // surface colour. The seeded surface is tinted, so any sliver of it that
      // shows — the strip the keyboard slides over, the area behind the
      // gesture bar — reads as a band of a different colour across the
      // terminal.
      backgroundColor: AppTheme.palette(context).background,
      appBar: _buildAppBar(),
      body: Padding(
        padding: EdgeInsets.only(bottom: keyboard),
        child: SafeArea(
          // The canvas starts directly under the status bar, so the terminal
          // really is the whole window. The bottom inset is taken here as well:
          // with the keyboard down the last line would otherwise sit behind the
          // gesture bar. With the keyboard up the padding resolves to zero, so
          // nothing extra is inserted above it.
          top: true,
          bottom: true,
          child: _buildWorkspace(sessions, session),
        ),
      ),
    );
  }

  /// The full-chrome top bar: app identity, the active terminal's status line,
  /// and the actions a mouse user reaches for most.
  PreferredSizeWidget _buildAppBar() {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final session = _manager.active;

    return AppBar(
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            'ShellCat',
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 3),
          if (session == null)
            Text(
              '未打开终端 · 点击右上角新建',
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            )
          else
            ListenableBuilder(
              listenable: session,
              builder: (context, _) => Text(
                '${session.busy ? '运行中 · ' : ''}'
                '${session.attached ? '${session.backend.attachLabel} · ' : ''}'
                '${session.shellLabel} · ${session.displayCwd}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
      actions: <Widget>[
        IconButton(
          onPressed: _openNewTerminal,
          icon: const Icon(Icons.add_rounded),
          tooltip: '新建终端 (Ctrl+T)',
        ),
        IconButton(
          onPressed: () => showAppearanceSheet(context, _manager),
          icon: const Icon(Icons.palette_outlined),
          tooltip: '外观设置',
        ),
        PopupMenuButton<_MenuAction>(
          tooltip: '更多操作',
          icon: const Icon(Icons.more_vert_rounded),
          onSelected: _handleMenu,
          itemBuilder: (context) => _menuItems(),
        ),
        const SizedBox(width: 4),
      ],
    );
  }

  /// Menu entries, shared by the app bar's overflow button so the list can
  /// never drift out of sync with the actions [_handleMenu] implements.
  List<PopupMenuEntry<_MenuAction>> _menuItems() =>
      <PopupMenuEntry<_MenuAction>>[
        ..._terminalListItems(),
        if (_manager.sessionCount > 1) const PopupMenuDivider(),
        const PopupMenuItem<_MenuAction>(
          value: _MenuAction.copyAll,
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.copy_all_rounded, size: 20),
            title: Text('复制全部输出'),
          ),
        ),
        const PopupMenuItem<_MenuAction>(
          value: _MenuAction.clear,
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.cleaning_services_outlined, size: 20),
            title: Text('清空当前终端'),
          ),
        ),
        const PopupMenuItem<_MenuAction>(
          value: _MenuAction.rename,
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.drive_file_rename_outline, size: 20),
            title: Text('重命名当前终端'),
          ),
        ),
        const PopupMenuDivider(),
        const PopupMenuItem<_MenuAction>(
          value: _MenuAction.closeCurrent,
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.close_rounded, size: 20),
            title: Text('关闭当前终端'),
          ),
        ),
        const PopupMenuItem<_MenuAction>(
          value: _MenuAction.closeAll,
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.layers_clear_rounded, size: 20),
            title: Text('关闭全部终端'),
          ),
        ),
        const PopupMenuDivider(),
        const PopupMenuItem<_MenuAction>(
          value: _MenuAction.networkTools,
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.public_rounded, size: 20),
            title: Text('内置网络工具'),
          ),
        ),
        const PopupMenuItem<_MenuAction>(
          value: _MenuAction.shortcuts,
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.keyboard_alt_outlined, size: 20),
            title: Text('快捷键说明'),
          ),
        ),
        PopupMenuItem<_MenuAction>(
          value: _MenuAction.appearance,
          child: const ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.palette_outlined, size: 20),
            title: Text('外观设置'),
          ),
        ),
        const PopupMenuDivider(),
        const PopupMenuItem<_MenuAction>(
          value: _MenuAction.about,
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.info_outline_rounded, size: 20),
            title: Text('关于 ShellCat'),
          ),
        ),
      ];

  /// The open terminals, so they can be reached by name.
  ///
  /// The strip only shows short tab labels, so the menu still names every
  /// terminal in full and lets a keyboard or screen-reader user jump straight
  /// to one. Omitted entirely when there is just one, where it would be a
  /// heading over a single row.
  List<PopupMenuEntry<_MenuAction>> _terminalListItems() {
    final sessions = _manager.sessions;
    if (sessions.length < 2) return const <PopupMenuEntry<_MenuAction>>[];

    final active = _manager.active;
    return <PopupMenuEntry<_MenuAction>>[
      PopupMenuItem<_MenuAction>(
        enabled: false,
        height: 30,
        child: Text(
          '终端列表',
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.5,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ),
      for (final session in sessions)
        PopupMenuItem<_MenuAction>(
          value: _MenuAction.selectTerminal,
          // Stashed on the entry rather than on the enum: which terminal is
          // meant is per-row data, not an action.
          onTap: null,
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(
              session.id == active?.id
                  ? Icons.radio_button_checked_rounded
                  : Icons.radio_button_unchecked_rounded,
              size: 18,
              color: session.id == active?.id
                  ? Theme.of(context).colorScheme.primary
                  : null,
            ),
            title: Text(
              session.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontWeight: session.id == active?.id
                    ? FontWeight.w600
                    : FontWeight.normal,
              ),
            ),
            onTap: () {
              Navigator.of(context).pop(_MenuAction.selectTerminal);
              _manager.select(session.id);
            },
          ),
        ),
    ];
  }

  Widget _buildWorkspace(
    List<TerminalSession> sessions,
    TerminalSession? session,
  ) {
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.keyT, control: true):
            _openNewTerminal,
        const SingleActivator(LogicalKeyboardKey.keyW, control: true):
            _manager.closeActive,
        const SingleActivator(LogicalKeyboardKey.tab, control: true):
            _manager.cycle,
        const SingleActivator(LogicalKeyboardKey.keyL, control: true): () {
          _manager.active?.clear();
        },
        const SingleActivator(LogicalKeyboardKey.pageUp): () =>
            _activeEditor?.scroll.pageUp(),
        const SingleActivator(LogicalKeyboardKey.pageDown): () =>
            _activeEditor?.scroll.pageDown(),
      },
      child: Focus(
        autofocus: true,
        child: Stack(
          children: <Widget>[
            // The bar is handed what the column can actually spare: the strip,
            // the canvas and a raised keyboard between them can leave less than
            // the expanded panel would take, and a fixed cap there overflowed
            // the column. See [ShortcutBar.maxBarHeight].
            LayoutBuilder(
              builder: (context, box) => Column(
                children: <Widget>[
                  // The strip is the entry point to the per-terminal long-press
                  // menu, so it earns its keep even with a single tab — that tab
                  // is how you rename or close the one you are on. It floats over
                  // the canvas rather than sitting in a bar, so it inherits the
                  // canvas colour (`flat`).
                  if (sessions.isNotEmpty)
                    TerminalTabStrip(
                      sessions: sessions,
                      activeId: session?.id,
                      pagePosition: _pagePosition,
                      flat: true,
                      onSelect: _manager.select,
                      onClose: _manager.close,
                      onCloseOthers: _manager.closeOthers,
                      onCloseAll: _manager.closeAll,
                      onRename: _renameSession,
                    ),
                  Expanded(
                    // Two-finger pinch zooms the font. The recognizer only claims
                    // the gesture once a second finger is down, so one finger
                    // still means swipe / scroll. See [_PinchGestureRecognizer].
                    child: RawGestureDetector(
                      gestures: <Type, GestureRecognizerFactory>{
                        _PinchGestureRecognizer:
                            GestureRecognizerFactoryWithHandlers<
                              _PinchGestureRecognizer
                            >(
                              _PinchGestureRecognizer.new,
                              (recognizer) => recognizer
                                ..onStart = _handlePinchStart
                                ..onUpdate = _handlePinchUpdate
                                ..onEnd = _handlePinchEnd,
                            ),
                      },
                      // SelectionArea deliberately wraps the PageView rather than
                      // the other way round. SelectableRegion registers its own
                      // horizontal drag recognizer for touch pointers; placed
                      // *inside* a page it would be deeper in the hit-test path
                      // than the PageView's, win the gesture arena, and make
                      // swiping between terminals impossible. As an ancestor it
                      // still provides drag selection with a mouse and long-press
                      // selection on touch, while leaving the horizontal swipe to
                      // the page view.
                      child: SelectionArea(
                        child: Listener(
                          onPointerSignal: _handlePointerSignal,
                          child: NotificationListener<ScrollNotification>(
                            onNotification: _handleScrollNotification,
                            child: PageView.builder(
                              controller: _pages,
                              itemCount: sessions.length,
                              scrollBehavior: const _PagerScrollBehavior(),
                              // Without this, PageView wraps `physics` in its own
                              // `_kPagePhysics` and only consults it as a
                              // fallback — so both the custom physics below and
                              // any threshold change would be silently ignored.
                              pageSnapping: false,
                              // Suppresses the momentum coast and hands the
                              // decision to [_settlePage], which uses a much
                              // lower threshold than PageView's own 50%.
                              physics: const _SettlePhysics(),
                              itemBuilder: (context, index) =>
                                  _buildTerminal(sessions[index]),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                  // The key row is always on screen: it is the app's keyboard
                  // for the shortcuts a soft keyboard cannot produce (Esc, Tab,
                  // Ctrl...), not an accessory that appears with one.
                  if (session != null)
                    ListenableBuilder(
                      listenable: session,
                      builder: (context, _) => _buildShortcutBar(
                        session,
                        availableHeight: box.maxHeight,
                        stripVisible: sessions.isNotEmpty,
                      ),
                    ),
                ],
              ),
            ),
            if (_zooming)
              Positioned(
                top: 14,
                left: 0,
                right: 0,
                child: Center(child: _ZoomBadge(size: _manager.fontSize)),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildTerminal(TerminalSession session) {
    final editor = _editorFor(session.id);

    return TerminalOutputView(
      key: ValueKey<String>(session.id),
      session: session,
      scrollController: editor.scroll,
      fontSize: _manager.fontSize,
      wrap: _manager.wrapLines,
      inputController: editor.controller,
      focusNode: editor.focusNode,
      onSubmitted: (value) => _submit(session, value),
      onInterrupt: session.interrupt,
      onKeyEvent: (node, event) => _handleHardwareKey(session, node, event),
    );
  }

  Widget _buildShortcutBar(
    TerminalSession session, {
    required double availableHeight,
    required bool stripVisible,
  }) {
    return ShortcutBar(
      // The panel yields to the canvas, never the other way round: what is left
      // after the strip and this floor is the most the bar may spend on.
      maxBarHeight:
          availableHeight -
          (stripVisible ? kTerminalTabStripHeight : 0) -
          _minCanvasHeight,
      ctrlActive: _ctrl,
      altActive: _alt,
      expanded: _expanded,
      busy: session.busy,
      attached: session.attached,
      flat: true,
      onCtrlChanged: (value) => setState(() {
        _ctrl = value;
        if (value) _alt = false;
      }),
      onAltChanged: (value) => setState(() {
        _alt = value;
        if (value) _ctrl = false;
      }),
      onExpandedChanged: (value) => setState(() => _expanded = value),
      onText: _handleText,
      onKey: _handleKey,
      onCtrlLetter: _handleCtrlLetter,
    );
  }
}

/// Scroll physics that stop dead the moment the finger lifts.
///
/// The pager animates to its resting page itself (see `_settlePage`), so letting
/// the scrollable add a momentum coast on top would produce two competing
/// motions: a fling, a pause, then a snap. Returning null here ends the scroll
/// immediately, which makes `ScrollEndNotification` fire while the finger
/// position is still exact — the number the settle actually needs.
///
/// Note this only works because the pager runs with `pageSnapping: false`.
/// With snapping on, `PageView` discards the supplied physics and substitutes
/// its own `_kPagePhysics`.
class _SettlePhysics extends ClampingScrollPhysics {
  const _SettlePhysics({super.parent});

  @override
  _SettlePhysics applyTo(ScrollPhysics? ancestor) =>
      _SettlePhysics(parent: buildParent(ancestor));

  @override
  Simulation? createBallisticSimulation(
    ScrollMetrics position,
    double velocity,
  ) => null;
}

/// Adds the mouse to the pointer kinds allowed to drag the canvas.
///
/// `MaterialScrollBehavior` deliberately leaves [PointerDeviceKind.mouse] out so
/// that a mouse drag selects text rather than scrolling. That default is right
/// for the terminal output, but it also meant swiping between terminals did
/// nothing whatsoever on desktop and web — precisely the platforms where the
/// mouse is the pointer the user actually has. Scoped to the pager through
/// `PageView.scrollBehavior`, so the output list keeps its drag-to-select.
class _PagerScrollBehavior extends MaterialScrollBehavior {
  const _PagerScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => <PointerDeviceKind>{
    ...super.dragDevices,
    PointerDeviceKind.mouse,
  };
}

/// A [ScaleGestureRecognizer] that only ever claims the gesture once two or
/// more fingers are down.
///
/// A plain [ScaleGestureRecognizer] would also accept a *single*-finger drag:
/// it resolves as soon as the focal point moves past the pan slop. Sitting above
/// the [PageView] and the output's scroll view, that would fight both of them.
///
/// Claiming on the second pointer-down (rather than waiting for the span to
/// change) matters too. During a pinch each finger travels a long way, so a
/// recognizer that waited for the span slop would race the page view's
/// horizontal drag — and often lose, turning a zoom into a page turn.
class _PinchGestureRecognizer extends ScaleGestureRecognizer {
  @override
  void handleEvent(PointerEvent event) {
    super.handleEvent(event);
    if (event is PointerDownEvent && pointerCount >= 2) {
      resolve(GestureDisposition.accepted);
    }
  }

  @override
  void resolve(GestureDisposition disposition) {
    if (disposition == GestureDisposition.accepted && pointerCount < 2) return;
    super.resolve(disposition);
  }
}

/// Floating HUD shown while a pinch is changing the font size.
class _ZoomBadge extends StatelessWidget {
  const _ZoomBadge({required this.size});

  final double size;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return IgnorePointer(
      child: Material(
        color: scheme.inverseSurface.withValues(alpha: 0.92),
        borderRadius: BorderRadius.circular(20),
        elevation: 3,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.text_fields_rounded,
                size: 16,
                color: scheme.onInverseSurface,
              ),
              const SizedBox(width: 8),
              Text(
                '字号 ${size.round()}',
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: scheme.onInverseSurface,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
