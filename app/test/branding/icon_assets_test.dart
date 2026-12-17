/// MA-18 — the launcher assets, checked against the numbers that produced them.
///
/// An icon is the one asset nobody notices is wrong until it is on a home
/// screen: a pre-rounded iOS master has its corners cut twice, an Android
/// foreground that overruns the safe zone loses the microphone's stand to a
/// round mask, and a missing monochrome layer leaves the icon full-colour while
/// every other icon on the phone turns to match the wallpaper. None of those
/// fail a build. All of them are arithmetic, so all of them can be checked.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart';
import 'package:pocketscribe/theme/tokens.dart';

const _branding = 'assets/branding';
const _res = 'android/app/src/main/res';
const _testRes = 'android/app/src/testBuild/res';
const _iosCatalog = 'ios/Runner/Assets.xcassets/AppIcon.appiconset';

Image _read(String path) {
  final file = File(path);
  expect(
    file.existsSync(),
    isTrue,
    reason:
        '$path is missing — run '
        '`dart run tool/generate_icons.dart`',
  );
  final decoded = decodePng(file.readAsBytesSync());
  expect(decoded, isNotNull, reason: '$path is not a readable PNG');
  return decoded!;
}

/// The tightest box containing anything not fully transparent.
({int left, int top, int right, int bottom}) _inkBounds(Image image) {
  var left = image.width, top = image.height, right = -1, bottom = -1;
  for (var y = 0; y < image.height; y++) {
    for (var x = 0; x < image.width; x++) {
      if (getAlpha(image.getPixel(x, y)) == 0) continue;
      if (x < left) left = x;
      if (x > right) right = x;
      if (y < top) top = y;
      if (y > bottom) bottom = y;
    }
  }
  return (left: left, top: top, right: right, bottom: bottom);
}

void main() {
  test('ios master has no alpha channel', () {
    // Apple rejects an app icon with alpha, and a transparent master also
    // means whatever is behind it shows through the mask's corners. The PNG
    // colour type is the claim that matters: 2 is truecolour, 6 is truecolour
    // with alpha.
    final bytes = File('$_branding/icon-master.png').readAsBytesSync();
    expect(bytes.sublist(1, 4), [0x50, 0x4e, 0x47], reason: 'not a PNG at all');
    // IHDR: 8 bytes of signature, 4 length, 4 type, then width, height, depth,
    // colour type.
    expect(
      bytes[25],
      2,
      reason: 'colour type 6 means the master carries alpha',
    );

    final master = _read('$_branding/icon-master.png');
    expect(master.width, 1024);
    expect(master.height, 1024);
  });

  test('the master is not pre-rounded', () {
    // iOS and every Android launcher apply their own mask. A master with its
    // own corners already cut comes out with them cut twice.
    final master = _read('$_branding/icon-master.png');
    for (final corner in [
      (0, 0),
      (master.width - 1, 0),
      (0, master.height - 1),
      (master.width - 1, master.height - 1),
    ]) {
      final pixel = master.getPixel(corner.$1, corner.$2);
      expect(
        [getRed(pixel), getGreen(pixel), getBlue(pixel)],
        [0xff, 0x5a, 0x1f],
        reason:
            'corner ${corner.$1},${corner.$2} is not the accent — the '
            'master has been rounded or padded',
      );
    }
  });

  test('the icon uses the design system accent, not a near miss', () {
    // The dashboard, the app and the icon are meant to be the same orange.
    final master = _read('$_branding/icon-master.png');
    final pixel = master.getPixel(4, 4);
    final asHex =
        (getRed(pixel) << 16) | (getGreen(pixel) << 8) | getBlue(pixel);
    expect(asHex, PsColors.accent.toARGB32() & 0xffffff);
  });

  test('android foreground glyph fits inside the 66dp safe zone', () {
    // An adaptive layer is 108dp and only the central 66 is guaranteed
    // unmasked on every launcher shape. Anything outside it is cropped on a
    // round mask, a squircle or a teardrop — which for this glyph means losing
    // the ends of the microphone's stand.
    final foreground = _read('$_branding/icon-adaptive-foreground.png');
    final ink = _inkBounds(foreground);
    expect(ink.right, greaterThan(0), reason: 'the foreground is empty');

    const safeFraction = 66.0 / 108.0;
    final margin = foreground.width * (1 - safeFraction) / 2;
    expect(ink.left, greaterThanOrEqualTo(margin.floor()));
    expect(ink.top, greaterThanOrEqualTo(margin.floor()));
    expect(ink.right, lessThanOrEqualTo((foreground.width - margin).ceil()));
    expect(ink.bottom, lessThanOrEqualTo((foreground.height - margin).ceil()));
  });

  test('the foreground is transparent outside the glyph', () {
    // The background layer is a solid colour resource. A foreground that
    // carried its own opaque square would cover it and defeat the whole
    // two-layer parallax.
    final foreground = _read('$_branding/icon-adaptive-foreground.png');
    expect(getAlpha(foreground.getPixel(2, 2)), 0);
    expect(
      getAlpha(
        foreground.getPixel(foreground.width - 3, foreground.height - 3),
      ),
      0,
    );
  });

  test('monochrome variants exist for both platforms', () {
    // Android tints this layer to match the wallpaper; iOS uses the same shape
    // as a luminance mask for its tinted and dark icons. It is white, because
    // both composite it onto something dark — an ink-coloured monochrome layer
    // reads as an empty tile.
    final master = _read('$_branding/icon-monochrome.png');
    final ink = _inkBounds(master);
    expect(ink.right, greaterThan(0), reason: 'the monochrome master is empty');

    final middle = master.getPixel(
      (ink.left + ink.right) ~/ 2,
      ink.top + (ink.bottom - ink.top) ~/ 10,
    );
    expect(
      [getRed(middle), getGreen(middle), getBlue(middle)],
      [255, 255, 255],
    );

    for (final density in ['mdpi', 'hdpi', 'xhdpi', 'xxhdpi', 'xxxhdpi']) {
      expect(
        File('$_res/mipmap-$density/ic_launcher_monochrome.png').existsSync(),
        isTrue,
        reason: 'no monochrome layer for $density',
      );
    }
  });

  test('the adaptive icon declares all three layers', () {
    final xml = File('$_res/mipmap-anydpi-v26/ic_launcher.xml')
        .readAsStringSync();
    expect(xml, contains('<background android:drawable="@color/'));
    expect(xml, contains('<foreground android:drawable="@mipmap/'));
    expect(xml, contains('<monochrome android:drawable="@mipmap/'));

    final colours = File('$_res/values/ic_launcher_background.xml')
        .readAsStringSync();
    expect(colours.toUpperCase(), contains('#FF5A1F'));
  });

  test('every density bucket carries both icons at the right size', () {
    const expected = {
      'mdpi': 1.0,
      'hdpi': 1.5,
      'xhdpi': 2.0,
      'xxhdpi': 3.0,
      'xxxhdpi': 4.0,
    };
    expected.forEach((density, scale) {
      final legacy = _read('$_res/mipmap-$density/ic_launcher.png');
      expect(legacy.width, (48 * scale).round(), reason: '$density legacy');

      final adaptive = _read(
        '$_res/mipmap-$density/ic_launcher_foreground.png',
      );
      expect(
        adaptive.width,
        (108 * scale).round(),
        reason: '$density adaptive layers are 108dp, not 48',
      );
    });
  });

  test(
    'BL-015-T10 every iOS app icon is an opaque brand tile at the catalog size',
    () {
      final contents = jsonDecode(
        File('$_iosCatalog/Contents.json').readAsStringSync(),
      ) as Map<String, dynamic>;
      final seen = <String>{};
      for (final entry in contents['images'] as List<dynamic>) {
        final slot = entry as Map<String, dynamic>;
        final filename = slot['filename'] as String?;
        if (filename == null || !seen.add(filename)) continue;
        final logical = double.parse((slot['size'] as String).split('x').first);
        final scale = int.parse((slot['scale'] as String).replaceAll('x', ''));
        final pixels = (logical * scale).round();
        final path = '$_iosCatalog/$filename';
        final bytes = File(path).readAsBytesSync();
        expect(bytes[25], 2, reason: '$filename must be opaque RGB');
        final image = _read(path);
        expect(image.width, pixels, reason: filename);
        expect(image.height, pixels, reason: filename);
        final corner = image.getPixel(0, 0);
        expect(
          [getRed(corner), getGreen(corner), getBlue(corner)],
          [0xff, 0x5a, 0x1f],
          reason: '$filename is not the brand tile',
        );
        expect(
          _hasInk(image),
          isTrue,
          reason: '$filename has no microphone ink',
        );
      }
      final ipad = seen.singleWhere((name) => name.contains('83.5x83.5'));
      expect(_read('$_iosCatalog/$ipad').width, 167);
    },
  );

  test(
    'BL-015-T11 Android test icons exist, stay in the safe zone, and differ',
    () {
      const densities = {
        'mdpi': 1.0,
        'hdpi': 1.5,
        'xhdpi': 2.0,
        'xxhdpi': 3.0,
        'xxxhdpi': 4.0,
      };
      densities.forEach((density, scale) {
        for (final name in [
          'ic_launcher.png',
          'ic_launcher_foreground.png',
          'ic_launcher_monochrome.png',
        ]) {
          expect(File('$_res/mipmap-$density/$name').existsSync(), isTrue);
          expect(
            File('$_testRes/mipmap-$density/$name').existsSync(),
            isTrue,
            reason: 'test build $density $name',
          );
        }
        final legacy = (48 * scale).round();
        final adaptive = (108 * scale).round();
        expect(
          _read('$_testRes/mipmap-$density/ic_launcher.png').width,
          legacy,
        );
        for (final root in [_res, _testRes]) {
          for (final name in [
            'ic_launcher_foreground.png',
            'ic_launcher_monochrome.png',
          ]) {
            final image = _read('$root/mipmap-$density/$name');
            expect(image.width, adaptive, reason: '$root $density $name');
            _expectInsideSafeZone(image, '$root $density $name');
          }
        }
        expect(
          _differs(
            _read('$_res/mipmap-$density/ic_launcher.png'),
            _read('$_testRes/mipmap-$density/ic_launcher.png'),
          ),
          isTrue,
          reason: '$density test launcher should show the TEST badge',
        );
      });
    },
  );
}

bool _hasInk(Image image) {
  final step = math.max(1, image.width ~/ 32);
  for (var y = 0; y < image.height; y += step) {
    for (var x = 0; x < image.width; x += step) {
      final pixel = image.getPixel(x, y);
      if (getRed(pixel) < 0x40 &&
          getGreen(pixel) < 0x40 &&
          getBlue(pixel) < 0x30) {
        return true;
      }
    }
  }
  return false;
}

void _expectInsideSafeZone(Image image, String label) {
  final ink = _inkBounds(image);
  expect(ink.right, greaterThan(0), reason: '$label is empty');
  const safeFraction = 66.0 / 108.0;
  final margin = image.width * (1 - safeFraction) / 2;
  expect(ink.left, greaterThanOrEqualTo(margin.floor()), reason: label);
  expect(ink.top, greaterThanOrEqualTo(margin.floor()), reason: label);
  expect(
    ink.right,
    lessThanOrEqualTo((image.width - margin).ceil()),
    reason: label,
  );
  expect(
    ink.bottom,
    lessThanOrEqualTo((image.height - margin).ceil()),
    reason: label,
  );
}

bool _differs(Image a, Image b) {
  if (a.width != b.width || a.height != b.height) return true;
  for (var y = 0; y < a.height; y++) {
    for (var x = 0; x < a.width; x++) {
      final left = a.getPixel(x, y);
      final right = b.getPixel(x, y);
      if (getRed(left) != getRed(right) ||
          getGreen(left) != getGreen(right) ||
          getBlue(left) != getBlue(right) ||
          getAlpha(left) != getAlpha(right)) {
        return true;
      }
    }
  }
  return false;
}
