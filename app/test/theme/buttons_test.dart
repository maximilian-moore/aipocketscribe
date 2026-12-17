import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketscribe/theme/buttons.dart';
import 'package:pocketscribe/theme/theme.dart';
import 'package:pocketscribe/theme/tokens.dart';

Widget _host(Widget child, {double textScale = 1.0}) => MaterialApp(
  theme: buildPsTheme(),
  home: MediaQuery(
    data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
    child: Scaffold(body: Center(child: child)),
  ),
);

/// The [Material] that actually paints a button's fill — the innermost one,
/// since the surrounding Scaffold also renders Materials.
Material _fillOf(WidgetTester tester, Type buttonType) =>
    tester.widget<Material>(
      find
          .descendant(
            of: find.byType(buttonType),
            matching: find.byType(Material),
          )
          .last,
    );

/// The [Container] carrying a button's border.
BoxDecoration _decorationOf(WidgetTester tester, Type buttonType) {
  final container = tester.widget<Container>(
    find
        .descendant(
          of: find.byType(buttonType),
          matching: find.byType(Container),
        )
        .last,
  );
  return container.decoration! as BoxDecoration;
}

List<BoxShadow> _shadowsOf(WidgetTester tester, Type buttonType) {
  final shell = tester.widget<DecoratedBox>(
    find
        .descendant(
          of: find.byType(buttonType),
          matching: find.byType(DecoratedBox),
        )
        .first,
  );
  return (shell.decoration as BoxDecoration).boxShadow ?? const [];
}

double? _opacityOf(WidgetTester tester, Type buttonType) {
  final matches = find.descendant(
    of: find.byType(buttonType),
    matching: find.byType(Opacity),
  );
  if (matches.evaluate().isEmpty) return null;
  return tester.widget<Opacity>(matches.first).opacity;
}

void main() {
  testWidgets('primary button renders accent background', (tester) async {
    await tester.pumpWidget(
      _host(PsPrimaryButton(label: 'Sign in', onPressed: () {})),
    );
    expect(_fillOf(tester, PsPrimaryButton).color, PsColors.accent);
  });

  testWidgets('primary button carries the accent glow', (tester) async {
    await tester.pumpWidget(
      _host(PsPrimaryButton(label: 'Sign in', onPressed: () {})),
    );
    final shadows = _shadowsOf(tester, PsPrimaryButton);
    expect(shadows, isNotEmpty);
    // The glow is the accent, not a neutral drop shadow.
    expect(shadows.first.color.r, greaterThan(shadows.first.color.b));
  });

  testWidgets('a disabled primary button drops its glow and fades', (
    tester,
  ) async {
    // A button that still glows but does nothing reads as broken rather than
    // as unavailable. It keeps its own colour, faded — recolouring every level
    // to one grey erases the hierarchy exactly when someone is trying to work
    // out why nothing is happening.
    await tester.pumpWidget(
      _host(const PsPrimaryButton(label: 'Sign in', onPressed: null)),
    );
    expect(_shadowsOf(tester, PsPrimaryButton), isEmpty);
    expect(_opacityOf(tester, PsPrimaryButton), lessThan(1.0));
    expect(_fillOf(tester, PsPrimaryButton).color, PsColors.accent);
  });

  testWidgets('an enabled button is not faded', (tester) async {
    await tester.pumpWidget(
      _host(PsPrimaryButton(label: 'Sign in', onPressed: () {})),
    );
    expect(_opacityOf(tester, PsPrimaryButton), isNull);
  });

  testWidgets('every level stays distinguishable when disabled', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        const Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            PsPrimaryButton(label: 'A', onPressed: null),
            PsDefaultButton(label: 'B', onPressed: null),
            PsGhostButton(label: 'C', onPressed: null),
            PsDangerButton(label: 'D', onPressed: null),
          ],
        ),
      ),
    );
    expect(_fillOf(tester, PsPrimaryButton).color, PsColors.accent);
    expect(_fillOf(tester, PsDefaultButton).color, PsColors.ink);
    expect(
      _decorationOf(tester, PsGhostButton).border!.top.color,
      PsColors.line,
    );
    expect(
      _decorationOf(tester, PsDangerButton).border!.top.color,
      PsColors.dangerTint,
    );
  });

  testWidgets('ghost button has a line border', (tester) async {
    await tester.pumpWidget(
      _host(PsGhostButton(label: 'Cancel', onPressed: () {})),
    );
    final border = _decorationOf(tester, PsGhostButton).border!;
    expect(border.top.color, PsColors.line);
    expect(_fillOf(tester, PsGhostButton).color, Colors.transparent);
  });

  testWidgets('default button fills with ink', (tester) async {
    await tester.pumpWidget(
      _host(PsDefaultButton(label: 'Back to library', onPressed: () {})),
    );
    expect(_fillOf(tester, PsDefaultButton).color, PsColors.ink);
  });

  testWidgets('danger button is outlined, not filled red', (tester) async {
    // Destructive actions are reachable without being the loudest thing on the
    // screen, so they get chosen on purpose rather than by reflex.
    await tester.pumpWidget(
      _host(PsDangerButton(label: 'Delete', onPressed: () {})),
    );
    expect(_fillOf(tester, PsDangerButton).color, Colors.transparent);
    expect(
      _decorationOf(tester, PsDangerButton).border!.top.color,
      PsColors.dangerTint,
    );
  });

  testWidgets('every button clears the 48dp touch target', (tester) async {
    await tester.pumpWidget(
      _host(
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            PsPrimaryButton(label: 'A', onPressed: () {}),
            PsDefaultButton(label: 'B', onPressed: () {}),
            PsGhostButton(label: 'C', onPressed: () {}),
            PsDangerButton(label: 'D', onPressed: () {}),
          ],
        ),
      ),
    );
    for (final type in [
      PsPrimaryButton,
      PsDefaultButton,
      PsGhostButton,
      PsDangerButton,
    ]) {
      expect(
        tester.getSize(find.byType(type)).height,
        greaterThanOrEqualTo(PsSizes.minTouchTarget),
        reason: '$type is below the 48dp touch target',
      );
    }
  });

  testWidgets('a null onPressed makes a button inert', (tester) async {
    var taps = 0;
    await tester.pumpWidget(
      _host(
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const PsPrimaryButton(label: 'Disabled', onPressed: null),
            PsGhostButton(label: 'Enabled', onPressed: () => taps++),
          ],
        ),
      ),
    );
    await tester.tap(find.text('Disabled'));
    await tester.tap(find.text('Enabled'));
    await tester.pump();
    expect(taps, 1);
  });

  testWidgets('a button reports itself to a screen reader', (tester) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      _host(PsPrimaryButton(label: 'Sign in', onPressed: () {})),
    );
    expect(
      tester.getSemantics(find.byType(PsPrimaryButton)),
      matchesSemantics(
        label: 'Sign in',
        isButton: true,
        isEnabled: true,
        hasEnabledState: true,
        hasTapAction: true,
      ),
    );
    handle.dispose();
  });

  testWidgets('a disabled button says it is disabled, not just silent', (
    tester,
  ) async {
    // An InkWell with a null onTap emits no button node at all, so without an
    // explicit Semantics node a disabled button is announced as ordinary
    // static text — the user cannot tell there is a control there, let alone
    // an unavailable one.
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(
      _host(const PsPrimaryButton(label: 'Sign in', onPressed: null)),
    );
    expect(
      tester.getSemantics(find.byType(PsPrimaryButton)),
      matchesSemantics(
        label: 'Sign in',
        isButton: true,
        isEnabled: false,
        hasEnabledState: true,
      ),
    );
    handle.dispose();
  });

  testWidgets('a label is not truncated at large text scales', (tester) async {
    // Ellipsizing turns "Delete note" into "Del…", which is an action nobody
    // can identify. The button grows instead.
    await tester.pumpWidget(
      _host(
        SizedBox(
          width: 160,
          child: PsDangerButton(label: 'Delete note', onPressed: () {}),
        ),
        textScale: 2.0,
      ),
    );
    final text = tester.widget<Text>(find.text('Delete note'));
    expect(text.style?.overflow, isNot(TextOverflow.ellipsis));
    expect(text.maxLines, greaterThan(1));
    expect(tester.takeException(), isNull);
  });
}
