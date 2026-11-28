import 'dart:typed_data';

import 'log.dart';

/// How bytes reach the printer. Built in: network (Wi-Fi/LAN), file, memory, and a callback
/// you connect to any Bluetooth or USB plugin in one line.
abstract class PrinterTransport {
  /// Shown in logs, e.g. "network 192.168.1.50:9100".
  String get name;

  Future<void> send(Uint8List bytes, PrintLogger log);

  /// Sends [bytes] and returns what the printer answers, or null if this transport cannot read answers.
  Future<Uint8List?> query(Uint8List bytes, PrintLogger log, {Duration timeout = const Duration(seconds: 2)}) async => null;

  /// Checks the printer can be reached without printing anything. Returns null when this transport cannot check.
  Future<bool?> check(PrintLogger log) async => null;
}

/// Use any plugin: `CallbackTransport((bytes) => myBluetooth.write(bytes))`.
class CallbackTransport extends PrinterTransport {
  CallbackTransport(this._send, {this.name = 'custom', Future<Uint8List?> Function(Uint8List bytes)? query, this.chunkSize, this.chunkDelay = Duration.zero})
      : _query = query;

  final Future<void> Function(Uint8List bytes) _send;
  final Future<Uint8List?> Function(Uint8List bytes)? _query;
  @override
  final String name;

  /// Bluetooth often drops data sent in one big write. Set e.g. 512 bytes with a 20 ms delay.
  final int? chunkSize;
  final Duration chunkDelay;

  @override
  Future<void> send(Uint8List bytes, PrintLogger log) async {
    final size = chunkSize ?? bytes.length;
    var sent = 0;
    try {
      for (var i = 0; i < bytes.length; i += size) {
        final end = i + size > bytes.length ? bytes.length : i + size;
        await _send(Uint8List.sublistView(bytes, i, end));
        sent = end;
        if (chunkDelay > Duration.zero && end < bytes.length) await Future<void>.delayed(chunkDelay);
      }
    } catch (e) {
      throw PrintException(PrintErrorCode.writeFailed, 'Sending to $name failed after $sent of ${bytes.length} bytes',
          hint: sent == 0 ? 'Is the printer connected and paired? Check your plugin\'s connect step.' : 'The connection dropped partway. For Bluetooth set chunkSize: 512 and chunkDelay: 20 ms.',
          cause: e);
    }
  }

  @override
  Future<Uint8List?> query(Uint8List bytes, PrintLogger log, {Duration timeout = const Duration(seconds: 2)}) async =>
      _query == null ? null : await _query!(bytes).timeout(timeout, onTimeout: () => null);
}

/// Keeps the bytes instead of printing: for tests, previews and "show me what would be sent".
class MemoryTransport extends PrinterTransport {
  final List<Uint8List> jobs = [];
  @override
  String get name => 'memory (dry run)';
  Uint8List get last => jobs.isEmpty ? Uint8List(0) : jobs.last;

  @override
  Future<void> send(Uint8List bytes, PrintLogger log) async => jobs.add(bytes);

  @override
  Future<bool?> check(PrintLogger log) async => true;
}
