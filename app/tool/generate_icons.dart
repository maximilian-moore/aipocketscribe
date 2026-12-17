/// Draws PocketScribe's launcher assets from the design brief's own numbers
/// (MA-18), rather than exporting them by hand from a canvas.
///
/// Run it with:
///
/// ```bash
/// cd app && dart run tool/generate_icons.dart
/// ```
///
/// It writes the three masters *and* the Android resources, rather than
/// handing the masters to `flutter_launcher_icons`. That package is pinned to
/// 0.9.3 by this SDK's constraint on `image`, and 0.9.3 predates the
/// monochrome layer — so it cannot emit the themed icon the brief asks for.
/// Writing five mipmap buckets and one XML is less machinery than working
/// around that, and it keeps every number in one file.
///
/// **Why a generator and not four exported PNGs.** The brief specifies the
/// icon numerically — accent `#ff5a1f`, glyph `#14110d`, a 2.5 stroke on a 24
/// viewBox, the glyph at 55% of the tile, the Android foreground inside the
/// central 66 of 108 — and every one of those is something a hand export gets
/// slightly wrong and nobody notices until the icon is on a home screen beside
/// other icons. Written down as arithmetic the numbers are checkable, and
/// `test/branding/icon_assets_test.dart` checks them.
///
/// The glyph is the same open microphone the record button draws, built from
/// signed distance fields and sampled 4×4 per pixel: at 1024 px a stroke has to
/// be smooth, and there is no rasteriser in this toolchain to borrow one from.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:image/image.dart';

/// Design brief §2 and §3.
const accentR = 0xff, accentG = 0x5a, accentB = 0x1f;
const inkR = 0x14, inkG = 0x11, inkB = 0x0d;

/// The master is 1024 square: what the App Store wants, and what every smaller
/// size is resampled from.
const masterSize = 1024;

/// How much of the tile's width the glyph occupies. Below about half it reads
/// as a logo floating on a square; above about 60% it crowds a round mask.
const glyphFraction = 0.55;

/// Android adaptive icons are 108dp of canvas, of which the central 72 is
/// guaranteed visible and the central 66 guaranteed unmasked on every launcher
/// shape.
const adaptiveTile = 108.0;
const adaptiveVisible = 72.0;
const adaptiveSafe = 66.0;

/// The foreground layer's glyph, as a fraction of the full 108dp canvas.
///
/// Sized against the **visible** 72, not the safe 66, so the microphone looks
/// the same size on a home screen as it does on the iOS master: on Android the
/// launcher shows two thirds of the canvas, so a glyph measured against the
/// whole thing comes out noticeably smaller than the same glyph on iOS. It
/// still lands inside the 66 by a wide margin — `icon_assets_test.dart` is
/// what keeps that true if these numbers are ever nudged.
const adaptiveGlyphFraction = glyphFraction * adaptiveVisible / adaptiveTile;

void main() {
  final dir = Directory('assets/branding')..createSync(recursive: true);

  // iOS wants a square with no alpha and no pre-rounded corners: it applies
  // the mask itself, and a pre-rounded icon comes out with its corners cut
  // twice.
  final master = Image(masterSize, masterSize, channels: Channels.rgb);
  fill(master, getColor(accentR, accentG, accentB));
  _drawGlyph(
    master,
    r: inkR,
    g: inkG,
    b: inkB,
    glyphWidth: masterSize * glyphFraction,
    opaque: true,
  );
  File('${dir.path}/icon-master.png').writeAsBytesSync(encodePng(master));

  // The Android adaptive foreground: a 108dp canvas with the glyph inside the
  // central 66, so a round, a squircle and a teardrop mask all leave the
  // microphone whole.
  final foreground = Image(masterSize, masterSize);
  _drawGlyph(
    foreground,
    r: inkR,
    g: inkG,
    b: inkB,
    glyphWidth: masterSize * adaptiveGlyphFraction,
    opaque: false,
  );
  File('${dir.path}/icon-adaptive-foreground.png')
      .writeAsBytesSync(encodePng(foreground));

  // The themed layer, on both platforms: the glyph as a shape, with the system
  // supplying the colour. White rather than ink, because Android composites it
  // onto a dark background and iOS reads it as a luminance mask — an
  // ink-coloured monochrome layer reads as an empty tile on both.
  final monochrome = Image(masterSize, masterSize);
  _drawGlyph(
    monochrome,
    r: 0xff,
    g: 0xff,
    b: 0xff,
    glyphWidth: masterSize * adaptiveGlyphFraction,
    opaque: false,
  );
  File('${dir.path}/icon-monochrome.png')
      .writeAsBytesSync(encodePng(monochrome));

  _writeAndroidResources(master, foreground, monochrome);
  _writeIosIcons(master);
  _writeTestBuildResources(master, foreground, monochrome);

  stdout.writeln(
    'wrote 3 masters to ${dir.path}, the Android resources, '
    'the iOS AppIcon set, and the Android test-build icons',
  );
}

/// The five density buckets, as multiples of the baseline.
///
/// A legacy icon is 48dp and an adaptive layer is 108dp, so each bucket needs
/// both at its own scale. Resampled from the 1024 masters rather than redrawn:
/// cubic downsampling of a 1024 px master is what every icon pipeline does,
/// and re-rasterising per size would put a differently-hinted glyph in each
/// bucket.
const _densities = <String, double>{
  'mdpi': 1.0,
  'hdpi': 1.5,
  'xhdpi': 2.0,
  'xxhdpi': 3.0,
  'xxxhdpi': 4.0,
};

void _writeAndroidResources(Image master, Image foreground, Image monochrome) {
  const res = 'android/app/src/main/res';
  for (final entry in _densities.entries) {
    final dir = Directory('$res/mipmap-${entry.key}')
      ..createSync(recursive: true);
    _writeScaled(
      master,
      '${dir.path}/ic_launcher.png',
      (48 * entry.value).round(),
    );
    _writeScaled(
      foreground,
      '${dir.path}/ic_launcher_foreground.png',
      (108 * entry.value).round(),
    );
    _writeScaled(
      monochrome,
      '${dir.path}/ic_launcher_monochrome.png',
      (108 * entry.value).round(),
    );
  }

  // The adaptive icon itself. `monochrome` is what a themed-icon launcher
  // tints; without it the icon stays full-colour while every other icon on the
  // home screen turns to match the wallpaper, which reads as an app that has
  // not been updated in years.
  Directory('$res/mipmap-anydpi-v26').createSync(recursive: true);
  File('$res/mipmap-anydpi-v26/ic_launcher.xml').writeAsStringSync('''
<?xml version="1.0" encoding="utf-8"?>
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background android:drawable="@color/ic_launcher_background"/>
    <foreground android:drawable="@mipmap/ic_launcher_foreground"/>
    <monochrome android:drawable="@mipmap/ic_launcher_monochrome"/>
</adaptive-icon>
''');

  File('$res/values/ic_launcher_background.xml').writeAsStringSync('''
<?xml version="1.0" encoding="utf-8"?>
<resources>
    <color name="ic_launcher_background">#FF5A1F</color>
</resources>
''');
}

void _writeIosIcons(Image master) {
  const catalog = 'ios/Runner/Assets.xcassets/AppIcon.appiconset';
  final contents = jsonDecode(
    File('$catalog/Contents.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  final written = <String>{};
  for (final entry in contents['images'] as List<dynamic>) {
    final slot = entry as Map<String, dynamic>;
    final filename = slot['filename'] as String?;
    if (filename == null || !written.add(filename)) continue;
    final logical = double.parse((slot['size'] as String).split('x').first);
    final scale = int.parse((slot['scale'] as String).replaceAll('x', ''));
    _writeScaled(
      master,
      '$catalog/$filename',
      (logical * scale).round(),
      rgb: true,
    );
  }
}

/// Android `(Test)` launcher icons. The badge is stamped after the resize so
/// a 48px legacy icon still shows it; drawing it on the 1024 master would
/// shrink the letters below a pixel.
void _writeTestBuildResources(
  Image master,
  Image foreground,
  Image monochrome,
) {
  const res = 'android/app/src/testBuild/res';
  for (final entry in _densities.entries) {
    final dir = Directory('$res/mipmap-${entry.key}')
      ..createSync(recursive: true);
    final legacy = copyResize(
      master,
      width: (48 * entry.value).round(),
      height: (48 * entry.value).round(),
      interpolation: Interpolation.cubic,
    );
    _stampTestBadge(legacy, mask: false);
    File('${dir.path}/ic_launcher.png').writeAsBytesSync(encodePng(legacy));

    final fg = copyResize(
      foreground,
      width: (108 * entry.value).round(),
      height: (108 * entry.value).round(),
      interpolation: Interpolation.cubic,
    );
    _stampTestBadge(fg, mask: false);
    File('${dir.path}/ic_launcher_foreground.png')
        .writeAsBytesSync(encodePng(fg));

    final mono = copyResize(
      monochrome,
      width: (108 * entry.value).round(),
      height: (108 * entry.value).round(),
      interpolation: Interpolation.cubic,
    );
    _stampTestBadge(mono, mask: true);
    File('${dir.path}/ic_launcher_monochrome.png')
        .writeAsBytesSync(encodePng(mono));
  }
}

void _writeScaled(Image source, String path, int size, {bool rgb = false}) {
  final scaled = copyResize(
    source,
    width: size,
    height: size,
    interpolation: Interpolation.cubic,
  );
  final image = rgb ? _asRgb(scaled) : scaled;
  File(path).writeAsBytesSync(encodePng(image));
}

Image _asRgb(Image source) {
  if (source.channels == Channels.rgb) return source;
  final out = Image(source.width, source.height, channels: Channels.rgb);
  for (var y = 0; y < source.height; y++) {
    for (var x = 0; x < source.width; x++) {
      final pixel = source.getPixel(x, y);
      out.setPixelRgba(x, y, getRed(pixel), getGreen(pixel), getBlue(pixel));
    }
  }
  return out;
}

/// 5×7 block letters. A font file would be a new asset for four glyphs.
const _badgeLetters = <String, List<String>>{
  'T': ['11111', '00100', '00100', '00100', '00100', '00100', '00100'],
  'E': ['11111', '10000', '10000', '11110', '10000', '10000', '11111'],
  'S': ['01111', '10000', '10000', '01110', '00001', '00001', '11110'],
};

/// Ink rectangle and white TEST, inside the central 66 of 108. On the
/// monochrome mask the letters are white and the rectangle is skipped, so a
/// themed launcher still shows the word.
void _stampTestBadge(Image image, {required bool mask}) {
  final margin = image.width * (adaptiveTile - adaptiveSafe) / 2 / adaptiveTile;
  final safeLeft = margin.ceil();
  final safeTop = margin.ceil();
  final safeRight = (image.width - margin).floor() - 1;
  final safeBottom = (image.height - margin).floor() - 1;
  final safeW = safeRight - safeLeft + 1;
  final safeH = safeBottom - safeTop + 1;

  const cols = 5;
  const rows = 7;
  const letters = ['T', 'E', 'S', 'T'];
  const gap = 1;
  final gridW = letters.length * cols + (letters.length - 1) * gap;
  final cell = math.max(1, math.min(safeW ~/ (gridW + 2), safeH ~/ (rows + 4)));
  final badgeW = (gridW + 2) * cell;
  final badgeH = (rows + 2) * cell;
  final badgeLeft = safeLeft + (safeW - badgeW) ~/ 2;
  final top = safeBottom - badgeH + 1;
  if (badgeW > safeW || badgeH > safeH || top < safeTop) return;

  if (!mask) {
    for (var y = 0; y < badgeH; y++) {
      for (var x = 0; x < badgeW; x++) {
        image.setPixelRgba(badgeLeft + x, top + y, inkR, inkG, inkB, 255);
      }
    }
  }

  final originX = badgeLeft + cell;
  final originY = top + cell;
  for (var i = 0; i < letters.length; i++) {
    final glyph = _badgeLetters[letters[i]]!;
    final ox = originX + i * (cols + gap) * cell;
    for (var gy = 0; gy < rows; gy++) {
      final row = glyph[gy];
      for (var gx = 0; gx < cols; gx++) {
        if (row[gx] != '1') continue;
        for (var py = 0; py < cell; py++) {
          for (var px = 0; px < cell; px++) {
            image.setPixelRgba(
              ox + gx * cell + px,
              originY + gy * cell + py,
              255,
              255,
              255,
              255,
            );
          }
        }
      }
    }
  }
}

/// Paints the microphone, fitted to its own ink rather than to the grid.
///
/// The shape is described on a 24 grid but does not fill it — it is roughly
/// 14.5 wide and 19 tall — so scaling by the grid would put a glyph on the tile
/// at two-thirds of the size the brief asks for. The ink's bounding box is
/// measured and *that* is what [glyphWidth] sizes, on its longer axis, so the
/// number in the brief is the number on the tile.
void _drawGlyph(
  Image target, {
  required int r,
  required int g,
  required int b,
  required double glyphWidth,
  required bool opaque,
}) {
  final box = _inkBounds();
  final scale = glyphWidth / math.max(box.width, box.height);
  final centreX = target.width / 2;
  final centreY = target.height / 2;

  // Centred by mass, not by bounding box. The glyph's ink sits high — the
  // capsule is heavy, the stand is a thin arc — so a box-centred version reads
  // as having slipped upwards on the tile.
  final offsetY = (_inkCentreOfMassY() - (box.top + box.height / 2)) * scale;

  final halfW = box.width * scale / 2;
  final halfH = box.height * scale / 2;
  final left = math.max(0, (centreX - halfW - 2).floor());
  final right = math.min(target.width, (centreX + halfW + 2).ceil());
  final top = math.max(0, (centreY - halfH - offsetY - 2).floor());
  final bottom = math.min(
    target.height,
    (centreY + halfH - offsetY + 2).ceil(),
  );

  const samples = 4;
  for (var y = top; y < bottom; y++) {
    for (var x = left; x < right; x++) {
      var hits = 0;
      for (var sy = 0; sy < samples; sy++) {
        for (var sx = 0; sx < samples; sx++) {
          final vx =
              (x + (sx + 0.5) / samples - centreX) / scale +
              box.left +
              box.width / 2;
          final vy =
              (y + (sy + 0.5) / samples - centreY + offsetY) / scale +
              box.top +
              box.height / 2;
          if (_inGlyph(vx, vy)) hits++;
        }
      }
      if (hits == 0) continue;
      final coverage = hits / (samples * samples);
      if (opaque) {
        final under = target.getPixel(x, y);
        target.setPixelRgba(
          x,
          y,
          _mix(getRed(under), r, coverage),
          _mix(getGreen(under), g, coverage),
          _mix(getBlue(under), b, coverage),
        );
      } else {
        target.setPixelRgba(x, y, r, g, b, (coverage * 255).round());
      }
    }
  }
}

/// The ink's extent on the 24 grid, found by sampling rather than asserted.
/// Nudging the shape then cannot silently leave the numbers behind.
_Box _inkBounds() {
  var minX = 24.0, maxX = 0.0, minY = 24.0, maxY = 0.0;
  _forEachInkSample((x, y) {
    minX = math.min(minX, x);
    maxX = math.max(maxX, x);
    minY = math.min(minY, y);
    maxY = math.max(maxY, y);
  });
  return _Box(minX, minY, maxX - minX, maxY - minY);
}

double _inkCentreOfMassY() {
  var total = 0.0;
  var weighted = 0.0;
  _forEachInkSample((x, y) {
    total += 1;
    weighted += y;
  });
  return total == 0 ? 12.0 : weighted / total;
}

void _forEachInkSample(void Function(double x, double y) visit) {
  const step = 0.05;
  for (var i = 0; i < 480; i++) {
    for (var j = 0; j < 480; j++) {
      final x = i * step + step / 2;
      final y = j * step + step / 2;
      if (_inGlyph(x, y)) visit(x, y);
    }
  }
}

class _Box {
  const _Box(this.left, this.top, this.width, this.height);
  final double left, top, width, height;
}

/// The open microphone, on a 24 viewBox with a 2.5 stroke (design brief §3).
///
/// Three strokes: the capsule, the stand's arc, and the stem between them. The
/// numbers are chosen so the three never merge — in particular the arc's
/// **inner** edge clears the bottom of the capsule's stroke, which is the one
/// relationship that turns a microphone into a blob if it is half a unit out.
bool _inGlyph(double x, double y) {
  const half = 2.5 / 2;

  // The capsule, outlined: outer edges at x 8..16 and y 2..14.5.
  if (_stadium(x, y, cx: 12, cy: 8.25, halfW: 2.75, halfH: 5.0).abs() <= half) {
    return true;
  }

  // The stand: the lower half of a ring, with round caps so it does not end in
  // a square edge.
  //
  // **Concentric with the capsule's bottom cap**, which is what makes the gap
  // between them even all the way round instead of pinching at the sides. The
  // capsule's rounded end is a circle of radius 4.0 about (12, 10.5) once its
  // stroke is counted; the arc's inner edge is at 5.25 about the same point,
  // so the gap is 1.25 everywhere — about 5% of the glyph, which survives
  // being drawn at 48 px. At the 0.75 it started with, the two merged into a
  // blob on a home screen while looking fine at 1024.
  const arcCy = 10.5;
  const arcR = 6.5;
  final fromArcCentre = math.sqrt(_sq(x - 12) + _sq(y - arcCy));
  if (y >= arcCy && (fromArcCentre - arcR).abs() <= half) return true;
  for (final capX in const [12 - arcR, 12 + arcR]) {
    if (_sq(x - capX) + _sq(y - arcCy) <= _sq(half)) return true;
  }

  // The stem, from the foot of the arc down.
  if (_segment(x, y, x1: 12, y1: arcCy + arcR, x2: 12, y2: 20.5) <= half) {
    return true;
  }

  return false;
}

/// Signed distance to a stadium — a rectangle with fully rounded ends.
/// Negative inside, so `abs(...) <= half` is the outline.
double _stadium(
  double x,
  double y, {
  required double cx,
  required double cy,
  required double halfW,
  required double halfH,
}) {
  final dx = (x - cx).abs();
  final dy = (y - cy).abs() - (halfH - halfW);
  final outside = math.sqrt(_sq(math.max(dx, 0)) + _sq(math.max(dy, 0)));
  final inside = math.min(math.max(dx, dy), 0.0);
  return outside + inside - halfW;
}

/// Distance from a point to a line segment.
double _segment(
  double x,
  double y, {
  required double x1,
  required double y1,
  required double x2,
  required double y2,
}) {
  final vx = x2 - x1;
  final vy = y2 - y1;
  final wx = x - x1;
  final wy = y - y1;
  final len2 = _sq(vx) + _sq(vy);
  final t = len2 == 0 ? 0.0 : ((wx * vx + wy * vy) / len2).clamp(0.0, 1.0);
  return math.sqrt(_sq(wx - t * vx) + _sq(wy - t * vy));
}

double _sq(double v) => v * v;

int _mix(int from, int to, double t) => (from + (to - from) * t).round();
