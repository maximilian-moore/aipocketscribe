/// The tokens are copied from the dashboard, so the failure they are exposed
/// to is drift: someone nudges a hex value here, the two products stop matching,
/// and nobody notices because each one looks fine on its own.
///
/// So every colour is pinned literally, not just the memorable ones — a single
/// wrong digit in `muted` is exactly the bug this file exists to catch, and it
/// would pass any structural check. The warm-neutral test is a second net for a
/// different failure: a value that is a plausible grey but the wrong
/// temperature.
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketscribe/theme/tokens.dart';

/// Every colour token, against `dashboard/index.html`'s `:root` block.
const _expected = <String, (Color, Color)>{
  // name: (the token, what the dashboard says it is)
  'paper': (PsColors.paper, Color(0xFFF8F5F0)),
  'card': (PsColors.card, Color(0xFFFFFFFF)),
  'ink': (PsColors.ink, Color(0xFF14110D)),
  'muted': (PsColors.muted, Color(0xFF7D7365)),
  'muted2': (PsColors.muted2, Color(0xFFA1968A)),
  'line': (PsColors.line, Color(0xFFE6DED2)),
  'line2': (PsColors.line2, Color(0xFFF0EBE3)),
  'accent': (PsColors.accent, Color(0xFFFF5A1F)),
  'tint': (PsColors.tint, Color(0xFFFFF2EA)),
  'tintInk': (PsColors.tintInk, Color(0xFFC2410C)),
  'ok': (PsColors.ok, Color(0xFF1F9D55)),
  'danger': (PsColors.danger, Color(0xFFDC2626)),
  'dangerTint': (PsColors.dangerTint, Color(0xFFF3C9C9)),
  'chipBg': (PsColors.chipBg, Color(0xFFF5F1EA)),
  'chipInk': (PsColors.chipInk, Color(0xFF5C554B)),
  'dashed': (PsColors.dashed, Color(0xFFD9CDBB)),
  'headerBg': (PsColors.headerBg, Color(0xFFFBFAF8)),
  'avatarBg': (PsColors.avatarBg, Color(0xFFFFE4D6)),
  'categorySlate': (PsColors.categorySlate, Color(0xFF58636E)),
  'categoryOchre': (PsColors.categoryOchre, Color(0xFFB47B1B)),
  'categoryPlum': (PsColors.categoryPlum, Color(0xFF7C4D7A)),
};

void main() {
  test('accent is FF5A1F', () {
    expect(PsColors.accent, const Color(0xFFFF5A1F));
  });

  test('plum is the fifth category swatch', () {
    expect(categoryAccent('plum'), PsColors.categoryPlum);
  });

  test('every colour token matches the dashboard', () {
    _expected.forEach((name, pair) {
      final (token, dashboard) = pair;
      expect(token, dashboard, reason: '$name has drifted from the dashboard');
    });
  });

  test('paper is the warm off-white, not white and not grey', () {
    expect(PsColors.paper, isNot(const Color(0xFFFFFFFF)));
  });

  test('every neutral is warm — red >= green >= blue', () {
    // The one structural property of this palette: nothing in it is cool. If a
    // neutral's blue channel ever outruns its red, it will read blue-grey on a
    // warm ground and look like a bug even though every value is "a grey".
    const neutrals = <String>[
      'paper',
      'ink',
      'muted',
      'muted2',
      'line',
      'line2',
      'chipBg',
      'chipInk',
      'dashed',
      'headerBg',
    ];
    for (final name in neutrals) {
      final c = _expected[name]!.$1;
      final r = (c.r * 255).round();
      final g = (c.g * 255).round();
      final b = (c.b * 255).round();
      expect(
        r >= g && g >= b,
        isTrue,
        reason: '$name is not warm: rgb($r, $g, $b)',
      );
    }
  });

  test('radii are the three the design defines', () {
    expect(PsRadii.card, 18.0);
    expect(PsRadii.input, 12.0);
    expect(PsRadii.pill, 999.0);
  });

  test('shadows are warm-tinted, never neutral black', () {
    for (final shadow in [...PsShadows.card, ...PsShadows.lg]) {
      final c = shadow.color;
      final r = (c.r * 255).round();
      final b = (c.b * 255).round();
      expect(r > b, isTrue, reason: 'shadow colour $c is not warm');
    }
  });

  test('shadow geometry matches the design brief', () {
    // 0 3px 10px, and 0 10px 30px.
    expect(PsShadows.card.single.offset, const Offset(0, 3));
    expect(PsShadows.card.single.blurRadius, 10);
    expect(PsShadows.lg.single.offset, const Offset(0, 10));
    expect(PsShadows.lg.single.blurRadius, 30);
    // The primary button's glow: 0 5px 14px rgba(255,90,31,.28).
    expect(PsShadows.accentGlow.single.offset, const Offset(0, 5));
    expect(PsShadows.accentGlow.single.blurRadius, 14);
    expect(PsShadows.accentGlow.single.color, const Color(0x47FF5A1F));
  });

  test('the brand tile matches the dashboard, 14px at 44px', () {
    expect(PsSizes.brandTile, 44.0);
    expect(PsSizes.brandTileRadius, 14.0);
  });

  test('the touch target floor is 48dp', () {
    expect(PsSizes.minTouchTarget, 48.0);
  });
}
