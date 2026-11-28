// On the web there are no raw sockets or files, so these exist only to give a clear error.
import 'dart:typed_data';

import 'log.dart';
import 'transport.dart';

PrintException _web(String what) => PrintException(PrintErrorCode.unsupported, '$what is not available in a web browser',
    hint: 'In the browser, use CallbackTransport with WebUSB or Web Bluetooth, or send the bytes to your server.');

class NetworkTransport extends PrinterTransport {
  NetworkTransport(this.host, {this.port = 9100, this.timeout = const Duration(seconds: 5), this.retries = 1, this.chunkSize = 4096});
  final String host;
  final int port;
  final Duration timeout;
  final int retries;
  final int chunkSize;
  @override
  String get name => 'network $host:$port';
  @override
  Future<void> send(Uint8List bytes, PrintLogger log) async => throw _web('Network printing');
}

class FileTransport extends PrinterTransport {
  FileTransport(this.path, {this.append = false});
  final String path;
  final bool append;
  @override
  String get name => 'file $path';
  @override
  Future<void> send(Uint8List bytes, PrintLogger log) async => throw _web('Writing files');
}

class FoundPrinter {
  const FoundPrinter(this.host, this.port, this.ms);
  final String host;
  final int port;
  final int ms;
}

Future<List<FoundPrinter>> discoverPrinters({String? subnet, List<int> ports = const [9100], Duration timeout = const Duration(milliseconds: 400), int parallel = 48, PrintLogger? logger}) async =>
    throw _web('Printer discovery');
