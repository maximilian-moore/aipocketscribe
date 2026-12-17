/// The design tokens, copied from the dashboard's `:root` block
/// (`dashboard/index.html`, lines 12-19) via `docs/MOBILE_APP_DESIGN_BRIEF.md`
/// §2.
///
/// These values are copied, not chosen. The phone app and the browser
/// dashboard are one product to the person using them, and a colour that
/// drifts here shows up as two products that look almost the same — which
/// reads as a mistake rather than as a family. `test/theme/tokens_test.dart`
/// pins the ones most likely to drift.
///
/// The palette is warm throughout. There is no cool grey in it: if a neutral
/// looks blue-ish, it is wrong.
library;

import 'package:flutter/material.dart';

/// Every colour in the product. Nothing outside this class may define one.
abstract final class PsColors {
  /// App background. Warm off-white — never pure white, never grey.
  static const paper = Color(0xFFF8F5F0);

  /// Card and sheet surfaces.
  static const card = Color(0xFFFFFFFF);

  /// Primary text, the brand mark tile, the default button fill.
  static const ink = Color(0xFF14110D);

  /// Secondary text and labels.
  static const muted = Color(0xFF7D7365);

  /// Tertiary text, placeholders, disabled icons.
  static const muted2 = Color(0xFFA1968A);

  /// Borders and dividers.
  static const line = Color(0xFFE6DED2);

  /// Subtle dividers, such as the app bar underline.
  static const line2 = Color(0xFFF0EBE3);

  /// The brand orange. Primary actions, record, focus rings, links.
  static const accent = Color(0xFFFF5A1F);

  /// Accent-tinted background for pills and badges.
  static const tint = Color(0xFFFFF2EA);

  /// Text on [tint].
  static const tintInk = Color(0xFFC2410C);

  /// Success, and a completed to-do.
  static const ok = Color(0xFF1F9D55);

  /// Destructive actions and errors.
  static const danger = Color(0xFFDC2626);

  /// Border of a destructive button.
  static const dangerTint = Color(0xFFF3C9C9);

  /// Tag chip background.
  static const chipBg = Color(0xFFF5F1EA);

  /// Tag chip text.
  static const chipInk = Color(0xFF5C554B);

  /// Dashed placeholder borders, used by empty states.
  static const dashed = Color(0xFFD9CDBB);

  /// App bar background.
  static const headerBg = Color(0xFFFBFAF8);

  /// The avatar circle.
  static const avatarBg = Color(0xFFFFE4D6);

  /// White text, for use on [ink], [accent] and [danger] fills.
  static const onFill = Color(0xFFFFFFFF);

  /// Category swatches from the approved BL-013 mockup.
  ///
  /// Sage and terracotta are [ok] and [tintInk]. Slate, ochre, and plum had no
  /// token yet; they are copied from the dashboard so the phone paints the
  /// same dots. Slate and plum are accent dots, not surface neutrals.
  static const categorySlate = Color(0xFF58636E);
  static const categoryOchre = Color(0xFFB47B1B);
  static const categoryPlum = Color(0xFF7C4D7A);
}

/// The dot drawn on a category chip. Unknown keys fall back to the chip ink
/// so a future color still renders as a tag rather than as an error.
Color categoryAccent(String colorKey) => switch (colorKey) {
  'sage' => PsColors.ok,
  'terracotta' => PsColors.tintInk,
  'slate' => PsColors.categorySlate,
  'ochre' => PsColors.categoryOchre,
  'plum' => PsColors.categoryPlum,
  _ => PsColors.chipInk,
};

/// Corner radii. Everything in the product is one of these three.
abstract final class PsRadii {
  /// Cards and sheets.
  static const double card = 18.0;

  /// Buttons, chips, filter pills. Large enough to always render as a pill.
  static const double pill = 999.0;

  /// Text fields.
  static const double input = 12.0;
}

/// Elevation.
///
/// Every shadow here is tinted warm (`rgb(60, 48, 36)`), never neutral black.
/// A black shadow on this paper reads as grey and drags the whole palette cold,
/// which is the single easiest way to make the app stop looking like the
/// dashboard.
abstract final class PsShadows {
  /// Resting cards: `0 3px 10px rgba(60,48,36,.06)`.
  static const List<BoxShadow> card = [
    BoxShadow(color: Color(0x0F3C3024), blurRadius: 10, offset: Offset(0, 3)),
  ];

  /// Sheets, modals, the raised record button:
  /// `0 10px 30px rgba(60,48,36,.14)`.
  static const List<BoxShadow> lg = [
    BoxShadow(color: Color(0x243C3024), blurRadius: 30, offset: Offset(0, 10)),
  ];

  /// The accent glow a primary button carries:
  /// `0 5px 14px rgba(255,90,31,.28)`.
  static const List<BoxShadow> accentGlow = [
    BoxShadow(color: Color(0x47FF5A1F), blurRadius: 14, offset: Offset(0, 5)),
  ];
}

/// Spacing and sizing constants that more than one screen depends on.
abstract final class PsSizes {
  /// Minimum touch target, everywhere — including tag chips and to-do
  /// checkboxes, which are the two the design brief calls out because they are
  /// the two most often built too small.
  static const double minTouchTarget = 48.0;

  /// The brand mark tile on the sign-in card.
  static const double brandTile = 44.0;

  /// Corner radius of the brand tile — the dashboard's own 14px at 44px, which
  /// is the 28-30% the design brief describes. Copied, like everything else in
  /// this file, rather than recomputed from the percentage.
  static const double brandTileRadius = 14.0;
}
