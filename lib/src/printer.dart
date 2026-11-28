import 'dart:typed_data';

import 'bitmap.dart';
import 'encoders.dart';
import 'log.dart';
import 'render.dart';
import 'template.dart';
import 'text.dart';
import 'transport.dart';
import 'transport_io.dart' if (dart.library.js_interop) 'transport_web.dart';

enum PaperAlign { left, center, right }

/// Everything about one print, so nothing is a mystery: what was drawn, what was sent, how long it took, what went wrong.
class PrintJobResult {
  PrintJobResult({required this.render, required this.bytes, required this.language, required this.transport, required this.log, required this.renderMs, required this.encodeMs, required this.sendMs});
  final RenderResult render;
  final Uint8List bytes;
  final PrinterLanguage language;
  final String transport;
  final List<LogEntry> log;
  final int renderMs, encodeMs, sendMs;

  List<String> get warnings => render.warnings;
  bool get hasWarnings => warnings.isNotEmpty;

  /// PNG of exactly what was printed; [debug] outlines each element in red.
  Uint8List preview({bool debug = false}) => render.preview(debug: debug);

  /// The first bytes sent, as hex, for checking the command stream.
  String hex({int max = 256}) => hexDump(bytes, max: max);

  /// A short plain-text report to show in a debug screen or attach to a bug report.
  String report() {
    final b = StringBuffer()
      ..writeln('Fajfield print report')
      ..writeln('  printer:   $transport (${language.name})')
      ..writeln('  page:      ${render.bitmap.width} x ${render.bitmap.height} dots')
      ..writeln('  bytes:     ${bytes.length}')
      ..writeln('  time:      render ${renderMs} ms, encode ${encodeMs} ms, send ${sendMs} ms');
    if (warnings.isEmpty) {
      b.writeln('  warnings:  none');
    } else {
      b.writeln('  warnings:');
      for (final w in warnings) {
        b.writeln('    - $w');
      }
    }
    b.writeln('  log:');
    for (final e in log) {
      b.writeln('    $e'.replaceAll('\n', '\n    '));
    }
    return b.toString();
  }
}

/// What the printer says about itself. Fields are null when the printer did not say.
class PrinterStatus {
  PrinterStatus({this.reachable, this.paperOut, this.paperLow, this.coverOpen, this.paused, this.error, this.raw, this.note});
  final bool? reachable, paperOut, paperLow, coverOpen, paused, error;
  final Uint8List? raw;
  final String? note;

  bool get ready => reachable != false && paperOut != true && coverOpen != true && paused != true && error != true;

  @override
  String toString() {
    final p = <String>[
      if (reachable == false) 'cannot be reached',
      if (paperOut == true) 'out of paper',
      if (paperLow == true) 'paper running low',
      if (coverOpen == true) 'cover/head open',
      if (paused == true) 'paused',
      if (error == true) 'reports an error',
    ];
    final s = p.isEmpty ? (raw == null ? 'no status answer' : 'ready') : p.join(', ');
    return note == null ? s : '$s ($note)';
  }
}

/// A printer you can print templates on.
///
/// ```dart
/// final printer = FajPrinter.network('192.168.1.50', paper: Paper.mm80);
/// final job = await printer.print(template, data: {'shop': 'Fresh Mart', 'items': [...]});
/// print(job.report());
/// ```
class FajPrinter {
  FajPrinter(this.transport, {this.language = PrinterLanguage.escpos, this.paper, this.options = const EncodeOptions(), this.align = PaperAlign.left, TextRenderer? text, PrintLogger? logger})
      : log = logger ?? PrintLogger(),
        text = text ?? const BuiltinTextRenderer();

  /// Wi-Fi / LAN printer.
  factory FajPrinter.network(String host, {int port = 9100, PrinterLanguage language = PrinterLanguage.escpos, Paper? paper, EncodeOptions options = const EncodeOptions(), PaperAlign align = PaperAlign.left, TextRenderer? text, PrintLogger? logger, Duration timeout = const Duration(seconds: 5)}) =>
      FajPrinter(NetworkTransport(host, port: port, timeout: timeout), language: language, paper: paper, options: options, align: align, text: text, logger: logger);

  /// Bluetooth, USB or anything else: give a function that writes bytes with your plugin.
  factory FajPrinter.custom(Future<void> Function(Uint8List bytes) send, {String name = 'custom', Future<Uint8List?> Function(Uint8List bytes)? query, int? chunkSize, Duration chunkDelay = Duration.zero, PrinterLanguage language = PrinterLanguage.escpos, Paper? paper, EncodeOptions options = const EncodeOptions(), PaperAlign align = PaperAlign.left, TextRenderer? text, PrintLogger? logger}) =>
      FajPrinter(CallbackTransport(send, name: name, query: query, chunkSize: chunkSize, chunkDelay: chunkDelay), language: language, paper: paper, options: options, align: align, text: text, logger: logger);

  /// Writes printer files instead of printing.
  factory FajPrinter.file(String path, {PrinterLanguage language = PrinterLanguage.escpos, Paper? paper, EncodeOptions options = const EncodeOptions(), TextRenderer? text, PrintLogger? logger}) =>
      FajPrinter(FileTransport(path), language: language, paper: paper, options: options, text: text, logger: logger);

  /// Prints nothing; keeps the bytes in [MemoryTransport.jobs]. Use it to test templates without a printer.
  factory FajPrinter.dryRun({PrinterLanguage language = PrinterLanguage.escpos, Paper? paper, TextRenderer? text, PrintLogger? logger}) =>
      FajPrinter(MemoryTransport(), language: language, paper: paper, text: text, logger: logger);

  final PrinterTransport transport;
  final PrinterLanguage language;

  /// Printable width. Pictures narrower than this are placed by [align]; wider ones are refused with a clear error.
  final Paper? paper;
  final EncodeOptions options;
  final PaperAlign align;
  final PrintLogger log;
  final TextRenderer text;

  /// Draws [template] with [data] and returns the picture and warnings, without printing.
  Future<RenderResult> preview(PrintTemplate template, {Map<String, dynamic> data = const {}}) =>
      TemplateRenderer(text: text, logger: log).render(template, data);

  /// The exact bytes [print] would send.
  Future<Uint8List> bytes(PrintTemplate template, {Map<String, dynamic> data = const {}, EncodeOptions? options}) async {
    final r = await preview(template, data: data);
    return encode(_fit(r.bitmap), language, dpi: template.dpi, options: _opts(template, options));
  }

  EncodeOptions _opts(PrintTemplate t, EncodeOptions? o) {
    final base = o ?? options;
    if (t.copies <= 1 || base.copies != 1) return base;
    return EncodeOptions(copies: t.copies, cut: base.cut, partialCut: base.partialCut, feedLines: base.feedLines, openDrawer: base.openDrawer, bandRows: base.bandRows, gapMm: base.gapMm, density: base.density, speed: base.speed, compress: base.compress);
  }

  MonoBitmap _fit(MonoBitmap bm) {
    final p = paper;
    if (p == null || bm.width == p.widthDots) return bm;
    if (bm.width > p.widthDots) {
      throw PrintException(PrintErrorCode.tooWide, 'The template is ${bm.width} dots wide but the paper is ${p.widthDots} dots (${p.name})',
          hint: 'Make the template for this paper (PrintTemplate.receipt(${_paperName(p)})), or set paper to the printer\'s real width. '
              'Print printer.testPage() to see how wide your printer really prints.');
    }
    final out = MonoBitmap(p.widthDots, bm.height);
    final x = switch (align) { PaperAlign.left => 0, PaperAlign.center => (p.widthDots - bm.width) ~/ 2, PaperAlign.right => p.widthDots - bm.width };
    out.blit(bm, x, 0);
    log.debug('encode', 'placed narrower picture on paper', data: {'picture': bm.width, 'paper': p.widthDots, 'align': align.name});
    return out;
  }

  static String _paperName(Paper p) => p.widthDots == 384 ? 'Paper.mm58' : p.widthDots == 576 ? 'Paper.mm80' : p.widthDots == 832 ? 'Paper.mm110' : 'Paper.dots(${p.widthDots})';

  /// Draws, encodes and sends. Throws [PrintException] with a code and a hint when something fails;
  /// warnings that did not stop printing are in the result.
  Future<PrintJobResult> print(PrintTemplate template, {Map<String, dynamic> data = const {}, EncodeOptions? options}) async {
    final start = log.history.length;
    log.info('job', 'print', data: {'to': transport.name, 'language': language.name, if (paper != null) 'paper': paper!.name});
    final sw = Stopwatch()..start();
    final r = await TemplateRenderer(text: text, logger: log).render(template, data);
    final renderMs = sw.elapsedMilliseconds;
    sw.reset();
    final bm = _fit(r.bitmap);
    final out = encode(bm, language, dpi: template.dpi, options: _opts(template, options));
    final encodeMs = sw.elapsedMilliseconds;
    log.debug('encode', 'encoded', data: {'bytes': out.length, 'ms': encodeMs});
    if (log.level == LogLevel.debug) log.debug('encode', 'first bytes:\n${hexDump(out, max: 64)}');
    sw.reset();
    await transport.send(out, log);
    final sendMs = sw.elapsedMilliseconds;
    return PrintJobResult(render: r, bytes: out, language: language, transport: transport.name, log: log.history.sublist(start), renderMs: renderMs, encodeMs: encodeMs, sendMs: sendMs);
  }

  /// Sends bytes you made yourself (e.g. an existing .prn file).
  Future<void> sendRaw(Uint8List bytes) => transport.send(bytes, log);

  /// Asks the printer about paper, cover and errors. Best effort: some printers and transports do not answer.
  Future<PrinterStatus> status() async {
    try {
      switch (language) {
        case PrinterLanguage.escpos:
          final a = await transport.query(Uint8List.fromList(const [0x10, 0x04, 0x02]), log);
          if (a == null) return PrinterStatus(note: 'this connection or printer does not report status');
          final b = await transport.query(Uint8List.fromList(const [0x10, 0x04, 0x04]), log);
          final off = a.last;
          final paper = b?.last ?? 0;
          return PrinterStatus(reachable: true, coverOpen: off & 0x04 != 0, paperOut: off & 0x20 != 0 || paper & 0x60 != 0, paperLow: paper & 0x0c != 0, error: off & 0x40 != 0, raw: Uint8List.fromList([...a, ...?b]));
        case PrinterLanguage.tspl:
          final a = await transport.query(Uint8List.fromList(const [0x1b, 0x21, 0x3f]), log);
          if (a == null) return PrinterStatus(note: 'this connection or printer does not report status');
          final s = a.last;
          return PrinterStatus(reachable: true, coverOpen: s & 0x01 != 0, paperOut: s & 0x04 != 0, paused: s & 0x10 != 0, error: s & 0x82 != 0 || s & 0x08 != 0, raw: a, note: s & 0x08 != 0 ? 'ribbon out' : (s & 0x02 != 0 ? 'paper jam' : null));
        case PrinterLanguage.zpl:
          final a = await transport.query(Uint8List.fromList('~HS'.codeUnits), log);
          if (a == null) return PrinterStatus(note: 'this connection or printer does not report status');
          final lines = String.fromCharCodes(a).replaceAll('\x02', '').replaceAll('\x03', '').split(RegExp(r'[\r\n]+')).where((l) => l.trim().isNotEmpty).toList();
          final l1 = lines.isNotEmpty ? lines[0].split(',') : const <String>[];
          final l2 = lines.length > 1 ? lines[1].split(',') : const <String>[];
          bool f(List<String> l, int i) => l.length > i && l[i].trim() == '1';
          return PrinterStatus(reachable: true, paperOut: f(l1, 1), paused: f(l1, 2), coverOpen: f(l2, 2), error: f(l2, 3), raw: a, note: f(l2, 3) ? 'ribbon out' : null);
      }
    } on PrintException catch (e) {
      log.error('status', e.message, hint: e.hint);
      return PrinterStatus(reachable: false, note: e.message);
    }
  }

  /// A page with a dot ruler across the full width, a barcode and a QR code. The ruler shows exactly
  /// where your printer stops printing, so you know its real width.
  PrintTemplate testPage({int? width}) {
    final w = width ?? paper?.widthDots ?? 576;
    final t = PrintTemplate(width: w)
      ..centered('FAJFIELD TEST PAGE', y: 10, size: 32, bold: true)
      ..centered('$w dots wide · ${language.name} · ${transport.name}', y: 52, size: 20);
    // ruler: a tick every 8 dots (1 mm at 203 dpi), longer every 10 mm, numbers every 10 mm
    for (var x = 0; x < w; x += 8) {
      final big = (x ~/ 8) % 10 == 0;
      t.line(x: x, x2: x, y: 90, thickness: 2);
      t.elements.last['y2'] = 90 + (big ? 30 : 14);
      if (big && x + 30 < w) t.text('${x ~/ 8}', x: x + 3, y: 124, size: 16);
    }
    t
      ..line(y: 150, thickness: 2)
      ..box(x: 0, y: 160, w: w, h: 40, thickness: 3)
      ..centered('If this box is cut off, your paper setting is too wide', y: 170, size: 18)
      ..barcode('FAJFIELD-$w', x: 20, y: 220, height: 70)
      ..qr('https://fajfield.com', x: w - 140, y: 210, size: 4)
      ..text('Time: ${DateTime.now().toString().substring(0, 19)}', x: 20, y: 320, size: 20);
    return t;
  }

  /// Checks the connection, reads the status and (optionally) prints the test page, explaining each step.
  Future<String> diagnose({bool printTest = false}) async {
    final b = StringBuffer('Fajfield printer check: ${transport.name}, ${language.name}${paper == null ? '' : ', ${paper!.name}'}\n');
    try {
      final ok = await transport.check(log);
      b.writeln(ok == null ? '  connection: cannot be checked on this transport (it will be tried when printing)' : '  connection: OK');
    } on PrintException catch (e) {
      b
        ..writeln('  connection: FAILED: ${e.message}')
        ..writeln('    → ${e.hint}');
      return b.toString();
    }
    final s = await status();
    b.writeln('  status:     $s');
    if (!s.ready) b.writeln('    → Fix the printer (paper, cover, pause button) and try again.');
    if (printTest) {
      try {
        final job = await print(testPage());
        b.writeln('  test page:  sent ${job.bytes.length} bytes in ${job.sendMs} ms. Check the ruler to see the real print width.');
      } on PrintException catch (e) {
        b
          ..writeln('  test page:  FAILED: ${e.message}')
          ..writeln('    → ${e.hint}');
      }
    }
    return b.toString();
  }
}
