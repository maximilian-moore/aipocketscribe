/// MA-01's acceptance is "run the app; the background is the warm off-white,
/// not white and not grey, and nothing is blue anywhere". The half of that a
/// machine can check is checked here — the other half needs a real device.
library;

import 'package:cookie_jar/cookie_jar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketscribe/api/credentials.dart';
import 'package:pocketscribe/api/dio_client.dart';
import 'package:pocketscribe/app.dart';
import 'package:pocketscribe/features/auth/signin_controller.dart';
import 'package:pocketscribe/api/server_probe.dart';
import 'package:pocketscribe/theme/tokens.dart';

/// The app root reads its collaborators from providers, so a test has to supply
/// them. Nothing here reaches the network: the prober is a stub and the client
/// is never used, because these tests only look at the theme.
Widget _app() {
  final credentials = InMemoryCredentialStore();
  return ProviderScope(
    overrides: [
      credentialStoreProvider.overrideWithValue(credentials),
      clientFactoryProvider.overrideWithValue(
        (origin) => PsApiClient.create(
          origin: origin,
          credentials: credentials,
          cookies: CookieJar(),
        ),
      ),
      proberProvider.overrideWithValue(
        (origin) async => const ProbeResult(ProbeStatus.idle),
      ),
      deviceNamerProvider.overrideWithValue(() async => 'Test phone'),
    ],
    child: const PocketScribeApp(),
  );
}

void main() {
  testWidgets('the app comes up on warm paper', (tester) async {
    await tester.pumpWidget(_app());
    final theme = Theme.of(tester.element(find.byType(Scaffold)));
    expect(theme.scaffoldBackgroundColor, PsColors.paper);
  });

  testWidgets('nothing in the theme is blue', (tester) async {
    // The dashboard's screenshots still show an older blue accent, and the
    // brief warns against taking colours from them. This is the cheap guard:
    // the palette is warm, so no colour the theme hands out should have more
    // blue in it than red.
    await tester.pumpWidget(_app());
    final scheme = Theme.of(tester.element(find.byType(Scaffold))).colorScheme;
    for (final c in [
      scheme.primary,
      scheme.secondary,
      scheme.surface,
      scheme.outline,
    ]) {
      expect(
        c.b,
        lessThanOrEqualTo(c.r),
        reason: '$c is cooler than the palette allows',
      );
    }
  });

  testWidgets('the app uses the product typeface, not the system one', (
    tester,
  ) async {
    await tester.pumpWidget(_app());
    final theme = Theme.of(tester.element(find.byType(Scaffold)));
    // Every slot, not just the ones set by hand: a Material widget that
    // resolves its own slot internally would otherwise render in a second sans
    // face beside Space Grotesk.
    for (final style in [
      theme.textTheme.bodyMedium,
      theme.textTheme.titleSmall,
      theme.textTheme.labelMedium,
      theme.textTheme.headlineSmall,
    ]) {
      expect(style?.fontFamily, isNot(isNull));
      expect(style!.fontFamily, contains('Space Grotesk'));
    }
  });

  testWidgets('BL-015-T05 MaterialApp.title is AI PocketScribe', (
    tester,
  ) async {
    await tester.pumpWidget(_app());
    expect(
      tester.widget<MaterialApp>(find.byType(MaterialApp)).title,
      'AI PocketScribe',
    );
  });
}
