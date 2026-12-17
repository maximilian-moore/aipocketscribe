/// The single [ThemeData] for the app, built from [PsColors] and friends.
///
/// Nothing outside `lib/theme/` should construct a colour, a radius or a text
/// style from raw values. Screens ask the theme, and the theme asks the tokens.
///
/// Dark mode is deliberately out of scope for v1 (design brief §2): the
/// dashboard has none, and inventing one for the app first would put the two
/// products out of step. What is avoided here is *blocking* it later — colours
/// come from a token file rather than being scattered through widgets, so a
/// dark palette is a second token set rather than a rewrite.
library;

import 'package:flutter/material.dart';

import 'tokens.dart';

/// Typography. Two families, and the split between them carries meaning:
/// Space Grotesk is prose — the user's own content — and IBM Plex Mono is the
/// system talking: metadata, timers, counts, filter pills, token strings.
///
/// **The fonts are bundled assets, not fetched at runtime.** MA-01 named the
/// `google_fonts` package, which downloads from `fonts.gstatic.com` on first
/// use; that is wrong here for three separate reasons, so the files are
/// committed under `assets/fonts/` and the package is not used:
///
/// 1. A release Android build has no way to fetch them. Flutter declares
///    `INTERNET` in the debug and profile manifests only, so a release APK
///    would silently render the whole app in Roboto.
/// 2. Both families would fall back to the *same* system face, which collapses
///    the sans/mono split the design leans on — the one thing that tells the
///    user's own words apart from the system's.
/// 3. PocketScribe is self-hosted by premise. An app that calls Google on
///    launch to draw its own labels is a poor fit for a product whose selling
///    point is that your recordings stay on your own box.
///
/// Space Grotesk is published only as a variable font, so weights come from the
/// `wght` axis via [FontVariation] rather than from separate files. `fontWeight`
/// is set alongside it so that fallback rendering and the semantics tree still
/// see the intended weight.
abstract final class PsType {
  static const String sansFamily = 'Space Grotesk';
  static const String monoFamily = 'IBM Plex Mono';

  /// Display / UI face.
  static TextStyle sans({
    double size = 15,
    FontWeight weight = FontWeight.w400,
    Color color = PsColors.ink,
    double? height,
    double? letterSpacing,
  }) => TextStyle(
    fontFamily: sansFamily,
    fontSize: size,
    fontWeight: weight,
    fontVariations: [FontVariation('wght', weight.value.toDouble())],
    color: color,
    height: height,
    letterSpacing: letterSpacing,
  );

  /// Machine-output face.
  static TextStyle mono({
    double size = 13,
    FontWeight weight = FontWeight.w400,
    Color color = PsColors.muted,
    double? height,
    double? letterSpacing,
  }) => TextStyle(
    fontFamily: monoFamily,
    fontSize: size,
    fontWeight: weight,
    color: color,
    height: height,
    letterSpacing: letterSpacing,
  );

  /// Headings tighten their tracking (design brief §2): -0.02em at heading
  /// sizes, -0.01em for the wordmark. Expressed in logical pixels, which is
  /// what Flutter's `letterSpacing` takes, so it scales with the font size.
  static double tracking(double size, {double em = -0.02}) => size * em;

  static TextStyle heading(double size, {Color color = PsColors.ink}) => sans(
    size: size,
    weight: FontWeight.w700,
    color: color,
    height: 1.2,
    letterSpacing: tracking(size),
  );

  /// The wordmark, which tightens less than a heading does.
  static TextStyle wordmark({double size = 18}) => sans(
    size: size,
    weight: FontWeight.w700,
    color: PsColors.ink,
    letterSpacing: tracking(size, em: -0.01),
  );

  /// Body copy: 15px on a 1.5 line height.
  static TextStyle body({Color color = PsColors.ink}) =>
      sans(size: 15, color: color, height: 1.5);

  static TextStyle label({Color color = PsColors.muted}) =>
      sans(size: 13, weight: FontWeight.w500, color: color);
}

ThemeData buildPsTheme() {
  const scheme = ColorScheme.light(
    primary: PsColors.accent,
    onPrimary: PsColors.onFill,
    secondary: PsColors.ink,
    onSecondary: PsColors.onFill,
    surface: PsColors.card,
    onSurface: PsColors.ink,
    error: PsColors.danger,
    onError: PsColors.onFill,
    outline: PsColors.line,
  );

  final base = ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: PsColors.paper,
    // Set on ThemeData rather than only on the slots below, so that EVERY
    // TextTheme slot and every Material widget that resolves one internally —
    // ListTile subtitles, NavigationBar labels, dialogs, pickers — gets the
    // product's face. Overriding a handful of slots by hand leaves the rest as
    // Roboto/San Francisco, which shows up as a second sans beside Space
    // Grotesk on about the fourth screen and reads as a rendering bug.
    fontFamily: PsType.sansFamily,
    // Material's default ripple is a cool grey and shows on warm paper.
    splashColor: PsColors.tint,
    highlightColor: PsColors.tint,
  );

  return base.copyWith(
    textTheme: base.textTheme.copyWith(
      displayLarge: PsType.heading(32),
      headlineMedium: PsType.heading(24),
      titleLarge: PsType.heading(18),
      titleMedium: PsType.sans(size: 16, weight: FontWeight.w600),
      bodyLarge: PsType.body(),
      bodyMedium: PsType.body(),
      bodySmall: PsType.sans(size: 13, color: PsColors.muted),
      labelLarge: PsType.label(),
      labelSmall: PsType.mono(size: 12),
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: PsColors.headerBg,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: PsType.wordmark(),
      iconTheme: const IconThemeData(color: PsColors.ink),
      // The header sits on a hairline rather than a shadow, matching the
      // dashboard's `line2` underline.
      shape: const Border(bottom: BorderSide(color: PsColors.line2)),
    ),
    cardTheme: CardThemeData(
      color: PsColors.card,
      surfaceTintColor: Colors.transparent,
      // Material's own elevation model cannot express the design's warm-tinted
      // shadow, so cards are flat here and anything that needs lifting uses
      // PsShadows through a DecoratedBox. See PsShadows in tokens.dart.
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(PsRadii.card),
      ),
    ),
    dividerTheme: const DividerThemeData(
      color: PsColors.line,
      thickness: 1,
      space: 1,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: PsColors.card,
      hintStyle: PsType.body(color: PsColors.muted2),
      labelStyle: PsType.label(),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(PsRadii.input),
        borderSide: const BorderSide(color: PsColors.line),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(PsRadii.input),
        borderSide: const BorderSide(color: PsColors.line),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(PsRadii.input),
        borderSide: const BorderSide(color: PsColors.accent, width: 2),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(PsRadii.input),
        borderSide: const BorderSide(color: PsColors.danger),
      ),
      focusedErrorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(PsRadii.input),
        borderSide: const BorderSide(color: PsColors.danger, width: 2),
      ),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: PsColors.card,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(PsRadii.card)),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: PsColors.ink,
      contentTextStyle: PsType.body(color: PsColors.onFill),
      actionTextColor: PsColors.accent,
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(PsRadii.input),
      ),
    ),
  );
}
