// Logs and errors that tell the developer what happened, why, and what to try next.

enum LogLevel { debug, info, warn, error, off }

class LogEntry {
  LogEntry(this.level, this.stage, this.message, {this.hint, this.data}) : time = DateTime.now();
  final DateTime time;
  final LogLevel level;

  /// Where it happened: template, render, encode, connect, send, status.
  final String stage;
  final String message;

  /// What to try next, in plain words.
  final String? hint;
  final Map<String, Object?>? data;

  @override
  String toString() {
    final t = time.toIso8601String().substring(11, 23);
    final lv = level.name.toUpperCase().padRight(5);
    final b = StringBuffer('[fajfield $t $lv $stage] $message');
    if (data != null && data!.isNotEmpty) b.write(' ${data!.entries.map((e) => '${e.key}=${e.value}').join(' ')}');
    if (hint != null) b.write('\n    → $hint');
    return b.toString();
  }
}

typedef LogSink = void Function(LogEntry entry);

/// Collects every log entry of a job and forwards those at or above [level] to [onLog].
class PrintLogger {
  PrintLogger({this.level = LogLevel.warn, LogSink? onLog}) : onLog = onLog ?? _console;

  /// Prints everything from [level] up to the console.
  factory PrintLogger.console([LogLevel level = LogLevel.debug]) => PrintLogger(level: level);

  /// Keeps entries but prints nothing.
  factory PrintLogger.silent() => PrintLogger(level: LogLevel.off);

  LogLevel level;
  final LogSink onLog;

  /// All entries of all levels, so a job report can show them even when they were not printed.
  final List<LogEntry> history = [];

  static void _console(LogEntry e) => print(e); // ignore: avoid_print

  void log(LogLevel lv, String stage, String message, {String? hint, Map<String, Object?>? data}) {
    final e = LogEntry(lv, stage, message, hint: hint, data: data);
    history.add(e);
    if (history.length > 2000) history.removeRange(0, 500);
    if (level != LogLevel.off && lv.index >= level.index) onLog(e);
  }

  void debug(String stage, String m, {Map<String, Object?>? data}) => log(LogLevel.debug, stage, m, data: data);
  void info(String stage, String m, {Map<String, Object?>? data}) => log(LogLevel.info, stage, m, data: data);
  void warn(String stage, String m, {String? hint, Map<String, Object?>? data}) => log(LogLevel.warn, stage, m, hint: hint, data: data);
  void error(String stage, String m, {String? hint, Map<String, Object?>? data}) => log(LogLevel.error, stage, m, hint: hint, data: data);

  /// Measures how long [body] takes and logs it at debug level.
  Future<T> time<T>(String stage, String what, Future<T> Function() body) async {
    final sw = Stopwatch()..start();
    try {
      return await body();
    } finally {
      debug(stage, '$what took ${sw.elapsedMilliseconds} ms');
    }
  }
}

/// Every failure has a stable [code] you can switch on, a message and a hint.
class PrintException implements Exception {
  PrintException(this.code, this.message, {this.hint, this.cause});
  final PrintErrorCode code;
  final String message;
  final String? hint;
  final Object? cause;

  @override
  String toString() => 'PrintException(${code.name}): $message${hint == null ? '' : '\n  → $hint'}${cause == null ? '' : '\n  cause: $cause'}';
}

enum PrintErrorCode {
  templateInvalid,
  barcodeInvalid,
  tooWide,
  connectTimeout,
  connectRefused,
  hostUnreachable,
  writeFailed,
  printerNotReady,
  unsupported,
}

/// Shows bytes as hex + ASCII, 16 per line, so you can see exactly what goes to the printer.
String hexDump(List<int> bytes, {int max = 512}) {
  final b = StringBuffer();
  final n = bytes.length < max ? bytes.length : max;
  for (var i = 0; i < n; i += 16) {
    final row = bytes.sublist(i, i + 16 > n ? n : i + 16);
    b.write(i.toRadixString(16).padLeft(6, '0'));
    b.write('  ');
    b.write(row.map((x) => x.toRadixString(16).padLeft(2, '0')).join(' ').padRight(48));
    b.write('  ');
    b.writeln(row.map((x) => x >= 32 && x < 127 ? String.fromCharCode(x) : '.').join());
  }
  if (bytes.length > n) b.writeln('… ${bytes.length - n} more bytes');
  return b.toString();
}
