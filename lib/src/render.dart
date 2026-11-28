import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:barcode/barcode.dart';

import 'bitmap.dart';
import 'log.dart';
import 'png.dart';
import 'template.dart';
import 'text.dart';

/// What came out of drawing a template: the picture, what might be wrong with it, and where each element landed.
class RenderResult {
  RenderResult(this.bitmap, this.warnings, this.boxes, this.took);
  final MonoBitmap bitmap;

  /// Plain-language problems found while drawing (missing data, things off the paper, text cut, ...).
  final List<String> warnings;
  final List<DebugBox> boxes;
  final Duration took;

  /// PNG of exactly what will print. With [debug], every element is outlined in red.
  Uint8List preview({bool debug = false}) => encodePng(bitmap, boxes: debug ? boxes : const []);
}

class _Placed {
  _Placed(this.index, this.kind, this.bm, this.x, this.y, {this.reverse = false}) : oy = y;
  final int index;
  final int oy; // designed position, before tables above it grew
  final String kind;
  final MonoBitmap bm;
  int x, y;
  final bool reverse;
}

/// Draws templates into printer-ready 1-bit pictures.
class TemplateRenderer {
  TemplateRenderer({TextRenderer? text, PrintLogger? logger, this.bottomMargin = 24})
      : text = text ?? const BuiltinTextRenderer(),
        log = logger ?? PrintLogger();

  final TextRenderer text;
  final PrintLogger log;

  /// White space added under the content of a roll (receipt) before feeding/cutting.
  final int bottomMargin;

  Future<RenderResult> render(PrintTemplate t, [Map<String, dynamic> data = const {}]) async {
    final sw = Stopwatch()..start();
    final warnings = <String>[];
    void warn(String m, [String? hint]) {
      if (warnings.contains(m)) return;
      warnings.add(m);
      log.warn('template', m, hint: hint);
    }

    if (t.width <= 0) throw PrintException(PrintErrorCode.templateInvalid, 'Template width is ${t.width} dots', hint: 'Set width, e.g. Paper.mm80.widthDots (576).');
    log.debug('render', 'start', data: {'width': t.width, 'height': t.isRoll ? 'roll' : t.height, 'elements': t.elements.length, 'dpi': t.dpi});

    String fill(String s, Map<String, dynamic> d) => fillFields(s, d, (k) => warn('No value for {{$k}}', 'Add "$k" to the data you pass to print(), or remove it from the template.'));

    // 1. Draw every element into its own small picture, at its designed position.
    final placed = <_Placed>[];
    final grow = <({int trigger, int delta})>[]; // tables that grew: everything at or below `trigger` moves down by `delta`
    for (var i = 0; i < t.elements.length; i++) {
      final e = t.elements[i];
      final kind = '${e['kind']}';
      try {
        final p = await _element(i, kind, e, t, data, fill, warn, grow);
        if (p != null) placed.addAll(p);
      } on PrintException catch (ex) {
        if (ex.code == PrintErrorCode.barcodeInvalid) {
          warn('Element #$i ($kind): ${ex.message}', ex.hint);
          continue;
        }
        rethrow;
      } catch (ex) {
        warn('Element #$i ($kind) could not be drawn: $ex', 'Check this element in the template JSON.');
      }
    }

    // 2. Move things down below tables that grew.
    for (final g in grow) {
      for (final p in placed) {
        if (p.oy >= g.trigger) p.y += g.delta;
      }
    }

    // 3. Page height: fixed for labels, content height for rolls.
    var height = t.height;
    final bottom = placed.fold<int>(0, (m, p) => math.max(m, p.y + p.bm.height));
    if (t.isRoll) {
      height = bottom + bottomMargin;
    } else if (bottom > t.height) {
      warn('Content runs ${bottom - t.height} dots past the bottom of the ${t.height}-dot label and will be cut', 'Make the label taller, use smaller text, or limit the rows.');
    }

    final page = MonoBitmap(t.width, math.max(1, height));
    final boxes = <DebugBox>[];
    for (final p in placed) {
      if (p.x + p.bm.width > t.width || p.x < 0) {
        warn('Element #${p.index} (${p.kind}) goes off the side of the paper (x ${p.x} to ${p.x + p.bm.width}, paper is ${t.width} dots)', 'Move it left, make it narrower, or use wider paper.');
      }
      page.blit(p.bm, p.x, p.y, reverse: p.reverse);
      boxes.add(DebugBox(p.index, p.kind, p.x, p.y, p.bm.width, p.bm.height));
    }
    sw.stop();
    log.info('render', 'done', data: {'size': '${page.width}x${page.height}', 'ms': sw.elapsedMilliseconds, 'warnings': warnings.length});
    return RenderResult(page, warnings, boxes, sw.elapsed);
  }

  Future<List<_Placed>?> _element(int i, String kind, Map<String, dynamic> e, PrintTemplate t, Map<String, dynamic> data,
      String Function(String, Map<String, dynamic>) fill, void Function(String, [String?]) warn, List<({int trigger, int delta})> grow) async {
    int n(String k, [num d = 0]) => ((e[k] ?? d) as num).round();
    final x = n('x'), y = n('y');
    switch (kind) {
      case 'text':
        final bm = await _textBlock(fill('${e['text'] ?? ''}', data), e, warn, i);
        final h = n('h', 24), rot = n('rot');
        final r = bm.rotated(rot);
        var px = x, py = y;
        final anchor = e['anchor'] ?? 'top';
        if (anchor == 'base') py = y - (h * 0.8).round();
        if (anchor == 'pivot') {
          if (rot == 90) px = x - bm.height;
          if (rot == 180) (px, py) = (x - bm.width, y - bm.height);
          if (rot == 270) py = y - bm.width;
        }
        return [_Placed(i, kind, r, px, py, reverse: e['reverse'] == true)];
      case 'box':
        final w = n('w'), h = n('h');
        if (w <= 0 || h <= 0) return null;
        final bm = MonoBitmap(w, h)..box(0, 0, w, h, math.max(1, n('t', 2)), round: n('round'));
        if (e['white'] == true) return [_Placed(i, kind, bm, x, y, reverse: true)];
        return [_Placed(i, kind, bm, x, y, reverse: e['reverse'] == true)];
      case 'ellipse':
        final w = n('w'), h = n('h');
        if (w <= 0 || h <= 0) return null;
        return [_Placed(i, kind, MonoBitmap(w, h)..ellipse(0, 0, w, h, n('t', 2)), x, y)];
      case 'line':
        final x2 = n('x2', x), y2 = n('y2', y), th = math.max(1, n('t', 2));
        final ox = math.min(x, x2), oy = math.min(y, y2);
        // horizontal and vertical lines run from x to x2 (or y to y2) exclusive, like a ruler; thickness goes right/down
        final bw = y == y2 ? math.max(1, (x2 - x).abs()) : (x2 - x).abs() + th;
        final bh = x == x2 ? math.max(1, (y2 - y).abs()) : (y2 - y).abs() + th;
        final bm = MonoBitmap(y == y2 ? bw : math.max(bw, th), x == x2 ? bh : math.max(bh, th));
        if (y == y2) {
          bm.fillRect(0, 0, bw, th);
        } else if (x == x2) {
          bm.fillRect(0, 0, th, bh);
        } else {
          bm.line(x - ox, y - oy, x2 - ox, y2 - oy, th);
        }
        return [_Placed(i, kind, bm, ox, oy)];
      case 'invert':
        final w = n('w'), h = n('h');
        if (w <= 0 || h <= 0) return null;
        return [_Placed(i, kind, MonoBitmap(w, h)..fillRect(0, 0, w, h), x, y, reverse: true)];
      case 'barcode':
        final bm = await _barcode(e, fill('${e['data'] ?? ''}', data));
        var py = y;
        if (e['anchor'] == 'base') py = y - n('h', 80);
        return [_Placed(i, kind, bm.rotated(n('rot')), x, py)];
      case 'qr':
      case 'datamatrix':
        final d = fill('${e['data'] ?? ''}', data);
        if (d.isEmpty) throw PrintException(PrintErrorCode.barcodeInvalid, 'QR/Data Matrix has no data', hint: 'Give it text or a {{field}} that has a value.');
        final bc = kind == 'qr' ? Barcode.qrCode(errorCorrectLevel: _ecc('${e['ecc'] ?? 'M'}')) : Barcode.dataMatrix();
        return [_Placed(i, kind, _matrix(bc, d, math.max(1, n(kind == 'qr' ? 'mag' : 'module', 4))).rotated(n('rot')), x, y)];
      case 'image':
        final w = n('w'), h = n('h'), rb = n('rowBytes', (w + 7) >> 3);
        final bits = _bytes(e['bits']);
        if (bits == null || bits.length < rb * h) {
          warn('Image #$i has no picture data or too little of it', 'Re-add the picture in the designer and download the template again.');
          return null;
        }
        return [_Placed(i, kind, MonoBitmap.fromBits(w, h, rb, bits), x, y)];
      case 'table':
        return _table(i, e, t, data, fill, warn, grow);
      default:
        warn('Element #$i has an unknown kind "$kind" and was skipped', 'Supported: text, box, ellipse, line, barcode, qr, datamatrix, image, invert, table.');
        return null;
    }
  }

  /// Text, wrapped into a block when the element has one.
  Future<MonoBitmap> _textBlock(String s, Map<String, dynamic> e, void Function(String, [String?]) warn, int i) async {
    final style = TextStyleSpec(height: ((e['h'] ?? 24) as num).round(), bold: e['bold'] == true, font: e['font'] as String?);
    final block = e['block'] is Map ? (e['block'] as Map).cast<String, dynamic>() : null;
    if (block == null) {
      final parts = s.split('\n');
      if (parts.length == 1) return text.draw(s, style);
      return _stack([for (final p in parts) await text.draw(p, style)], null, 'L', 0);
    }
    final bw = ((block['width'] ?? 0) as num).round();
    final maxLines = math.max(1, ((block['lines'] ?? 1) as num).round());
    final lines = await wrapText(s, bw.toDouble(), style, text, maxLines);
    if (lines.cut) warn('Text in element #$i does not fit in $maxLines line(s) and was shortened', 'Allow more lines, widen the block or use smaller text.');
    return _stack([for (final l in lines.lines) await text.draw(l, style)], bw, '${block['align'] ?? 'L'}', ((block['gap'] ?? 0) as num).round());
  }

  MonoBitmap _stack(List<MonoBitmap> rows, int? width, String align, int gap) {
    final w = width ?? rows.fold<int>(1, (m, r) => math.max(m, r.width));
    final int h = rows.fold<int>(0, (s, r) => s + r.height) + gap * (rows.length > 1 ? rows.length - 1 : 0);
    final out = MonoBitmap(w < 1 ? 1 : w, h < 1 ? 1 : h);
    var y = 0;
    for (final r in rows) {
      final x = align == 'C' ? (w - r.width) ~/ 2 : (align == 'R' ? w - r.width : 0);
      out.blit(r, x, y);
      y += r.height + gap;
    }
    return out;
  }

  Future<MonoBitmap> _barcode(Map<String, dynamic> e, String d) async {
    final type = '${e['type'] ?? 'code128'}';
    final bc = switch (type) {
      'ean13' => Barcode.ean13(),
      'ean8' => Barcode.ean8(),
      'upca' => Barcode.upcA(),
      'code39' => Barcode.code39(),
      'i2of5' => Barcode.itf(),
      'gs1-128' => Barcode.gs128(),
      _ => Barcode.code128(),
    };
    if (d.isEmpty) throw PrintException(PrintErrorCode.barcodeInvalid, 'Barcode has no data', hint: 'Give it a value or a {{field}} that has one.');
    final module = math.max(1, ((e['module'] ?? 2) as num).round());
    final h = math.max(8, ((e['h'] ?? 80) as num).round());
    List<BarcodeBar> bars(double w) {
      try {
        return bc.make(d, width: w, height: h.toDouble(), drawText: false).whereType<BarcodeBar>().where((b) => b.black).toList();
      } on BarcodeException catch (ex) {
        throw PrintException(PrintErrorCode.barcodeInvalid, '$type barcode cannot hold "$d": ${ex.message}', hint: _barcodeHint(type), cause: ex);
      }
    }

    // Find how many modules wide the code is, then draw it at exactly `module` dots per module so scanners read it.
    final probe = bars(10000);
    if (probe.isEmpty) throw PrintException(PrintErrorCode.barcodeInvalid, '$type barcode for "$d" came out empty', hint: _barcodeHint(type));
    final minW = probe.map((b) => b.width).reduce(math.min);
    final modules = (10000 / minW).round();
    final bw = modules * module;
    final human = e['human'] == true;
    final th = human ? (module * 9).clamp(16, 40).toInt() : 0;
    final textBm = human ? await text.draw(d, TextStyleSpec(height: th)) : null;
    final out = MonoBitmap(math.max(bw, textBm?.width ?? 0), h + (human ? th + 4 : 0));
    final ox = (out.width - bw) ~/ 2;
    for (final b in bars(bw.toDouble())) {
      out.fillRect(ox + b.left.round(), b.top.round(), math.max(1, b.width.round()), b.height.round());
    }
    if (textBm != null) out.blit(textBm, (out.width - textBm.width) ~/ 2, h + 4);
    return out;
  }

  MonoBitmap _matrix(Barcode bc, String d, int module) {
    List<BarcodeBar> bars(double s) {
      try {
        return bc.make(d, width: s, height: s, drawText: false).whereType<BarcodeBar>().where((b) => b.black).toList();
      } on BarcodeException catch (ex) {
        throw PrintException(PrintErrorCode.barcodeInvalid, 'Cannot make a 2D code from this data: ${ex.message}', hint: 'Shorten the text or lower the error correction.', cause: ex);
      }
    }

    final probe = bars(10000);
    final minS = probe.map((b) => math.min(b.width, b.height)).reduce(math.min);
    final size = (10000 / minS).round() * module;
    final out = MonoBitmap(size, size);
    for (final b in bars(size.toDouble())) {
      out.fillRect(b.left.round(), b.top.round(), math.max(1, b.width.round()), math.max(1, b.height.round()));
    }
    return out;
  }

  Future<List<_Placed>> _table(int i, Map<String, dynamic> e, PrintTemplate t, Map<String, dynamic> data,
      String Function(String, Map<String, dynamic>) fill, void Function(String, [String?]) warn, List<({int trigger, int delta})> grow) async {
    final x = ((e['x'] ?? 0) as num).round(), y = ((e['y'] ?? 0) as num).round();
    final w = ((e['w'] ?? t.width - x) as num).round();
    final size = ((e['h'] ?? 22) as num).round(), gap = ((e['rowGap'] ?? 6) as num).round();
    final header = e['header'] != false, lines = e['lines'] != false;
    final cols = [for (final c in (e['columns'] as List? ?? const [])) (c as Map).cast<String, dynamic>()];
    if (cols.isEmpty) {
      warn('Table #$i has no columns', 'Add columns: [{"title": "Item", "field": "name"}, ...].');
      return [];
    }
    // Column widths: given ones first, the rest share what is left.
    final given = cols.fold<int>(0, (s, c) => s + ((c['width'] as num?)?.round() ?? 0));
    final free = cols.where((c) => c['width'] == null).length;
    final share = free == 0 ? 0 : math.max(0, (w - given) ~/ free);
    final widths = [for (final c in cols) (c['width'] as num?)?.round() ?? share];

    final key = '${e['rows'] ?? 'items'}';
    final raw = lookupField(data, key);
    final items = raw is List ? raw : const [];
    if (raw == null) warn('Table #$i: no list called "$key" in the data', 'Pass data like {"$key": [{"name": "Tea", "qty": 2}, ...]}.');
    if (raw != null && raw is! List) warn('Table #$i: "$key" is not a list', 'It should be a list of maps, one per row.');

    final rowsOut = <MonoBitmap>[];
    Future<MonoBitmap> row(List<String> cells, bool bold) async {
      final style = TextStyleSpec(height: size, bold: bold, font: e['font'] as String?);
      final cellBms = <MonoBitmap>[];
      for (var c = 0; c < cols.length; c++) {
        final cw = math.max(1, widths[c] - (c < cols.length - 1 ? 8 : 0));
        final wrap = cols[c]['wrap'] == true;
        final l = await wrapText(cells[c], cw.toDouble(), style, text, wrap ? 6 : 1);
        if (l.cut && !bold) warn('Table #$i column "${cols[c]['title'] ?? c}": some text is too long and was cut', 'Widen the column, or set "wrap": true on it.');
        cellBms.add(_stack([for (final s in l.lines) await text.draw(s, style)], cw, '${cols[c]['align'] ?? 'L'}', 2));
      }
      final rh = cellBms.fold<int>(size, (m, b) => math.max(m, b.height)) + gap;
      final out = MonoBitmap(w, rh);
      var cx = 0;
      for (var c = 0; c < cols.length; c++) {
        out.blit(cellBms[c], cx, gap ~/ 2);
        cx += widths[c];
      }
      return out;
    }

    if (header) rowsOut.add(await row([for (final c in cols) fill('${c['title'] ?? ''}', data)], true));
    for (final it in items) {
      final rowData = {...data, if (it is Map) ...it.cast<String, dynamic>()};
      rowsOut.add(await row([for (final c in cols) c['text'] != null ? fill('${c['text']}', rowData) : _fmt(lookupField(rowData, '${c['field'] ?? ''}'))], false));
    }
    final lineT = lines ? 2 : 0;
    final total = rowsOut.fold<int>(0, (s, r) => s + r.height) + (header && lines ? lineT + 2 : 0);
    final bm = MonoBitmap(w, math.max(1, total));
    var cy = 0;
    for (var r = 0; r < rowsOut.length; r++) {
      bm.blit(rowsOut[r], 0, cy);
      cy += rowsOut[r].height;
      if (r == 0 && header && lines) {
        bm.fillRect(0, cy, w, lineT);
        cy += lineT + 2;
      }
    }
    // The designed table is the header plus one row; anything more pushes the rest of the page down.
    final designed = (header ? size + gap + lineT + 2 : 0) + size + gap;
    final delta = total - designed;
    if (delta != 0) grow.add((trigger: y + 1, delta: delta));
    log.debug('render', 'table #$i', data: {'rows': items.length, 'height': total, 'grew': delta});
    return [_Placed(i, 'table', bm, x, y)];
  }
}

/// Replaces {{field}} with values from [data]; dotted names reach into nested maps (`{{customer.name}}`).
String fillFields(String s, Map<String, dynamic> data, [void Function(String key)? missing]) {
  if (!s.contains('{{')) return s;
  return s.replaceAllMapped(RegExp(r'\{\{\s*([\w.\-]+)\s*\}\}'), (m) {
    final v = lookupField(data, m[1]!);
    if (v == null) {
      missing?.call(m[1]!);
      return '';
    }
    return _fmt(v);
  });
}

Object? lookupField(Map<String, dynamic> data, String key) {
  if (data.containsKey(key)) return data[key];
  Object? cur = data;
  for (final part in key.split('.')) {
    if (cur is Map) {
      cur = cur[part];
    } else if (cur is List) {
      final idx = int.tryParse(part);
      cur = idx != null && idx >= 0 && idx < cur.length ? cur[idx] : null;
    } else {
      return null;
    }
  }
  return cur;
}

String _fmt(Object? v) => v == null ? '' : (v is double && v == v.roundToDouble() ? v.toInt().toString() : '$v');

/// Splits [s] into lines no wider than [width] dots, at most [maxLines]; [cut] says whether text was dropped.
Future<({List<String> lines, bool cut})> wrapText(String s, double width, TextStyleSpec style, TextRenderer r, int maxLines) async {
  final out = <String>[];
  var cut = false;
  for (final para in s.split('\n')) {
    var line = '';
    for (final word in para.split(' ')) {
      final tryLine = line.isEmpty ? word : '$line $word';
      if (await r.measure(tryLine, style) <= width) {
        line = tryLine;
        continue;
      }
      if (line.isNotEmpty) out.add(line);
      line = word;
      // a single word wider than the line: break it by characters
      while (await r.measure(line, style) > width && line.length > 1) {
        var k = line.length - 1;
        while (k > 1 && await r.measure(line.substring(0, k), style) > width) {
          k--;
        }
        out.add(line.substring(0, k));
        line = line.substring(k);
      }
    }
    out.add(line);
  }
  if (out.length > maxLines) {
    cut = true;
    out.removeRange(maxLines, out.length);
    if (maxLines == 1) {
      // keep as much of the single line as fits
      var l = s.replaceAll('\n', ' ');
      while (l.isNotEmpty && await r.measure(l, style) > width) {
        l = l.substring(0, l.length - 1);
      }
      out[0] = l;
    }
  }
  return (lines: out, cut: cut);
}

BarcodeQRCorrectionLevel _ecc(String e) => switch (e.toUpperCase()) {
      'L' => BarcodeQRCorrectionLevel.low,
      'Q' => BarcodeQRCorrectionLevel.quartile,
      'H' => BarcodeQRCorrectionLevel.high,
      _ => BarcodeQRCorrectionLevel.medium,
    };

String _barcodeHint(String type) => switch (type) {
      'ean13' => 'EAN-13 needs 12 digits (the check digit is added) or 13 digits with a correct check digit.',
      'ean8' => 'EAN-8 needs 7 digits, or 8 with a correct check digit.',
      'upca' => 'UPC-A needs 11 digits, or 12 with a correct check digit.',
      'i2of5' => 'Interleaved 2 of 5 takes digits only, an even number of them.',
      'code39' => 'Code 39 takes A–Z, 0–9 and - . \$ / + % and space.',
      _ => 'Code 128 takes any plain (ASCII) text. Check for unusual characters.',
    };

Uint8List? _bytes(Object? v) {
  if (v == null) return null;
  if (v is Uint8List) return v;
  if (v is List) return Uint8List.fromList(v.cast<int>());
  if (v is Map && v[r'$b'] is String) return base64Decode(v[r'$b'] as String);
  if (v is String) return base64Decode(v);
  return null;
}
