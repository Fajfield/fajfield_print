import 'dart:convert';
import 'dart:typed_data';

import 'bitmap.dart';

/// The command language a printer understands.
/// escpos: receipt printers (Epson, TVS, Xprinter, most 58/80/110mm). tspl: TSC and many cheap label printers.
/// zpl: Zebra and Zebra-compatible label printers.
enum PrinterLanguage { escpos, tspl, zpl }

/// Options for turning a picture into printer bytes.
class EncodeOptions {
  const EncodeOptions({
    this.copies = 1,
    this.cut = true,
    this.partialCut = true,
    this.feedLines = 4,
    this.openDrawer = false,
    this.bandRows = 128,
    this.gapMm = 2,
    this.density,
    this.speed,
    this.compress = true,
  });

  final int copies;

  /// ESC/POS: cut the paper after printing.
  final bool cut;
  final bool partialCut;

  /// ESC/POS: blank lines fed before the cut, so the print clears the cutter.
  final int feedLines;

  /// ESC/POS: kick the cash drawer.
  final bool openDrawer;

  /// ESC/POS: rows sent per raster command. Lower it (e.g. 24) if a cheap printer prints garbage or stops halfway.
  final int bandRows;

  /// TSPL: gap between labels in mm; 0 for continuous paper.
  final double gapMm;

  /// TSPL 0–15 / ZPL 0–30 darkness. Null keeps the printer's setting.
  final int? density;

  /// Print speed (inches per second). Null keeps the printer's setting.
  final int? speed;

  /// ZPL: compress the picture (ACS run-length), usually 3–10× smaller.
  final bool compress;
}

/// Turns a 1-bit picture into the bytes a printer needs. Everything is sent as a picture,
/// so it prints the same on every brand and any script (Malayalam, Arabic, ...) works.
Uint8List encode(MonoBitmap bm, PrinterLanguage lang, {int dpi = 203, EncodeOptions options = const EncodeOptions()}) => switch (lang) {
      PrinterLanguage.escpos => encodeEscPos(bm, options),
      PrinterLanguage.tspl => encodeTspl(bm, dpi, options),
      PrinterLanguage.zpl => encodeZpl(bm, options),
    };

/// ESC/POS raster (GS v 0), sent in bands so small printer buffers keep up.
Uint8List encodeEscPos(MonoBitmap bm, [EncodeOptions o = const EncodeOptions()]) {
  final b = BytesBuilder();
  for (var c = 0; c < o.copies; c++) {
    b.add(const [0x1b, 0x40]); // ESC @ reset
    final band = o.bandRows.clamp(1, 2047);
    for (var y = 0; y < bm.height; y += band) {
      final rows = (bm.height - y) < band ? bm.height - y : band;
      b.add([0x1d, 0x76, 0x30, 0x00, bm.rowBytes & 0xff, bm.rowBytes >> 8, rows & 0xff, rows >> 8]);
      b.add(Uint8List.sublistView(bm.data, y * bm.rowBytes, (y + rows) * bm.rowBytes));
    }
    if (o.feedLines > 0) b.add([0x1b, 0x64, o.feedLines.clamp(0, 255)]); // ESC d n
    if (o.cut) b.add([0x1d, 0x56, o.partialCut ? 0x42 : 0x41, 0x00]); // GS V m n
  }
  if (o.openDrawer) b.add(const [0x1b, 0x70, 0x00, 0x19, 0xfa]); // ESC p 0
  return b.toBytes();
}

/// TSPL: one BITMAP command for the whole label. In TSPL a 0 bit prints, so the picture is inverted.
Uint8List encodeTspl(MonoBitmap bm, int dpi, [EncodeOptions o = const EncodeOptions()]) {
  String mm(int dots) => (dots * 25.4 / dpi).toStringAsFixed(1);
  final b = BytesBuilder();
  final head = StringBuffer()
    ..write('SIZE ${mm(bm.width)} mm,${mm(bm.height)} mm\r\n')
    ..write('GAP ${o.gapMm} mm,0 mm\r\n')
    ..write('DIRECTION 0\r\n');
  if (o.density != null) head.write('DENSITY ${o.density!.clamp(0, 15)}\r\n');
  if (o.speed != null) head.write('SPEED ${o.speed}\r\n');
  head
    ..write('CLS\r\n')
    ..write('BITMAP 0,0,${bm.rowBytes},${bm.height},0,');
  b.add(latin1.encode(head.toString()));
  final inv = Uint8List(bm.data.length);
  for (var i = 0; i < inv.length; i++) {
    inv[i] = ~bm.data[i] & 0xff;
  }
  // padding bits past the right edge must stay white (1 in TSPL)
  final pad = bm.rowBytes * 8 - bm.width;
  if (pad > 0) {
    final mask = (1 << pad) - 1;
    for (var y = 0; y < bm.height; y++) {
      inv[y * bm.rowBytes + bm.rowBytes - 1] |= mask;
    }
  }
  b.add(inv);
  b.add(latin1.encode('\r\nPRINT ${o.copies},1\r\n'));
  return b.toBytes();
}

/// ZPL: one ^GF graphic field, optionally ACS-compressed.
Uint8List encodeZpl(MonoBitmap bm, [EncodeOptions o = const EncodeOptions()]) {
  final total = bm.rowBytes * bm.height;
  final data = o.compress ? zplAcs(bm) : _hex(bm.data);
  final s = StringBuffer('^XA^PW${bm.width}^LL${bm.height}^LH0,0');
  if (o.density != null) s.write('~SD${o.density!.clamp(0, 30).toString().padLeft(2, '0')}');
  if (o.speed != null) s.write('^PR${o.speed}');
  s.write('^FO0,0^GFA,$total,$total,${bm.rowBytes},$data^FS^PQ${o.copies}^XZ');
  return Uint8List.fromList(latin1.encode(s.toString()));
}

String _hex(List<int> bytes) {
  const h = '0123456789ABCDEF';
  final b = StringBuffer();
  for (final x in bytes) {
    b
      ..write(h[x >> 4])
      ..write(h[x & 15]);
  }
  return b.toString();
}

/// ZPL "ACS" compression: ':' repeats the previous row, ',' fills the rest of a row with 0,
/// '!' fills it with 1, and G–Y / g–z before a hex digit repeat it.
String zplAcs(MonoBitmap bm) {
  final out = StringBuffer();
  String? prev;
  for (var y = 0; y < bm.height; y++) {
    final row = _hex(Uint8List.sublistView(bm.data, y * bm.rowBytes, (y + 1) * bm.rowBytes));
    if (row == prev) {
      out.write(':');
      continue;
    }
    prev = row;
    var body = row, tail = '';
    final z = RegExp(r'0+$').firstMatch(row);
    final f = RegExp(r'F+$').firstMatch(row);
    if (z != null && z.end - z.start > 1) {
      body = row.substring(0, z.start);
      tail = ',';
    } else if (f != null && f.end - f.start > 1) {
      body = row.substring(0, f.start);
      tail = '!';
    }
    var i = 0;
    while (i < body.length) {
      var j = i;
      while (j < body.length && body[j] == body[i]) {
        j++;
      }
      for (var run = j - i; run > 0; run -= 419) {
        out.write(_count(run > 419 ? 419 : run));
        out.write(body[i]);
      }
      i = j;
    }
    out.write(tail);
  }
  return out.toString();
}

String _count(int n) {
  if (n <= 1) return '';
  final b = StringBuffer();
  final hi = n ~/ 20, lo = n % 20;
  if (hi > 0) b.write(String.fromCharCode(0x66 + hi)); // g = 20 … z = 400
  if (lo > 0) b.write(String.fromCharCode(0x46 + lo)); // G = 1 … Y = 19
  return b.toString();
}
