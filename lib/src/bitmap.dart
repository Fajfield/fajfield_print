import 'dart:typed_data';

/// A 1-bit picture: a set bit is a black (printed) dot, most significant bit first, rows padded to whole bytes.
/// This is what every printer language finally receives, so what you see in the preview is what prints.
class MonoBitmap {
  MonoBitmap(this.width, this.height)
      : rowBytes = (width + 7) >> 3,
        data = Uint8List(((width + 7) >> 3) * height);

  MonoBitmap.fromBits(this.width, this.height, this.rowBytes, this.data);

  final int width, height, rowBytes;
  final Uint8List data;

  bool get(int x, int y) => x >= 0 && y >= 0 && x < width && y < height && (data[y * rowBytes + (x >> 3)] & (0x80 >> (x & 7))) != 0;

  void set(int x, int y, [bool black = true]) {
    if (x < 0 || y < 0 || x >= width || y >= height) return;
    final i = y * rowBytes + (x >> 3), m = 0x80 >> (x & 7);
    data[i] = black ? data[i] | m : data[i] & ~m;
  }

  void flip(int x, int y) {
    if (x < 0 || y < 0 || x >= width || y >= height) return;
    data[y * rowBytes + (x >> 3)] ^= 0x80 >> (x & 7);
  }

  void fillRect(int x, int y, int w, int h, {bool black = true, bool xor = false}) {
    final x0 = x < 0 ? 0 : x, y0 = y < 0 ? 0 : y;
    final x1 = x + w > width ? width : x + w, y1 = y + h > height ? height : y + h;
    for (var yy = y0; yy < y1; yy++) {
      for (var xx = x0; xx < x1; xx++) {
        xor ? flip(xx, yy) : set(xx, yy, black);
      }
    }
  }

  /// Outline box with line thickness [t] and optional corner radius.
  void box(int x, int y, int w, int h, int t, {int round = 0, bool black = true}) {
    if (t * 2 >= w || t * 2 >= h) return fillRect(x, y, w, h, black: black);
    if (round <= 0) {
      fillRect(x, y, w, t, black: black);
      fillRect(x, y + h - t, w, t, black: black);
      fillRect(x, y, t, h, black: black);
      fillRect(x + w - t, y, t, h, black: black);
      return;
    }
    final r = round.clamp(0, (w < h ? w : h) ~/ 2);
    for (var yy = 0; yy < h; yy++) {
      for (var xx = 0; xx < w; xx++) {
        if (_inRound(xx, yy, w, h, r) && !_inRound(xx - t, yy - t, w - 2 * t, h - 2 * t, (r - t).clamp(0, r))) set(x + xx, y + yy, black);
      }
    }
  }

  static bool _inRound(int x, int y, int w, int h, int r) {
    if (x < 0 || y < 0 || x >= w || y >= h) return false;
    final cx = x < r ? r : (x >= w - r ? w - r - 1 : x), cy = y < r ? r : (y >= h - r ? h - r - 1 : y);
    final dx = x - cx, dy = y - cy;
    return dx * dx + dy * dy <= r * r;
  }

  /// Ellipse inside the box (x, y, w, h); filled when [t] is 0 or larger than half the size.
  void ellipse(int x, int y, int w, int h, int t, {bool black = true}) {
    final a = w / 2, b = h / 2, ai = a - t, bi = b - t;
    for (var yy = 0; yy < h; yy++) {
      for (var xx = 0; xx < w; xx++) {
        final dx = xx + 0.5 - a, dy = yy + 0.5 - b;
        if (dx * dx / (a * a) + dy * dy / (b * b) > 1) continue;
        if (t > 0 && ai > 0 && bi > 0 && dx * dx / (ai * ai) + dy * dy / (bi * bi) < 1) continue;
        set(x + xx, y + yy, black);
      }
    }
  }

  /// Straight line of thickness [t].
  void line(int x1, int y1, int x2, int y2, int t, {bool black = true}) {
    if (y1 == y2) return fillRect(x1 < x2 ? x1 : x2, y1, (x2 - x1).abs() + 1, t, black: black);
    if (x1 == x2) return fillRect(x1, y1 < y2 ? y1 : y2, t, (y2 - y1).abs() + 1, black: black);
    final steps = ((x2 - x1).abs() > (y2 - y1).abs() ? (x2 - x1).abs() : (y2 - y1).abs());
    for (var i = 0; i <= steps; i++) {
      final px = (x1 + (x2 - x1) * i / steps).round(), py = (y1 + (y2 - y1) * i / steps).round();
      fillRect(px, py, t, t, black: black);
    }
  }

  /// Copies the black dots of [src] onto this picture at (x, y). With [reverse], dots are flipped instead (white on black).
  void blit(MonoBitmap src, int x, int y, {bool reverse = false}) {
    for (var yy = 0; yy < src.height; yy++) {
      for (var xx = 0; xx < src.width; xx++) {
        if (src.get(xx, yy)) reverse ? flip(x + xx, y + yy) : set(x + xx, y + yy);
      }
    }
  }

  /// A copy turned clockwise by 0, 90, 180 or 270 degrees.
  MonoBitmap rotated(int deg) {
    final d = ((deg % 360) + 360) % 360;
    if (d == 0) return this;
    final out = d == 180 ? MonoBitmap(width, height) : MonoBitmap(height, width);
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        if (!get(x, y)) continue;
        switch (d) {
          case 90:
            out.set(height - 1 - y, x);
          case 180:
            out.set(width - 1 - x, height - 1 - y);
          default:
            out.set(y, width - 1 - x);
        }
      }
    }
    return out;
  }

  /// A copy cut (or padded with white) to [h] rows.
  MonoBitmap withHeight(int h) {
    final out = MonoBitmap(width, h);
    final n = (h < height ? h : height) * rowBytes;
    out.data.setRange(0, n, data);
    return out;
  }

  /// Rows from the bottom that hold no black dot.
  int get blankRowsAtBottom {
    var n = 0;
    for (var y = height - 1; y >= 0; y--) {
      final row = data.sublist(y * rowBytes, (y + 1) * rowBytes);
      if (row.any((b) => b != 0)) break;
      n++;
    }
    return n;
  }
}
