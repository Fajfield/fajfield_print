import 'dart:convert';
import 'dart:typed_data';

import 'package:fajfield_print/fajfield_print.dart';
import 'package:test/test.dart';

PrintTemplate receipt() => PrintTemplate.receipt(Paper.mm110)
  ..centered('{{shop}}', y: 0, size: 32, bold: true)
  ..line(y: 40)
  ..table(rows: 'items', y: 50, columns: [
    {'title': 'Item', 'field': 'name', 'wrap': true},
    {'title': 'Qty', 'field': 'qty', 'width': 100, 'align': 'R'},
    {'title': 'Amount', 'text': '{{amount}}', 'width': 180, 'align': 'R'},
  ])
  ..line(y: 120)
  ..text('Total {{total}}', x: 0, y: 130, size: 28, bold: true);

void main() {
  final data = {
    'shop': 'Fresh Mart',
    'total': '310.00',
    'items': [
      {'name': 'Tea powder 250g', 'qty': 2, 'amount': '180.00'},
      {'name': 'Coconut oil 1L', 'qty': 1, 'amount': '130.00'},
      {'name': 'Rice', 'qty': 5, 'amount': '0'},
    ],
  };

  test('fills fields, nested fields and reports missing ones', () {
    final missing = <String>[];
    expect(fillFields('{{a}} {{b.c}} {{x}}', {'a': 1, 'b': {'c': 'two'}}, missing.add), '1 two ');
    expect(missing, ['x']);
  });

  test('110mm receipt grows with its rows and pushes the total down', () async {
    final log = PrintLogger.silent();
    final r = await TemplateRenderer(logger: log).render(receipt(), data);
    expect(r.bitmap.width, 832);
    expect(r.warnings, isEmpty);
    final total = r.boxes.firstWhere((b) => b.kind == 'text' && b.index == 4);
    expect(total.y, greaterThan(130)); // moved down by the two extra rows
    final r1 = await TemplateRenderer(logger: log).render(receipt(), {...data, 'items': (data['items'] as List).take(1).toList()});
    expect(r1.bitmap.height, lessThan(r.bitmap.height));
  });

  test('warns in plain words about missing data and things off the paper', () async {
    final t = PrintTemplate(width: 384)..text('{{nope}}', x: 370, y: 0);
    final r = await TemplateRenderer(logger: PrintLogger.silent()).render(t);
    expect(r.warnings.any((w) => w.contains('{{nope}}')), isTrue);
    final t2 = PrintTemplate(width: 384)..text('Too far right', x: 370, y: 0);
    final r2 = await TemplateRenderer(logger: PrintLogger.silent()).render(t2);
    expect(r2.warnings.any((w) => w.contains('off the side')), isTrue);
  });

  test('bad EAN-13 is a warning with a hint, not a crash', () async {
    final log = PrintLogger.silent();
    final t = PrintTemplate(width: 576)..barcode('12345', x: 0, y: 0, type: 'ean13');
    final r = await TemplateRenderer(logger: log).render(t);
    expect(r.warnings.single, contains('ean13'));
    expect(log.history.any((e) => e.hint != null && e.hint!.contains('12 digits')), isTrue);
  });

  test('barcode modules are whole dots', () async {
    final t = PrintTemplate(width: 576)..barcode('ABC123', x: 0, y: 0, module: 3, showText: false);
    final r = await TemplateRenderer(logger: PrintLogger.silent()).render(t);
    final b = r.boxes.single;
    expect(b.w % 3, 0);
  });

  group('encoders', () {
    final bm = MonoBitmap(16, 300)..fillRect(0, 0, 8, 300);

    test('ESC/POS raster in bands, then feed and cut', () {
      final out = encodeEscPos(bm, const EncodeOptions(bandRows: 128));
      expect(out.sublist(0, 2), [0x1b, 0x40]);
      expect(out.sublist(2, 10), [0x1d, 0x76, 0x30, 0, 2, 0, 128, 0]);
      final bands = RegExp(String.fromCharCodes([0x1d, 0x76, 0x30])).allMatches(latin1.decode(out)).length;
      expect(bands, 3);
      expect(out.sublist(out.length - 4), [0x1d, 0x56, 0x42, 0]);
    });

    test('TSPL inverts bits (0 prints) and keeps padding white', () {
      final b = MonoBitmap(12, 1)..set(0, 0);
      final out = encodeTspl(b, 203);
      final s = latin1.decode(out);
      expect(s, startsWith('SIZE 1.5 mm,0.1 mm'));
      final i = s.indexOf('BITMAP 0,0,2,1,0,') + 'BITMAP 0,0,2,1,0,'.length;
      expect(out[i], 0x7f);
      expect(out[i + 1], 0xff); // 4 real dots + 4 padding bits, all white
      expect(s, contains('PRINT 1,1'));
    });

    test('ZPL ACS compression', () {
      final b = MonoBitmap(32, 3)
        ..fillRect(0, 0, 8, 1)
        ..fillRect(0, 1, 8, 1)
        ..fillRect(0, 2, 32, 1);
      expect(zplAcs(b), 'HF,:!'); // H = 2 times F, ',' rest 0, ':' same row, '!' all F
      final z = latin1.decode(encodeZpl(b));
      expect(z, contains('^GFA,12,12,4,HF,:!^FS'));
      final plain = latin1.decode(encodeZpl(b, const EncodeOptions(compress: false)));
      expect(plain, contains('FF000000FF000000FFFFFFFF'));
    });

    test('long runs are split', () {
      final b = MonoBitmap(8 * 300, 1)..fillRect(0, 0, 8 * 299, 1); // 598 F then 2 zeros
      final s = zplAcs(b);
      expect(s, startsWith('zYF')); // 419
    });
  });

  test('dry run: too-wide template gives a clear error', () async {
    final p = FajPrinter.dryRun(paper: Paper.mm58, logger: PrintLogger.silent());
    expect(() => p.print(receipt(), data: data), throwsA(isA<PrintException>().having((e) => e.code, 'code', PrintErrorCode.tooWide)));
  });

  test('dry run: narrow template is centred on wide paper and report explains the job', () async {
    final p = FajPrinter.dryRun(paper: Paper.mm110, logger: PrintLogger.silent());
    final job = await p.print(PrintTemplate.receipt(Paper.mm58)..centered('Hi', y: 0), data: {});
    expect(job.bytes, isNotEmpty);
    expect(job.report(), contains('Fajfield print report'));
    final png = job.preview(debug: true);
    expect(png.sublist(0, 4), [137, 80, 78, 71]);
  });

  test('loads designer JSON with base64 picture bits', () async {
    final json = jsonEncode({
      'w': 64, 'h': 32, 'dpi': 203, 'copies': 1,
      'els': [
        {'kind': 'image', 'x': 0, 'y': 0, 'w': 8, 'h': 2, 'rowBytes': 1, 'bits': {r'$b': base64Encode([0xff, 0x81])}},
        {'kind': 'box', 'x': 10, 'y': 0, 'w': 20, 'h': 20, 't': 2},
      ],
    });
    final t = PrintTemplate.fromJsonString(json);
    final r = await TemplateRenderer(logger: PrintLogger.silent()).render(t);
    expect(r.bitmap.get(0, 0), isTrue);
    expect(r.bitmap.get(1, 1), isFalse);
    expect(r.bitmap.get(10, 10), isTrue);
    expect(r.bitmap.get(15, 10), isFalse);
  });

  test('hexDump', () {
    expect(hexDump(Uint8List.fromList([0x1b, 0x40, 0x41])), contains('1b 40 41'));
  });
}
