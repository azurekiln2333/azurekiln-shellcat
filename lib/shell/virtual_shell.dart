import '../net/net_host.dart';
import 'shell_backend.dart';

/// A self-contained shell backed by an in-memory filesystem.
///
/// It never touches the host machine, so it is safe on every platform (and is
/// the only option on Web). It exists for three reasons: practising shell
/// commands without risk, running destructive commands (`rm -rf`) with no
/// consequences, and giving the app somewhere to work on platforms where
/// spawning a real process is not possible.
class VirtualShellBackend extends BaseShellBackend {
  VirtualShellBackend() {
    _root = _buildTree();
    cwd = '/home/guest';
  }

  static const String _home = '/home/guest';

  late final _Node _root;

  @override
  String get shellLabel => '沙盒终端';

  @override
  String? get homeDirectory => _home;

  /// Working directory and `$` only: the box says who it is when asked
  /// (`whoami`, `hostname`), and `neofetch` shows the whole `user@host`.
  @override
  String get prompt => '$displayCwd\$';

  @override
  String get helpText =>
      '''
ShellCat sandbox shell · an in-memory filesystem (nothing touches your real system)

What this is for:
  · practice shell commands — a fresh terminal restores every file
  · run destructive ones (rm -rf) without consequence
  · usable on platforms that cannot start a process, such as web

Files:
  ls [-l] [-a] [path]   list a directory
  cd <dir>              change directory, ~ and relative paths work
  pwd                   print the working directory
  cat <file>            print a file
  head / tail <file>    first / last lines of a file
  wc <file>             count lines, words and characters
  tree [path]           show a directory as a tree
  mkdir <dir>           create a directory
  touch <file>          create an empty file
  rm [-r] <path>        remove a file or directory
  echo text [> file]    print text, > and >> write it to a file

System:
  date / whoami / uname / hostname / neofetch
  clear                 clear this terminal
  help                  show this text

$kNetworkToolsHelp

Note: the network tools are really online — they leave the sandbox.''';

  @override
  Future<bool> changeDirectory(String target) async {
    final path = resolvePath(target);
    final node = _nodeAt(path);
    if (node == null) {
      emitLine('cd: $target: No such file or directory', OutputKind.stderr);
      return true;
    }
    if (!node.isDirectory) {
      emitLine('cd: $target: Not a directory', OutputKind.stderr);
      return true;
    }
    cwd = path;
    return true;
  }

  @override
  Future<void> runExternal(String command) async {
    final tokens = _tokenize(command);
    if (tokens.isEmpty) return;

    final name = tokens.first;
    final args = tokens.sublist(1);

    switch (name) {
      case 'ls':
      case 'dir':
        _ls(args);
      case 'cat':
        _cat(args);
      case 'echo':
        _echo(args);
      case 'mkdir':
        _mkdir(args);
      case 'touch':
        _touch(args);
      case 'rm':
      case 'del':
        _rm(args);
      case 'rmdir':
        _rm(<String>[...args, '-r']);
      case 'tree':
        _tree(args);
      case 'head':
        _slice(args, fromStart: true);
      case 'tail':
        _slice(args, fromStart: false);
      case 'wc':
        _wc(args);
      case 'date':
        emitLine(DateTime.now().toString().split('.').first);
      case 'whoami':
        emitLine('guest');
      case 'hostname':
        emitLine('shellcat');
      case 'uname':
        emitLine('Shellcat 1.0 · virtual shell');
      case 'neofetch':
        _neofetch();
      default:
        emitLine('$name: command not found', OutputKind.stderr);
    }
  }

  // ---------------------------------------------------------------- commands

  void _ls(List<String> args) {
    final long = args.any((a) => a.startsWith('-') && a.contains('l'));
    final all = args.any((a) => a.startsWith('-') && a.contains('a'));
    final paths = args.where((a) => !a.startsWith('-')).toList();
    final target = paths.isEmpty ? cwd : paths.first;

    final path = resolvePath(target);
    final node = _nodeAt(path);
    if (node == null) {
      emitLine(
        "ls: cannot access '$target': No such file or directory",
        OutputKind.stderr,
      );
      return;
    }

    if (!node.isDirectory) {
      emitLine(_basename(path));
      return;
    }

    final names =
        node.children.keys.where((n) => all || !n.startsWith('.')).toList()
          ..sort();
    if (names.isEmpty) return;

    if (!long) {
      emitLine(names.join('   '));
      return;
    }

    for (final name in names) {
      final child = node.children[name]!;
      final kind = child.isDirectory ? 'd' : '-';
      final size = child.isDirectory
          ? '   -'
          : child.content.length.toString().padLeft(4);
      emitLine('$kind rw-r--r--  guest  guest  $size  $name');
    }
  }

  void _cat(List<String> args) {
    if (args.isEmpty) {
      emitLine('usage: cat <file>', OutputKind.stderr);
      return;
    }
    final file = _fileAt(args.first, program: 'cat');
    if (file == null) return;
    emit(file.content.endsWith('\n') ? file.content : '${file.content}\n');
  }

  void _echo(List<String> args) {
    var redirect = '';
    var append = false;
    final words = <String>[];

    for (var i = 0; i < args.length; i++) {
      final arg = args[i];
      if (arg == '>' || arg == '>>') {
        append = arg == '>>';
        redirect = i + 1 < args.length ? args[i + 1] : '';
        break;
      }
      words.add(arg);
    }

    final text = words.join(' ');
    if (redirect.isEmpty) {
      emitLine(text);
      return;
    }

    final path = resolvePath(redirect);
    final existing = _nodeAt(path);
    if (existing != null && existing.isDirectory) {
      emitLine('echo: $redirect: Is a directory', OutputKind.stderr);
      return;
    }
    if (existing == null) {
      final parent = _nodeAt(_dirname(path));
      if (parent == null || !parent.isDirectory) {
        emitLine('echo: cannot write to $redirect', OutputKind.stderr);
        return;
      }
      parent.children[_basename(path)] = _Node.file('');
    }
    final node = _nodeAt(path)!;
    node.content = append ? '${node.content}$text\n' : '$text\n';
    node.modified = DateTime.now();
  }

  void _mkdir(List<String> args) {
    final paths = args.where((a) => !a.startsWith('-')).toList();
    if (paths.isEmpty) {
      emitLine('usage: mkdir <directory>', OutputKind.stderr);
      return;
    }
    for (final target in paths) {
      final path = resolvePath(target);
      final parent = _nodeAt(_dirname(path));
      if (parent == null || !parent.isDirectory) {
        emitLine(
          "mkdir: cannot create directory '$target': No such file or directory",
          OutputKind.stderr,
        );
        continue;
      }
      if (parent.children.containsKey(_basename(path))) {
        emitLine(
          "mkdir: cannot create directory '$target': File exists",
          OutputKind.stderr,
        );
        continue;
      }
      parent.children[_basename(path)] = _Node.directory();
    }
  }

  void _touch(List<String> args) {
    if (args.isEmpty) {
      emitLine('usage: touch <file>', OutputKind.stderr);
      return;
    }
    final path = resolvePath(args.first);
    final parent = _nodeAt(_dirname(path));
    if (parent == null || !parent.isDirectory) {
      emitLine(
        "touch: cannot touch '${args.first}': No such file or directory",
        OutputKind.stderr,
      );
      return;
    }
    final name = _basename(path);
    parent.children.putIfAbsent(name, () => _Node.file(''));
    parent.children[name]!.modified = DateTime.now();
  }

  void _rm(List<String> args) {
    final recursive = args.any((a) => a.startsWith('-') && a.contains('r'));
    final paths = args.where((a) => !a.startsWith('-')).toList();
    if (paths.isEmpty) {
      emitLine('usage: rm [-r] <path>', OutputKind.stderr);
      return;
    }

    for (final target in paths) {
      final path = resolvePath(target);
      if (path == '/' || path == _home) {
        emitLine("rm: refusing to remove '$path'", OutputKind.stderr);
        continue;
      }
      final parent = _nodeAt(_dirname(path));
      final name = _basename(path);
      final node = parent?.children[name];
      if (node == null) {
        emitLine(
          "rm: cannot remove '$target': No such file or directory",
          OutputKind.stderr,
        );
        continue;
      }
      if (node.isDirectory && !recursive) {
        emitLine(
          "rm: cannot remove '$target': Is a directory",
          OutputKind.stderr,
        );
        continue;
      }
      parent!.children.remove(name);
    }
  }

  void _tree(List<String> args) {
    final target = args.isEmpty ? cwd : args.first;
    final path = resolvePath(target);
    final node = _nodeAt(path);
    if (node == null) {
      emitLine(
        "tree: cannot access '$target': No such file or directory",
        OutputKind.stderr,
      );
      return;
    }

    var directories = 0;
    var files = 0;

    void walk(_Node current, String prefix) {
      final names = current.children.keys.toList()..sort();
      for (var i = 0; i < names.length; i++) {
        final isLast = i == names.length - 1;
        final child = current.children[names[i]]!;
        emitLine('$prefix${isLast ? '└── ' : '├── '}${names[i]}');
        if (child.isDirectory) {
          directories++;
          walk(child, '$prefix${isLast ? '    ' : '│   '}');
        } else {
          files++;
        }
      }
    }

    emitLine(_tilde(path));
    walk(node, '');
    emitLine('');
    emitLine('$directories directories, $files files');
  }

  void _slice(List<String> args, {required bool fromStart}) {
    var count = 10;
    final paths = <String>[];
    for (var i = 0; i < args.length; i++) {
      final arg = args[i];
      if (arg == '-n' && i + 1 < args.length) {
        count = int.tryParse(args[++i]) ?? count;
      } else if (!arg.startsWith('-')) {
        paths.add(arg);
      }
    }
    if (paths.isEmpty) {
      emitLine(
        'usage: ${fromStart ? 'head' : 'tail'} [-n lines] <file>',
        OutputKind.stderr,
      );
      return;
    }

    final file = _fileAt(paths.first, program: fromStart ? 'head' : 'tail');
    if (file == null) return;

    final lines = file.content.split('\n');
    if (lines.isNotEmpty && lines.last.isEmpty) lines.removeLast();
    final slice = fromStart
        ? lines.take(count)
        : lines.skip(lines.length - count < 0 ? 0 : lines.length - count);
    for (final line in slice) {
      emitLine(line);
    }
  }

  void _wc(List<String> args) {
    if (args.isEmpty) {
      emitLine('usage: wc <file>', OutputKind.stderr);
      return;
    }
    final file = _fileAt(args.first, program: 'wc');
    if (file == null) return;
    final lines = file.content.split('\n').where((l) => l.isNotEmpty).length;
    final words = file.content
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .length;
    emitLine('$lines $words ${file.content.length} ${args.first}');
  }

  void _neofetch() {
    const art = <String>[
      '   ╭──────────╮   ',
      '   │  ▄▄▄▄▄▄  │   ',
      '   │  █ ▀▀ █  │   ',
      '   │  █ ▄▄ █  │   ',
      '   │  ▀▀▀▀▀▀  │   ',
      '   ╰──────────╯   ',
    ];
    final info = <String>[
      'guest@shellcat',
      '---------------',
      'Shell   : Demo (virtual)',
      'Theme   : Material 3',
      'Terminal: ShellCat',
      'Cwd     : ${_tilde(cwd)}',
    ];

    final height = art.length > info.length ? art.length : info.length;
    for (var i = 0; i < height; i++) {
      final left = i < art.length ? art[i] : ' ' * 18;
      final right = i < info.length ? info[i] : '';
      emit('\u001B[36m$left\u001B[0m  $right\n');
    }
  }

  // ----------------------------------------------------------------- helpers

  /// The file at [target], or null after reporting why there is none.
  ///
  /// [program] is the command the user typed: a tool blames itself, so
  /// `head` and `wc` report the same missing file under their own name.
  _Node? _fileAt(String target, {required String program}) {
    final path = resolvePath(target);
    final node = _nodeAt(path);
    if (node == null) {
      emitLine(
        '$program: $target: No such file or directory',
        OutputKind.stderr,
      );
      return null;
    }
    if (node.isDirectory) {
      emitLine('$program: $target: Is a directory', OutputKind.stderr);
      return null;
    }
    return node;
  }

  _Node? _nodeAt(String path) {
    var current = _root;
    for (final segment in _split(path)) {
      final next = current.children[segment];
      if (next == null) return null;
      current = next;
    }
    return current;
  }

  @override
  String resolvePath(String input) {
    var path = input.trim();
    if (path.isEmpty) return cwd;
    if (path == '~') return _home;
    if (path.startsWith('~/')) path = '$_home/${path.substring(2)}';

    final parts = path.startsWith('/') ? <String>[] : _split(cwd);
    for (final segment in path.split('/')) {
      if (segment.isEmpty || segment == '.') continue;
      if (segment == '..') {
        if (parts.isNotEmpty) parts.removeLast();
        continue;
      }
      parts.add(segment);
    }
    return '/${parts.join('/')}';
  }

  List<String> _split(String path) =>
      path.split('/').where((s) => s.isNotEmpty).toList();

  String _dirname(String path) {
    final parts = _split(path)..removeLast();
    return '/${parts.join('/')}';
  }

  String _basename(String path) {
    final parts = _split(path);
    return parts.isEmpty ? '/' : parts.last;
  }

  /// Kept as a thin alias so the virtual filesystem's own output (`tree`,
  /// `neofetch`) renders paths the same way the prompt does.
  String _tilde(String path) => compactPath(path);

  List<String> _tokenize(String input) {
    final tokens = <String>[];
    final buffer = StringBuffer();
    String? quote;

    void commit() {
      if (buffer.isNotEmpty) {
        tokens.add(buffer.toString());
        buffer.clear();
      }
    }

    for (var i = 0; i < input.length; i++) {
      final char = input[i];
      if (quote != null) {
        if (char == quote) {
          quote = null;
        } else {
          buffer.write(char);
        }
        continue;
      }
      if (char == '"' || char == "'") {
        quote = char;
        continue;
      }
      if (char == ' ') {
        commit();
        continue;
      }
      buffer.write(char);
    }
    commit();
    return tokens;
  }

  _Node _buildTree() {
    final root = _Node.directory();

    _Node dir(_Node parent, String name) {
      final node = _Node.directory();
      parent.children[name] = node;
      return node;
    }

    void file(_Node parent, String name, String content) {
      parent.children[name] = _Node.file(content);
    }

    final home = dir(dir(root, 'home'), 'guest');

    file(
      home,
      '.bashrc',
      '# Terminax demo shell\nexport PS1="\\w\\\$ "\n',
    );
    file(
      home,
      'welcome.txt',
      'Welcome to the ShellCat sandbox.\nEvery file here lives in memory only.\nTry ls, tree, cat welcome.txt.\n',
    );

    final documents = dir(home, 'Documents');
    file(
      documents,
      'notes.md',
      '# 待办\n\n- [x] 搭建多终端框架\n- [x] 接入 Material 3 主题\n- [ ] 支持分屏\n',
    );
    file(documents, 'todo.txt', '写文档\n跑测试\n发版本\n');

    final projects = dir(home, 'projects');
    final terminax = dir(projects, 'terminax');
    file(terminax, 'README.md', '# terminax\n\n一个 Material 3 风格的多终端应用。\n');
    file(
      terminax,
      'pubspec.yaml',
      'name: terminax\ndescription: "A new Flutter project."\nversion: 1.0.0+1\n',
    );
    final lib = dir(terminax, 'lib');
    file(
      lib,
      'main.dart',
      'void main() {\n  runApp(const TerminaxApp());\n}\n',
    );

    final hello = dir(projects, 'hello');
    file(hello, 'main.py', 'print("hello, shellcat")\n');

    final config = dir(home, '.config');
    file(
      config,
      'settings.json',
      '{\n  "theme": "material3",\n  "fontSize": 13\n}\n',
    );

    final etc = dir(root, 'etc');
    file(etc, 'hostname', 'shellcat\n');
    file(etc, 'motd', 'Welcome to ShellCat.\n');

    dir(root, 'tmp');
    dir(dir(root, 'usr'), 'bin');

    return root;
  }
}

class _Node {
  _Node.directory() : isDirectory = true, content = '';

  _Node.file(this.content) : isDirectory = false;

  final bool isDirectory;
  String content;
  final Map<String, _Node> children = <String, _Node>{};
  DateTime modified = DateTime.now();
}
