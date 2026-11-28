import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'log.dart';
import 'transport.dart';

/// A printer on Wi-Fi or LAN (raw port 9100, also called "RAW" or "JetDirect").
class NetworkTransport extends PrinterTransport {
  NetworkTransport(this.host, {this.port = 9100, this.timeout = const Duration(seconds: 5), this.retries = 1, this.chunkSize = 4096});

  final String host;
  final int port;
  final Duration timeout;

  /// Extra attempts when the printer is busy or the Wi-Fi blips.
  final int retries;
  final int chunkSize;

  @override
  String get name => 'network $host:$port';

  Future<Socket> _connect(PrintLogger log) async {
    final sw = Stopwatch()..start();
    log.debug('connect', 'connecting', data: {'host': host, 'port': port, 'timeout_ms': timeout.inMilliseconds});
    try {
      final s = await Socket.connect(host, port, timeout: timeout);
      log.info('connect', 'connected', data: {'host': host, 'port': port, 'ms': sw.elapsedMilliseconds});
      return s;
    } on SocketException catch (e) {
      throw _explain(e, sw.elapsedMilliseconds);
    } on TimeoutException catch (e) {
      throw _explain(e, sw.elapsedMilliseconds);
    }
  }

  PrintException _explain(Object e, int ms) {
    final msg = e.toString().toLowerCase();
    final code = e is SocketException ? e.osError?.errorCode : null;
    if (e is TimeoutException || msg.contains('timed out') || const [110, 60, 10060].contains(code)) {
      return PrintException(PrintErrorCode.connectTimeout, 'No answer from $host:$port after $ms ms',
          hint: 'Check the printer is switched on and on the same Wi-Fi/LAN as this device. '
              'Print the printer\'s self-test page (hold FEED while switching on) to see its real IP address.',
          cause: e);
    }
    if (msg.contains('refused') || const [111, 61, 10061].contains(code)) {
      return PrintException(PrintErrorCode.connectRefused, '$host is there but port $port is closed',
          hint: 'Most printers use 9100. Some use 9101, 6101 or 515. Check the port in the printer\'s network settings, '
              'and make sure no other app is holding the printer.',
          cause: e);
    }
    if (msg.contains('unreachable') || msg.contains('no route') || const [113, 65, 101, 51, 10065, 10051].contains(code)) {
      return PrintException(PrintErrorCode.hostUnreachable, 'This device cannot reach $host',
          hint: 'The phone may be on mobile data or a guest Wi-Fi. Put it on the same network as the printer. '
              'If the printer\'s IP changes, give it a fixed IP in your router.',
          cause: e);
    }
    if (msg.contains('host lookup') || msg.contains('nodename')) {
      return PrintException(PrintErrorCode.hostUnreachable, 'Could not find a device called "$host"', hint: 'Use the printer\'s IP address, e.g. 192.168.1.50.', cause: e);
    }
    return PrintException(PrintErrorCode.writeFailed, 'Network error talking to $host:$port: $e', hint: 'Try again; if it repeats, restart the printer.', cause: e);
  }

  @override
  Future<void> send(Uint8List bytes, PrintLogger log) async {
    for (var attempt = 0;; attempt++) {
      try {
        final s = await _connect(log);
        final sw = Stopwatch()..start();
        try {
          for (var i = 0; i < bytes.length; i += chunkSize) {
            s.add(Uint8List.sublistView(bytes, i, i + chunkSize > bytes.length ? bytes.length : i + chunkSize));
            await s.flush();
          }
          await s.close().timeout(const Duration(seconds: 3), onTimeout: () => null);
        } on SocketException catch (e) {
          throw PrintException(PrintErrorCode.writeFailed, 'Connection to $host dropped while sending', hint: 'The printer may have restarted or run out of memory. Try again; for very long receipts lower bandRows.', cause: e);
        } finally {
          s.destroy();
        }
        log.info('send', 'sent', data: {'bytes': bytes.length, 'ms': sw.elapsedMilliseconds, 'to': name});
        return;
      } on PrintException catch (e) {
        final retry = attempt < retries && e.code != PrintErrorCode.hostUnreachable;
        log.log(retry ? LogLevel.warn : LogLevel.error, 'send', e.message, hint: retry ? 'retrying (${attempt + 1}/$retries)…' : e.hint);
        if (!retry) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 600));
      }
    }
  }

  @override
  Future<Uint8List?> query(Uint8List bytes, PrintLogger log, {Duration timeout = const Duration(seconds: 2)}) async {
    final s = await _connect(log);
    final got = BytesBuilder();
    final done = Completer<void>();
    Timer? quiet;
    void finish() {
      if (!done.isCompleted) done.complete();
    }

    final sub = s.listen((d) {
      got.add(d);
      quiet?.cancel();
      quiet = Timer(const Duration(milliseconds: 250), finish);
    }, onDone: finish, onError: (Object _) => finish());
    s.add(bytes);
    await s.flush();
    await done.future.timeout(timeout, onTimeout: () {});
    quiet?.cancel();
    await sub.cancel();
    s.destroy();
    final r = got.toBytes();
    log.debug('status', 'answer', data: {'bytes': r.length, 'hex': r.take(32).map((x) => x.toRadixString(16).padLeft(2, '0')).join(' ')});
    return r.isEmpty ? null : r;
  }

  @override
  Future<bool?> check(PrintLogger log) async {
    final s = await _connect(log);
    s.destroy();
    return true;
  }
}

/// Writes the printer bytes to a file (.prn / .bin): to inspect them, or to print later with
/// `copy /b file.prn \\PC\SharedPrinter` on Windows or `lp -o raw file.prn` on Linux/Mac.
class FileTransport extends PrinterTransport {
  FileTransport(this.path, {this.append = false});
  final String path;
  final bool append;
  @override
  String get name => 'file $path';

  @override
  Future<void> send(Uint8List bytes, PrintLogger log) async {
    await File(path).writeAsBytes(bytes, mode: append ? FileMode.append : FileMode.write, flush: true);
    log.info('send', 'written', data: {'bytes': bytes.length, 'file': path});
  }

  @override
  Future<bool?> check(PrintLogger log) async => true;
}

class FoundPrinter {
  const FoundPrinter(this.host, this.port, this.ms);
  final String host;
  final int port;
  final int ms;
  @override
  String toString() => '$host:$port (${ms}ms)';
}

/// Finds printers on this device's network by trying port 9100 on every address of the subnet.
/// Takes a few seconds. Pass [subnet] like "192.168.1" to choose the network yourself.
Future<List<FoundPrinter>> discoverPrinters({String? subnet, List<int> ports = const [9100], Duration timeout = const Duration(milliseconds: 400), int parallel = 48, PrintLogger? logger}) async {
  final log = logger ?? PrintLogger();
  final nets = <String>{};
  if (subnet != null) {
    nets.add(subnet);
  } else {
    for (final ni in await NetworkInterface.list(type: InternetAddressType.IPv4)) {
      for (final a in ni.addresses) {
        if (a.isLoopback) continue;
        final p = a.address.split('.');
        nets.add('${p[0]}.${p[1]}.${p[2]}');
        log.debug('discover', 'network', data: {'interface': ni.name, 'address': a.address});
      }
    }
  }
  if (nets.isEmpty) {
    log.warn('discover', 'No network found on this device', hint: 'Turn on Wi-Fi, or pass subnet: "192.168.1".');
    return [];
  }
  final targets = [for (final n in nets) for (var i = 1; i < 255; i++) for (final p in ports) ('$n.$i', p)];
  final found = <FoundPrinter>[];
  var next = 0;
  Future<void> worker() async {
    while (next < targets.length) {
      final (h, p) = targets[next++];
      final sw = Stopwatch()..start();
      try {
        final s = await Socket.connect(h, p, timeout: timeout);
        s.destroy();
        found.add(FoundPrinter(h, p, sw.elapsedMilliseconds));
        log.info('discover', 'found', data: {'host': h, 'port': p});
      } catch (_) {}
    }
  }

  await Future.wait([for (var i = 0; i < parallel; i++) worker()]);
  found.sort((a, b) => int.parse(a.host.split('.').last).compareTo(int.parse(b.host.split('.').last)));
  log.info('discover', 'done', data: {'scanned': targets.length, 'found': found.length});
  return found;
}
