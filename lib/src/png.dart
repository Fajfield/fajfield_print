import 'dart:typed_data';

import 'bitmap.dart';

/// A box drawn on the debug preview around each element, with the element's index.
class DebugBox {
  const DebugBox(this.index, this.kind, this.x, this.y, this.w, this.h);
  final int index;
  final String kind;
  final int x, y, w, h;
  @override
  String toString() => '#$index $kind at ($x,$y) ${w}x$h';
}

/// Encodes a [MonoBitmap] as PNG with no extra packages (works on mobile, desktop, server and web).
/// With [boxes], each element's area is outlined in red so you can see where things landed.
Uint8List encodePng(MonoBitmap bm, {List<DebugBox> boxes = const []}) {
  final w = bm.width, h = bm.height;
  // 8-bit palette: 0 white, 1 black, 2 red, 3 pink (black dot under a red outline)
  final raw = Uint8List((w + 1) * h);
  for (var y = 0; y < h; y++) {
    final o = y * (w + 1);
    raw[o] = 0; // no filter
    for (var x = 0; x < w; x++) {
      raw[o + 1 + x] = bm.get(x, y) ? 1 : 0;
    }
  }
  void mark(int x, int y) {
    if (x < 0 || y < 0 || x >= w || y >= h) return;
    final i = y * (w + 1) + 1 + x;
    raw[i] = raw[i] == 1 ? 3 : 2;
  }

  for (final b in boxes) {
    for (var x = b.x; x < b.x + b.w; x++) {
      mark(x, b.y);
      mark(x, b.y + b.h - 1);
    }
    for (var y = b.y; y < b.y + b.h; y++) {
      mark(b.x, y);
      mark(b.x + b.w - 1, y);
    }
  }

  final out = BytesBuilder();
  out.add(const [137, 80, 78, 71, 13, 10, 26, 10]);
  final ihdr = ByteData(13)
    ..setUint32(0, w)
    ..setUint32(4, h)
    ..setUint8(8, 8)
    ..setUint8(9, 3)
    ..setUint8(10, 0)
    ..setUint8(11, 0)
    ..setUint8(12, 0);
  _chunk(out, 'IHDR', ihdr.buffer.asUint8List());
  _chunk(out, 'PLTE', Uint8List.fromList(const [255, 255, 255, 0, 0, 0, 230, 30, 30, 160, 20, 20]));
  _chunk(out, 'IDAT', _zlibStored(raw));
  _chunk(out, 'IEND', Uint8List(0));
  return out.toBytes();
}

void _chunk(BytesBuilder out, String type, Uint8List body) {
  final t = Uint8List.fromList(type.codeUnits);
  final len = ByteData(4)..setUint32(0, body.length);
  out.add(len.buffer.asUint8List());
  out.add(t);
  out.add(body);
  final crc = ByteData(4)..setUint32(0, _crc32([...t, ...body]));
  out.add(crc.buffer.asUint8List());
}

// zlib stream made of uncompressed ("stored") deflate blocks: bigger than compressed, but needs no zlib.
Uint8List _zlibStored(Uint8List data) {
  final out = BytesBuilder()..add(const [0x78, 0x01]);
  var i = 0;
  do {
    final n = data.length - i > 65535 ? 65535 : data.length - i;
    final last = i + n >= data.length;
    out.add([last ? 1 : 0, n & 0xff, n >> 8, ~n & 0xff, (~n >> 8) & 0xff]);
    out.add(Uint8List.sublistView(data, i, i + n));
    i += n;
  } while (i < data.length);
  var a = 1, b = 0;
  for (final x in data) {
    a = (a + x) % 65521;
    b = (b + a) % 65521;
  }
  final ad = ByteData(4)..setUint32(0, (b << 16) | a);
  out.add(ad.buffer.asUint8List());
  return out.toBytes();
}

final List<int> _crcTable = List.generate(256, (n) {
  var c = n;
  for (var k = 0; k < 8; k++) {
    c = (c & 1) != 0 ? 0xEDB88320 ^ (c >> 1) : c >> 1;
  }
  return c;
});

int _crc32(List<int> bytes) {
  var c = 0xFFFFFFFF;
  for (final b in bytes) {
    c = _crcTable[(c ^ b) & 0xff] ^ (c >> 8);
  }
  return (c ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}
