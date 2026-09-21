# ShellCat

一个 Material 3 风格的 Flutter 多终端应用：带**顶栏和标签栏**的完整界面，标签 + 左右滑动切换、可展开的快捷键栏，并内置一整套纯 Dart 实现的网络工具。

![完整界面](preview/01-light.png)

## 界面

顶栏（标题、当前终端状态、新建 / 外观 / 菜单）、标签栏和常驻快捷键栏都在 —— 界面只有这一种，打开就是可用的终端。

底部是一排**纯文字**的按键（`Esc` `Tab` `Ctrl` `Alt` `←` `↑` `↓` `→` …），常驻显示 —— 和画布同色、没有方块边框。手机上没有物理 Esc / Tab / Ctrl，这一排就是它们的替代品。

- **全屏终端画布**：没有底部输入框，也没有发送按钮。提示符就是回滚缓冲的最后一行，直接在画布上打字、回车即执行 —— 和 Windows PowerShell 一样。
- **光标紧跟在提示符后面**：远端 shell 的提示符（`root@server:~# `）是不带换行的输出，它会和输入行**共用同一行**，而不是在下面另起一行输入框。这才是真终端的样子。
- **点按任意位置即可聚焦**输入行。
- **标签栏用 Material 自己的 `TabBar`**：顶部标签切换终端，画布左右滑动效果相同，两者始终同步。指示器是 MD3 原生的下划线，随拖动实时滑动，而不是切换时硬跳。
  外部 `PageView` 通过 `TabController.index` / `.offset` 驱动它 —— 这正是 `TabBarView` 内部的做法（拖动过程中 `offset` 取当前页与控制器下标之差并夹到 ±1，pager 停稳在某一页时同步 `index`）。
- **标签栏里没有新建按钮**：新建只保留在 `+` 和 `Ctrl+T`，同一个动作放两处只是干扰。
- **翻页手感是按 `ViewPager` 重做的**：画布拖动只跟手指走，松手后由应用决定停在哪个终端 —— 拖过约 15% 宽度、或者快速甩一下，就翻页。触摸、触控笔、触控板、**鼠标**拖拽都有效，横向滚轮 / 触控板双指横扫也能翻页。
- **双指捏合缩放**：在画布上双指捏合即可调整字号（10–22），过程中左上角浮出当前字号提示。单指拖动仍然是翻页，两者不会互相抢手势。

各张预览图：`01-light.png` / `02-light-keybar-expanded.png` / `03-dark.png` 是默认界面（顶栏 + 标签栏 + 常驻快捷键栏），`04-inline-prompt.png` 是提示符与光标同行，`05-session-look.png` 是行距一致的连续画布。

> 分页是自己实现的，没有直接用 `PageView` 的吸附。原因写在代码注释里，简单说：
> `PageView` 的物理引擎要求拖过半屏才翻页（实测慢速拖动要 ~70% 宽度），
> 而且**改不了** —— 它会把外部传入的 `physics` 包进自己的 `_kPagePhysics`，
> 只在内置逻辑算不出结果时才回调外部 physics，所以自定义
> `createBallisticSimulation` 是死代码。现在画布以 `pageSnapping: false` 运行，
> 松手后由 `_settlePage` 按位移和释放速度决定停在哪一页。
> 另外 `MaterialScrollBehavior` 默认把鼠标排除在拖动设备之外（为了鼠标拖拽选字），
> 而桌面 / Web 上鼠标恰恰是唯一的指针，所以分页单独放开鼠标，滚轮则另走
> `Listener`（内层输出列表会先抢走 pointer signal）。

## 功能

**多终端**
- 顶部标签栏管理任意数量的终端，每个终端有独立的工作目录、命令历史和输出缓冲
- 标签上的圆点表示运行状态（运行中为高亮色，交互连接中为第三色）
- 标签过多时自动横向滚动，切到哪个标签就把它滚进可视区
- 长按标签打开菜单：重命名 / 关闭终端 / 关闭其他终端 / 关闭所有终端（只有一个终端时后两项置灰而不是消失），点 `×` 关闭，右上角 `+` 新建
- 每个终端的半截输入会各自保留，切走再切回来不会丢
- 关闭最后一个终端后立即自动新建一个，不会出现空状态页

**两种后端**
| 类型 | 说明 |
| --- | --- |
| 本地终端 | 真正在系统上执行命令。Windows 走 `powershell.exe`，其他平台走 `$SHELL -c`。每条命令独立进程，`cd` 由应用维护，输出实时流式回显。Web 上不可用 |
| 沙盒终端 | 内置内存文件系统（`ls` / `cd` / `cat` / `tree` / `echo >` …），不触碰真实系统 |

本地终端启动前会**探测可用的 shell**（Windows 试 `powershell.exe`；其他平台依次试 `$SHELL`、`/bin/sh`、`/system/bin/sh`、`/vendor/bin/sh`），探测结果缓存复用。手机 / 鸿蒙这类沙盒平台上 `/bin/sh` 往往**存在但不可执行**，直接跑就会抛一个裸的 `ProcessException: Permission denied`；现在会先判断平台能力，不可用时给出可读的说明（并提示改用沙盒终端），进程启动失败也会被翻译成「无法启动 xxx：原因」而不是把异常原样漏出去。

沙盒终端存在的意义有三个：想练手但不想污染真实机器；想安全地试 `rm` 这类破坏性命令；以及 Web 等根本没法创建进程的平台。**网络工具在两种终端里都能用**，沙盒终端也照样真的联网。

两种后端的提示符都会把家目录压缩成 `~`（`~/projects $` 而不是 `/home/guest/projects $`）。手机上系统不报 `HOME`，此时退回进程当前目录当作家目录，避免出现 `/storage/Users/cu $` 这种又长又没意义的提示符。`pwd` 仍然打印真实绝对路径，和真 shell 一致。

**终端渲染**
- 完整的 ANSI 转义解析：SGR 加粗 / 暗显 / 下划线 / 反显、16 色 + 256 色（含 `38;5;n`、`38;2;r;g;b`）
- **正确区分 `\r\n` 与裸 `\r`**：`\r\n` 是换行（PTY、SSH、telnet 和大多数网络协议都发这个），裸 `\r` 才是原地重绘（进度条）。`\r` 的含义取决于**紧跟其后的字符**，而这个字符可能还在下一个数据块里，所以要等下一个字符到了才决定
- 4000 行滚动缓冲，自动跟随最新输出，手动上滚后停止跟随
- 支持长按选中与复制

## 内置网络工具

全部由应用自己实现，**不依赖系统是否装了这些命令**，Windows / macOS / Linux / Android / 鸿蒙 / Web 行为一致（Web 除外，见下方限制）。

| 命令 | 说明 |
| --- | --- |
| `curl` | HTTP 客户端。`-X` `-H` `-d` `-I` `-o` `-L/--no-location` `-u` `-m` `-k` `-s` `-v`，重定向由应用自己跟随，`-v` 打印请求 / 响应报文 |
| `wget` | 下载文件，`-O` 指定输出、`-q` 静默、`--no-check-certificate`，带 `\r` 刷新的进度条 |
| `dig` | DNS 查询。支持 `@解析器`、`-x` 反查、`+short`、`-4/-6`，类型覆盖 A AAAA CNAME MX TXT NS SOA PTR SRV CAA |
| `nslookup` | DNS 查询，nslookup 风格输出，支持 `@解析器`、`-type=`、反查 |
| `host` | `nslookup` 的别名 |
| `nc` / `netcat` | 原始 TCP。`-z` 只探测端口、`-l` 监听、`-v` 详细输出；不给 `-z/-l` 时进入交互模式 |
| `telnet` | Telnet 客户端，默认端口 23，交互模式与 `nc` 共用同一套实现 |
| `ping` | TCP 往返延迟探测（见下方限制） |
| `traceroute` / `tracert` | 逐跳路由 |
| `ssh` | SSH 登录或执行远程命令，支持密码与密钥认证 |
| `sftp` | 交互式文件传输，内置 `ls` `cd` `pwd` `cat` `stat` `get` `put` `rm` `mkdir` `rmdir` `rename` `lls` `lcd` `lpwd` `help` `exit` |
| `scp` | 基于 SFTP 的单次文件传输 |

用 `<工具> -h` 查看完整用法，例如 `curl -h`；应用内「更多操作 → 内置网络工具」也会列出同一份清单。

**交互模式**：`nc` / `telnet` / `ssh` / `sftp` 接管输入行后，标题栏与快捷键栏都会提示当前连接，此时输入的内容直接发给对端。输入 `.exit` 断开。

**`^C` 是发给对端的，不是断开连接**：真终端里 Ctrl+C 只是把 `0x03` 写进 PTY，由远端进程决定怎么处理（中断当前命令、回到提示符），连接本身不断。所以 `^C` 会把 `0x03` 转发给远端；只有对端根本没法接收控制字符时（`nc` / `telnet` 的裸 TCP），才退化成断开连接。

**SSH 安全**：
- 密钥认证自动尝试 `~/.ssh/id_ed25519`、`id_ecdsa`、`id_rsa`
- **没有可用私钥时自动弹出密码提示**，不需要加任何参数。`ssh root@host` 直接就能登。密码最多重试 3 次，连续失败才报错
- 密码提示**按真终端的做法打码**（显示为圆点），输入框不会把密码明文摊在屏幕上；密码也不会写进回滚缓冲，更不会进命令历史（`↑` 翻不回来）
- 脚本场景可以加 `--batch` 关掉密码提示，认证失败就直接返回错误（旧写法 `--askpass` 仍然接受，但已是空操作）
- 首次连接采用 TOFU（Trust On First Use）校验主机密钥，指纹记在 `~/.terminax/known_hosts.json`；指纹变化会中止连接并提示，避免中间人攻击
- **交互式 shell 会话**：回车发送的是 **CR**（`0x0d`）而不是 `LF` —— PTY 的行结束符是 CR。stdout / stderr 都挂了错误处理，管道出错会报出来而不是静默停止输出；会话结束时会打印远端的退出码或失败原因（`—— SSH 会话已结束（远端退出码 0）——`），而不是无声无息地断掉

> **不要在写入后调用 `session.flush()`**（`lib/net/net_ssh.dart` 里有详细注释）。
> `SSHSession.flush()` 最终会走到 `dart:io` 的 `Socket.flush()`，而它在整个 flush
> 期间会把 socket 的 sink 标记成 `_isBound`；dartssh2 自己的异步上传循环用的正是
> 同一个 sink，于是「写入 + flush」会赛跑 —— 上传恰好落进 flush 窗口，
> `socket.sink.add()` 抛 `Bad state: StreamSink is bound to a stream`。
> 这个异常发生在 dartssh2 的 `_uploadLoop` future 内部，**应用层接不住**，整个会话
> 就此报废（现象就是「一连上、一执行命令就 SSH 会话已结束」）。
> `write()` 本身就能到达对端，没有东西需要 flush。
>
> 同理，**不要调用 `session.close()` 做收尾**：它返回 `void` 并把内部的 future 丢掉，
> 于是「给已经挂断的对端补发 EOF/CLOSE」这种必然失败的写入会变成 unhandled async
> error（`SocketException: Write failed, errno = 10053`），在会话正常结束后才炸出来。
> 连接交给外层 `client.close()` 收，那个 future 是被 await 的。

**「不回显」不等于「是密码」**：`NetAttachment` 把这两件事拆成了 `echo` 和 `secret`
两个字段。`ssh` 的交互式 shell 是 `echo: false`（远端 PTY 会回显，本地再回显就每
条命令打两遍）但 `secret: false` —— 早先 UI 用 `!attachEcho` 判断要不要打码，结果
把用户自己敲的字符也糊成了圆点。只有 `secret: true`（密码提示）才打码、才不进历史。

### 平台限制

诚实说明两处做不到的地方，没有用假数据糊过去：

- **`ping` 用的是 TCP 握手往返时间**（443 / 80 / 22），不是 ICMP。Dart 无法发送 ICMP 报文，所以拿不到真正的 ICMP RTT；但端口被拒绝（RST）同样说明主机可达，这也是很多环境里唯一能用的探测方式。
- **`traceroute` 会优先调用系统的 `tracert` / `traceroute`**（用 `where` / `which` 查找）。找不到时会明确打印原因 —— 纯 Dart 拿不到 TTL / ICMP，编不出逐跳结果。
- **`dig` / `nslookup` 走 DNS-over-HTTPS**（Google `dns.google` 与 Cloudflare `cloudflare-dns.com`），因为 Dart 没有裸 UDP/53 能力。DoH 不可达时对 A / AAAA 退回到系统的 `InternetAddress.lookup`。
- **Web 上没有任何网络工具**：浏览器沙盒不允许打开裸 TCP / UDP 套接字，命令会直接说明这一点。
- **未实现 Mosh**：Mosh 需要本地 PTY 和 UDP 状态同步，超出纯 Dart 的能力范围。
- **长按选中会触发一条框架断言**：在终端里长按选择文本时，Flutter 自己的
  `scrollable.dart` 会抛 `'!_selectionStartsInScrollable': is not true`。已确认与
  本项目的分页改动无关（把分页恢复成原生实现，断言照样出现），是框架里
  `SelectableRegion` 与 `Scrollable` 的状态标记没有在两次选择之间复位的 bug。
  release 构建下 `assert` 会被剥离，只是 debug 控制台会报错。

## 快捷键栏

常驻在底部，并且是**平铺的文字按键**（无填充、无圆角方块），底色和画布一致。

| 按键 | 作用 |
| --- | --- |
| `Esc` | 收起软键盘并清空输入 |
| `Tab` | 插入制表符 |
| `Ctrl` / `Alt` | 粘滞修饰键，使用一次后自动解锁 |
| `↑` `↓` | 翻阅命令历史 |
| `←` `→` `Home` `End` | 移动输入光标 |
| `PgUp` `PgDn` | 翻页浏览输出 |
| `^C` | 中断运行中的命令；在交互连接里把 `0x03` 转发给对端（不断连接）；空闲时清空输入 |
| `清屏` / `粘贴` / `键盘` | 清空输出 / 粘贴剪贴板 / 收起软键盘 |

点「更多」展开扩展面板，分三组：

- **网络工具**：`curl` `wget` `dig` `nslookup` `ping` `traceroute` `nc -z` `telnet` `ssh` `sftp` `scp`，点一下即填入命令行
- **常用命令**：`pwd` `ls` `dir` `cd ..` `history` `clear` `help` `git status`
- **符号**：`|` `-` `/` `~` `.` `_` `$` `&` `*` `#` … 共 30 个
- **Ctrl 字母行**（Ctrl/Alt 锁定后出现）：`^A` `^E` `^U` `^K` `^W` `^H` `^C` `^D` `^L` `^Z`，按 readline 语义作用于输入行

扩展面板用 `Wrap` 排布，按键会按屏幕宽度自动折行，窄屏上也不会被切掉；主行可横向滚动，右边缘有渐隐提示。

桌面端还支持实体键盘：按住物理 `Ctrl`/`Alt` 组合字母键会触发同样的 readline 动作；`Ctrl+T` 新建、`Ctrl+W` 关闭、`Ctrl+Tab` 切换、`Ctrl+L` 清屏。

## 外观

- 完整 Material 3 主题（`ColorScheme.fromSeed`），支持浅色 / 深色 / 跟随系统
- 6 套主题色可选，字号 10–22 可调，可切换自动换行
- 终端画布使用独立的等宽配色，不随主题色偏移；中文通过字体回退链（Consolas → Microsoft YaHei 等）正常显示

## 运行

```bash
flutter pub get
flutter run              # 选择目标设备
flutter run -d chrome    # Web 只能使用「沙盒终端」，且没有网络工具
```

Windows 桌面构建需要 Visual Studio 的「使用 C++ 的桌面开发」工作负载。

> 本项目使用的 Flutter SDK 是 `flutter_ohos` 分支。如果 `flutter` 命令因
> `No Hmos SDK found` 报错，设置 `HOS_SDK_HOME` 指向任意包含 `hmscore/` 与
> `openharmony/` 子目录的路径即可跳过该校验（纯 Flutter 功能不需要鸿蒙 SDK）。
> 也可以直接加 `--no-pub` —— 平台预检挂在 `regeneratePlatformSpecificToolingIfApplicable`
> 的 `if (!shouldRunPub) return;` 后面，跳过 pub 就顺带跳过了整个鸿蒙 SDK 校验。

## 依赖

除 Flutter 之外只有一个：

```yaml
dartssh2: ^4.1.0   # 纯 Dart 的 SSH / SFTP 客户端
```

用纯 Dart 实现而不是去调系统的 `ssh`，是为了让 `ssh` / `sftp` / `scp` 在**每个平台**都能用 —— 包括手机和没有 OpenSSH 的 Windows。

## 测试

```bash
flutter test --no-pub
```

若测试报 `Unable to connect to flutter_tester process: WebSocketException: Invalid WebSocket upgrade request`，
是环境里设了 `http_proxy` 却没有 `no_proxy`，测试运行器与 `flutter_tester` 之间的本地
WebSocket 被代理拦掉了。加一条 `no_proxy=127.0.0.1,localhost` 即可。

`test/ssh_integration_test.dart` 会拉起一个本地 SSH 服务端（`.workbuddy-ai/tools/fake_sshd.py`，
基于 paramiko）真的连一次、真的发一条命令，用来钉住「交互式 shell 发命令后不能掉线」
这条回归。它需要那个 venv 里有 paramiko，**没有就自动 skip**，不会阻塞测试套件。
之所以要这样一个真服务端：这类 bug 单测完全看不见 —— shell 看起来一切正常，
问题只在真有字节下发的瞬间才出现。

`preview/` 下的截图由 golden 测试离屏渲染生成，用于在没有图形环境时检查 UI。
生成脚本是 `.workbuddy-ai/tools/preview_harness.dart`（刻意放在 `test/` 之外 ——
golden 在字体或光栅化不同的机器上必然失败，它是工具不是测试套件），
文件头写了完整的复制 / 运行 / 清理命令。
