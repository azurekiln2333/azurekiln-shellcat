/// Platform-selecting entry point for the network toolkit.
///
/// `dart:io` is unavailable on Web, so the real implementations (which need
/// `Socket`, `HttpClient` and the system command runner) live in `net_io.dart`
/// and a reporting stub takes over everywhere else.
library;

export 'net_stub.dart' if (dart.library.io) 'net_io.dart';
