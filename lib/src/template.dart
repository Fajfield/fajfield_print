import 'dart:convert';

/// Paper sizes in printer dots at 203 dpi (8 dots per mm). The printable width is a little smaller than the roll.
class Paper {
  const Paper(this.name, this.widthDots, {this.dpi = 203});
  final String name;
  final int widthDots;
  final int dpi;

  static const mm58 = Paper('58mm', 384);
  static const mm80 = Paper('80mm', 576);
  static const mm104 = Paper('104mm / 4 inch', 832);
  static const mm110 = Paper('110mm', 832);
  static const mm112 = Paper('112mm', 832);

  /// Any width: give the paper width in mm and the printer's dpi.
  factory Paper.mm(double mm, {int dpi = 203}) => Paper('${mm}mm', (mm * dpi / 25.4).round(), dpi: dpi);

  /// Exact printable width in dots, from the printer's spec sheet.
  factory Paper.dots(int dots, {int dpi = 203}) => Paper('$dots dots', dots, dpi: dpi);

  double get widthMm => widthDots * 25.4 / dpi;
  @override
  String toString() => '$name ($widthDots dots)';
}

/// A label or receipt layout. It is the same JSON the Fajfield designer saves, so you can
/// design in the browser, download the template, and print it from your app.
///
/// Positions and sizes are in printer dots. [height] 0 means a roll (receipt): the page is as long as its content.
class PrintTemplate {
  PrintTemplate({required this.width, this.height = 0, this.dpi = 203, this.copies = 1, List<Map<String, dynamic>>? elements})
      : elements = elements ?? [];

  /// An empty receipt for [paper] that grows with its content.
  factory PrintTemplate.receipt(Paper paper) => PrintTemplate(width: paper.widthDots, dpi: paper.dpi);

  /// An empty fixed-size label, given in mm.
  factory PrintTemplate.label({required double widthMm, required double heightMm, int dpi = 203}) =>
      PrintTemplate(width: (widthMm * dpi / 25.4).round(), height: (heightMm * dpi / 25.4).round(), dpi: dpi);

  /// Reads a template from the designer's JSON. Accepts the label itself (`{w, h, dpi, els}`)
  /// or a saved design (`{name, label: {...}}`).
  factory PrintTemplate.fromJson(Map<String, dynamic> json) {
    final j = json['label'] is Map ? (json['label'] as Map).cast<String, dynamic>() : json;
    final els = (j['els'] ?? j['elements'] ?? const []) as List;
    final w = j['w'] ?? j['width'];
    if (w is! num) throw FormatException('Template has no width: expected "w" (dots) in the JSON');
    return PrintTemplate(
      width: w.toInt(),
      height: ((j['h'] ?? j['height'] ?? 0) as num).toInt(),
      dpi: ((j['dpi'] ?? 203) as num).toInt(),
      copies: ((j['copies'] ?? 1) as num).toInt(),
      elements: [for (final e in els) Map<String, dynamic>.from(e as Map)],
    );
  }

  factory PrintTemplate.fromJsonString(String s) => PrintTemplate.fromJson(jsonDecode(s) as Map<String, dynamic>);

  int width;
  int height;
  int dpi;
  int copies;
  final List<Map<String, dynamic>> elements;

  bool get isRoll => height <= 0;
  int mm(double v) => (v * dpi / 25.4).round();

  Map<String, dynamic> toJson() => {'w': width, 'h': height, 'dpi': dpi, 'copies': copies, 'els': elements};
  String toJsonString() => jsonEncode(toJson());

  // ---- Builder: make a template in code. Every value can contain {{field}} placeholders.

  /// Text. [align] needs [width]: 'L', 'C' or 'R'. [maxLines] > 1 wraps long text.
  PrintTemplate text(String text, {required int x, required int y, int size = 24, bool bold = false, int? width, String align = 'L', int maxLines = 1, int rotate = 0, bool reverse = false, String? font}) {
    elements.add({
      'kind': 'text', 'x': x, 'y': y, 'h': size, 'text': text, 'rot': rotate, 'anchor': 'top', 'bold': bold, 'reverse': reverse,
      if (font != null) 'font': font,
      if (width != null) 'block': {'width': width, 'lines': maxLines, 'align': align, 'gap': 0},
    });
    return this;
  }

  /// Text across the whole width, centred: handy for shop names and footers on receipts.
  PrintTemplate centered(String text, {required int y, int size = 24, bool bold = false}) =>
      this.text(text, x: 0, y: y, size: size, bold: bold, width: width, align: 'C', maxLines: 3);

  PrintTemplate line({required int y, int? x, int? x2, int thickness = 2}) {
    elements.add({'kind': 'line', 'x': x ?? 0, 'y': y, 'x2': x2 ?? width, 'y2': y, 't': thickness});
    return this;
  }

  PrintTemplate box({required int x, required int y, required int w, required int h, int thickness = 2, int round = 0}) {
    elements.add({'kind': 'box', 'x': x, 'y': y, 'w': w, 'h': h, 't': thickness, 'round': round});
    return this;
  }

  /// Barcode. [type]: code128, ean13, ean8, upca, code39, i2of5, gs1-128.
  PrintTemplate barcode(String data, {required int x, required int y, String type = 'code128', int height = 80, int module = 2, bool showText = true, int rotate = 0}) {
    elements.add({'kind': 'barcode', 'type': type, 'x': x, 'y': y, 'h': height, 'module': module, 'ratio': 3, 'human': showText, 'rot': rotate, 'data': data, 'anchor': 'top'});
    return this;
  }

  /// QR code; [size] is the dot size of one QR square.
  PrintTemplate qr(String data, {required int x, required int y, int size = 5, String ecc = 'M'}) {
    elements.add({'kind': 'qr', 'x': x, 'y': y, 'mag': size, 'ecc': ecc, 'data': data, 'rot': 0});
    return this;
  }

  /// A table that repeats one row per item in `data[rows]` (a list of maps). Everything below it moves down
  /// as it grows. Columns: `{'title': 'Item', 'field': 'name', 'width': 300, 'align': 'L', 'wrap': true}`;
  /// a column without width shares the space left. Use 'text' instead of 'field' to combine fields: `'{{qty}} x {{rate}}'`.
  PrintTemplate table({required String rows, required List<Map<String, dynamic>> columns, required int y, int x = 0, int? w, int size = 22, bool header = true, bool lines = true, int rowGap = 6}) {
    elements.add({'kind': 'table', 'x': x, 'y': y, 'w': w ?? width - x, 'rows': rows, 'columns': columns, 'h': size, 'header': header, 'lines': lines, 'rowGap': rowGap});
    return this;
  }
}
