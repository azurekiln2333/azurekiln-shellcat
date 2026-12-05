# ShellCat — 项目约定

Flutter + Material 3 多终端应用。`lib/` 按 `screens / state / models / shell / net / theme / widgets` 分层。
用户实际跑在**鸿蒙设备**上。

## 总则

- **状态管理**：只用 `ChangeNotifier` + `ListenableBuilder`，不加第三方状态库。重建粒度要小
  （如只包 `ShortcutBar`），终端输出量大，别整屏 rebuild。
- **依赖**：只 `flutter` + `cupertino_icons` + `dartssh2`（纯 Dart SSH/SFTP，`ssh`/`sftp`/`scp`
  全靠它；换成调系统 `ssh` 手机端就用不了）。加依赖前先想清楚。
- **风格**：`flutter_lints`，`dart analyze` 零问题。注释和 UI 文案中文，标识符英文。
  本仓库**不是** `dart format` 干净的，别整体格式化。
- **配色**：终端画布一律用 `TerminalPalette`（`AppTheme.palette(context)`），**不要**用
  `ColorScheme.surface*`，否则换主题色会污染命令输出。
- 外观项（主题色 / 字号 / 明暗 / 折行）集中在 `TerminalManager`，由 `AppearanceSheet` 改。

## 布局：两种模式（`TerminalManager.immersive`）

用户反复抱怨「一个一个输入框看着很难受」「改成传统像 powershell 那样」，所以：

- **默认 = 传统终端模式（`immersive: true`）**：无 AppBar、无标签栏、无常驻快捷键栏，画布就是
  整个窗口。唯一 chrome 是右上角 45% 透明度的 `⋮`（`_buildFloatingOverflow`）—— 手机没有
  Ctrl+T，不留它就进不去外观 / 重命名 / 模式切换。
- **完整界面（`immersive: false`）**：AppBar + 标签栏 + 常驻快捷键栏。用 `⋮` 菜单里的
  「显示标签栏与快捷键栏」切回。
- **快捷键栏在传统模式下是「键盘配件」**：只在软键盘弹起时出现（`keyboardUp`），并且是 **flat**
  样式 —— 纯字形、无填充、无圆角方块，底色用**画布色**而非 `surfaceContainer`。一排填充圆角
  方块正是用户说的「一个一个输入框」。
- `Scaffold.backgroundColor` 也用画布色。用 `scheme.surface` 时，键盘滑过的缝和手势条后面会
  露出一条**颜色不同的横带**。
- 传统模式 `SafeArea(top: true, bottom: true)`（否则最后一行压在手势条下）；完整模式
  `bottom: false`，快捷键栏自带 `SafeArea`。
- 动这块之前先看 `preview/06-terminal-mode.png` 和 `07-terminal-mode-keyboard.png`。

## 交互约定（不要回退）

- 终端是**全屏画布**：提示符是回滚 ListView 的最后一行，没有独立输入栏、没有发送按钮。
- **提示符和光标必须在同一行**：远端提示符是不带换行的输出，是回滚 ListView 的最后一项，
  `_buildInputLine` 把 pending 段和 TextField 放进同一个 Row。别改回「pending 单独占一行」。
  这一行**不能加额外垂直 padding**，否则行距和上面不一致，看着就是一格一格。
- 切换终端：点标签、左右滑动画布、Ctrl+Tab，三条路径必须同步。
- **画布分页是自己实现的，不要"简化"回原生 `PageView` 吸附**（见下）。
- 快捷键栏放在 body 的 Column 里（**不是** `bottomNavigationBar`），软键盘弹出时才能被顶到
  键盘上方。`Scaffold.resizeToAvoidBottomInset` 为 false，body 自己用 `viewInsetsOf(context).bottom`
  做 padding。
- `SelectionArea` 必须是 `PageView` 的**祖先**，不能放进页面内部 —— 否则 `SelectableRegion`
  的横向拖动识别器会赢下手势竞争，画布滑不动。
- `KeyCap` 用 `Center(widthFactor: 1, heightFactor: 1)` 居中，**不要**改回 `Container(alignment: ...)`：
  带 alignment 会套 `Align`，在有界宽度下（`Wrap` 里）撑满整行。
- 标签栏用 Material 自己的 `TabBar`（`TerminalTabStrip`），不要手写指示器。外部 `PageView` 用
  `TabController.index` / `.offset` 驱动它（`offset = clamp(page - index, -1, 1)`，`|page - index| > 1`
  时直接改 `index`）。`indexIsChanging` 期间**不能**写 `offset`（assert）。`TabController` 不能改
  length，增删终端只能整个重建，所以 State 用 `TickerProviderStateMixin`
  （**不是** `SingleTickerProviderStateMixin`，第二个 ticker 会 assert）。标签栏里**不要放新建按钮**。
- 交互连接里本地**不要回显命令**（`echo: true` 的对端自己会回显），否则每条命令打印两遍。
- 密码提示必须 `obscureText`。它只遮**绘制**，`TextEditingController` 里仍是明文，所以断言
  「密码没泄漏」要查 `session.lines` / `session.history`，不能查 widget 树。
- `^C` 在交互连接里是**把 `0x03` 转发给对端**（`NetAttachment.onInterrupt`），不是断开 ——
  真终端里 Ctrl+C 连接不会断。只有对端收不了控制字符时才退化成 detach。
- 捏合缩放走 `_PinchGestureRecognizer`：**必须等第二根手指按下才 accept**（`pointerCount >= 2`），
  不能等 span 超过 slop，否则会和 `PageView` 横向拖动赛跑，把缩放变成翻页。
- **已知框架 bug（非本项目问题）**：长按选字时 `scrollable.dart` 抛
  `'!_selectionStartsInScrollable': is not true`。已 A/B 验证与分页改动无关
  （`SelectableRegion` 的标记在两次选择之间没复位）。release 下 assert 被剥离。

### ⚠️ `PageView` 翻页阈值：改不了物理引擎，但可以不用它

`PageView` 会把外部 `physics` 包进自己的 `_kPagePhysics`（`PageScrollPhysics`），**吸附目标由内置
逻辑算，只在兜底时才回调外部 physics**。所以自定义 `createBallisticSimulation` 是**死代码**
（实测过，硬编码返回值也只对 `pixels=0.0` 那次生效），50% 阈值改不了 —— 慢速拖动要 **~70%**
宽度才翻页。**解法是绕开它**：`pageSnapping: false` 时不套 `_kPagePhysics`，直接用传入的 physics。

- `_SettlePhysics.createBallisticSimulation` 返回 null，去掉松手惯性，让 `ScrollEndNotification`
  在手指位置立即触发；`_settlePage()` 按位移（`_commitFraction = 0.10`）和释放速度
  （`_flingVelocity = 320`）决定停在哪。
- **不要加回 `onPageChanged`**：它在四舍五入翻转时就触发，手指还没决定好就把标签高亮切过去了。
  改在 `_settlePage` 动画结束后调 `_adoptPage()`。
- 鼠标：`MaterialScrollBehavior.dragDevices` **不含 `PointerDeviceKind.mouse`**（为了鼠标拖拽选字），
  所以鼠标拖拽完全不翻页。分页用 `PageView.scrollBehavior` 单独放开鼠标（只影响分页，输出列表仍可选字）。
- 滚轮：pointer signal 走 `GestureBinding` resolver，只允许一个处理器胜出，内层输出列表在命中路径
  更深处先注册，对横向滚动算出 delta=0 把事件吞掉。必须在分页外面套 `Listener` 自己处理，并用
  90ms `Timer` 把连发合并成一次翻页。
- 测量：临时 probe 遍历 `PointerDeviceKind`、扫不同拖动比例打 `activeIndex`。**800x600 默认视口
  不代表手机**，用 1200x2400 @ dpr3 并让内层列表真的可滚。probe 里重复 `pumpWidget` 会复用
  element（连带 `PageController`），必须先 pump 一个 `SizedBox`。
## Shell 后端

- 新增后端 = 继承 `BaseShellBackend`，实现 `shellLabel / prompt / helpText / changeDirectory /
  runExternal`；`cd / pwd / clear / help` 基类已有。
- 家目录统一压成 `~`：覆写 `homeDirectory`，输出用 `displayCwd`。**`pwd` 必须打印真实绝对路径**。
  `compactPath` 前缀匹配必须带分隔符（`/home/guestbook` 不能变 `~book`）。平台不报 `HOME`
  （Android / 鸿蒙）时用进程当前目录兜底，否则提示符是 `/storage/Users/cu $` 这种。
- SSH 密码认证是**自动**的：`onPasswordRequest` 无条件挂提示函数，最多重试 3 次。不要退回
  「让用户加 `--askpass`」；`--askpass` 只是空操作，脚本用 `--batch`。`dartssh2` 每次尝试都会调它。
- 输出 controller 是 `broadcast(sync: true)`，**不要改成异步**，否则命令回显会和上一条输出交错。
- **`\r\n` 是换行，裸 `\r` 才是原地重绘**（`TerminalSession._consume`）。判定 `\r` 的含义要看
  **紧跟其后的字符**，而它可能在下一个数据块里，所以用 `_rowReset` 延迟决定。把每个 `\r` 都当
  重绘会**把整行丢掉**（`\r\n` 里的 `\r` 会清掉刚 append 的那行）。PTY / SSH / telnet 发的都是
  CRLF，表现是「一 SSH 上去输出全没了」，而所有用 `\n` 的测试都测不出来 —— 两种行尾都要覆盖。
- 本地终端启动前先探测 shell（Windows `powershell.exe`；其他依次 `$SHELL`、`/bin/sh`、
  `/system/bin/sh`、`/vendor/bin/sh`），结果缓存。手机 / 鸿蒙上 `/bin/sh` 常**存在但不可执行**，
  直接跑就是裸的 `ProcessException: Permission denied`。用 `localShellAvailable()`（同步、只判平台）
  决定新建终端默认类型，真探测留给第一条命令。`Process.start` 必须 catch `ProcessException`
  并翻译成人话。
- 需要 `dart:io` 的代码必须走条件导出（`local_shell.dart`、`net.dart`），保证 Web 仍能编译。
- `BaseShellBackend` 同时 `implements ShellBackend, NetHost`：网络工具通过 `NetHost` 拿 cwd / 输出 /
  任务生命周期。新增网络工具改 `lib/net/net_io.dart` 的 `_tools` 表，别在 shell 后端加分支。
- 交互式连接（nc / telnet / ssh / sftp）统一走 `NetAttachment`，由它接管输入行。
- **`NetAttachment` 的 `echo` 和 `secret` 是两件事，不要合并**：`echo: false` 只是「本地别回显」
  （远端 PTY 会回显），`secret: true` 才是「打码 + 不进回滚缓冲 + 不进历史」。早先用 `!attachEcho`
  决定打码，把 ssh shell 里用户自己敲的字也糊成了圆点。
- **SSH 写入后绝不调 `session.flush()`**，**收尾也绝不调 `session.close()`**。前者让
  `dart:io` `Socket.flush()` 把 sink 标成 `_isBound`，和 dartssh2 的异步 `_uploadLoop` 赛跑 →
  `Bad state: StreamSink is bound to a stream`，异常在库内部 future 里**应用层接不住**，会话直接报废；
  后者返回 `void` 并丢掉内部 future，给已挂断的对端补发 EOF/CLOSE 会变成 unhandled
  `SocketException (errno 10053)`，在会话正常结束后才炸出来。连接交给外层 `await client.close()`
  并 try/catch。**成因和最小复现见 `dartssh2-interactive-shell` skill**（`lib/net/net_ssh.dart` 也有注释）。

## 环境注意（本机）

- Flutter 是 `flutter_ohos` 分支，`flutter` 子命令会先跑鸿蒙 SDK 预检，没有就 `No Hmos SDK found`
  直接退出。**最省事的绕法是加 `--no-pub`** —— 预检挂在
  `regeneratePlatformSpecificToolingIfApplicable` 的 `if (!shouldRunPub) return;` 后面，跳过 pub
  就顺带跳过整个校验。要跑 pub 时设 `HOS_SDK_HOME` 指向含 `hmscore/` 和 `openharmony/` 的路径
  （stub 在 `~/.workbuddy-ai/tmp/hos_sdk_stub`），**从 Git Bash 调用必须是 Windows 风格路径**
  （`C:\Users\...`），`~/...` 和 `/c/...` 都不认。
- 跑 `flutter test` 前要绕代理，否则 flutter_tester 连不上（`Invalid WebSocket upgrade request`）。
  **只加 `no_proxy` 就够**：`no_proxy=127.0.0.1,localhost flutter test --no-pub`。代理由运行环境
  注入，每个新 shell 都会重新出现。
- 本机没有 Visual Studio，无法 `flutter build windows`；验证用 `dart analyze` + `flutter test` +
  `flutter build web`。

## 视觉验证

没有图形环境时用 golden 测试离屏渲染，产物放 `preview/`。harness 在
`.workbuddy-ai/tools/preview_harness.dart`（放在 `test/` 之外，否则 golden 在别的机器上必挂），
文件头有完整的复制 / 运行 / 清理命令；字体注册、`physicalSize`、裁图那些通用坑见
`flutter-headless-ui-preview` skill。本项目特有的：

- 截图**一定要肉眼看**：`KeyCap` 撑满整行那个 bug 断言测不出来。
- **渲染出来和「你喂进去的东西」对不上就是 bug**：`04` 那张喂了 4 行只出 1 行，才挖出 CRLF
  丢行的 bug。seed 数据要用真实行尾，别只用沙盒后端的 `\n`。
- 裁图范围不对会**看起来像组件丢了**（裁 `TabBar` 指示器时短了 28px 就以为没画）。下结论前先
  按行 / 列采样像素。
- 模拟软键盘：`tester.view.viewInsets = FakeViewPadding(bottom: 逻辑高度 * 3)`
  （`FakeViewPadding` 是**物理**像素）。
- 验证「没有色带」：按列采样像素，整列颜色必须完全一致。

## 复现协议类 bug（不靠猜）

`.workbuddy-ai/tools/` 里的工具专治「代码看起来没错但一连上就崩」，细节见
`dartssh2-interactive-shell` skill：

- `fake_sshd.py` —— paramiko 假 SSH 服务端（`demo`/`demo`），记录收到的每个字节。**不要用
  「连一下再 destroy」探活**：会让 paramiko 卡在半握手，下一个真实连接报 errno 10053。改为盯
  日志里的 listening 行。
- `ssh_probe.dart` / `ssh_min_probe.dart` —— 前者跑真实 `sshCommand`，后者只用 dartssh2，用来
  判定「是我错了还是库错了」。`lib/net/net_ssh.dart` 是纯 Dart，可直接 `dart run`，不必过 Flutter。

判定思路：握手和认证都成功、只有「发送」失败 → 连接建立之后 sink 被绑了，去找 `flush()`；
如果最小 dartssh2 脚本也崩 → 是库层面的交互，不是本项目的 bug。
