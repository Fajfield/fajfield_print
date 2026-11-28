import 'bitmap.dart';

class TextStyleSpec {
  const TextStyleSpec({required this.height, this.bold = false, this.font});

  /// Text height in printer dots.
  final int height;
  final bool bold;

  /// Font family name; used by renderers that have real fonts (the Flutter one).
  final String? font;
}

/// Draws text into 1-bit pictures. The Flutter package supplies one that uses the phone's fonts,
/// so Malayalam, Hindi, Arabic and every other script print correctly.
abstract class TextRenderer {
  /// Width of [text] in dots.
  Future<double> measure(String text, TextStyleSpec style);

  /// [text] drawn black on white, exactly [style].height dots tall.
  Future<MonoBitmap> draw(String text, TextStyleSpec style);
}

/// Built-in 5×7 dot font, scaled up. Latin letters, digits and symbols only.
/// It needs nothing, so it is used for tests, servers and as a fallback.
class BuiltinTextRenderer implements TextRenderer {
  const BuiltinTextRenderer();

  static int _scale(int h) => (h / 8).floor().clamp(1, 64);

  @override
  Future<double> measure(String text, TextStyleSpec style) async => (text.length * 6 * _scale(style.height)).toDouble();

  @override
  Future<MonoBitmap> draw(String text, TextStyleSpec style) async {
    final s = _scale(style.height);
    final bm = MonoBitmap((text.length * 6 * s).clamp(1, 1 << 15), style.height < 1 ? 1 : style.height);
    final top = ((style.height - 7 * s) / 2).floor().clamp(0, 1 << 15);
    var cx = 0;
    for (final r in text.runes) {
      final g = (r >= 32 && r < 127) ? r - 32 : '?'.codeUnitAt(0) - 32;
      for (var col = 0; col < 5; col++) {
        final bits = int.parse(_font.substring((g * 5 + col) * 2, (g * 5 + col) * 2 + 2), radix: 16);
        for (var row = 0; row < 7; row++) {
          if ((bits >> row) & 1 == 0) continue;
          bm.fillRect(cx + col * s, top + row * s, s + (style.bold ? 1 : 0), s);
        }
      }
      cx += 6 * s;
    }
    return bm;
  }
}

// Classic 5×7 font, ASCII 32–126, five column bytes per character, bit 0 = top row.
const _font = '0000000000' '00005f0000' '0007000700' '147f147f14' '242a7f2a12' '2313086462' '3649552250' '0005030000'
    '001c224100' '0041221c00' '082a1c2a08' '08083e0808' '0050300000' '0808080808' '0060600000' '2010080402'
    '3e5149453e' '00427f4000' '4261514946' '2141454b31' '1814127f10' '2745454539' '3c4a494930' '0171090503'
    '3649494936' '064949291e' '0036360000' '0056360000' '0008142241' '1414141414' '4122140800' '0201510906'
    '324979413e' '7e1111117e' '7f49494936' '3e41414122' '7f4141221c' '7f49494941' '7f09090101' '3e41415132'
    '7f0808087f' '00417f4100' '2040413f01' '7f08142241' '7f40404040' '7f0204027f' '7f0408107f' '3e4141413e'
    '7f09090906' '3e4151215e' '7f09192946' '4649494931' '01017f0101' '3f4040403f' '1f2040201f' '7f2018207f'
    '6314081463' '0304780403' '6151494543' '00007f4141' '0204081020' '41417f0000' '0402010204' '4040404040'
    '0001020400' '2054545478' '7f48444438' '3844444420' '384444487f' '3854545418' '087e090102' '081454543c'
    '7f08040478' '00447d4000' '2040443d00' '007f102844' '00417f4000' '7c04180478' '7c08040478' '3844444438'
    '7c14141408' '081414187c' '7c08040408' '4854545420' '043f444020' '3c4040207c' '1c2040201c' '3c4030403c'
    '4428102844' '0c5050503c' '4464544c44' '0008364100' '00007f0000' '0041360800' '0804080408';
