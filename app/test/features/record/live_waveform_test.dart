import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketscribe/features/record/live_waveform.dart';
import 'package:pocketscribe/theme/tokens.dart';

/// Drives [LiveWaveform] the way a screen does: a new level and seq per frame.
class _Host extends StatefulWidget {
  const _Host({super.key});

  @override
  State<_Host> createState() => HostState();
}

class HostState extends State<_Host> {
  double level = 0;
  int seq = 0;
  bool frozen = false;

  void frame(double l) => setState(() {
    level = l;
    seq++;
  });

  void rebuild() => setState(() {});

  void freeze(bool value) => setState(() => frozen = value);

  @override
  Widget build(BuildContext context) => Directionality(
    textDirection: TextDirection.ltr,
    child: Center(
      child: LiveWaveform(
        key: const Key('wave'),
        level: level,
        frozen: frozen,
        seq: seq,
        height: 44,
        barCount: 8,
        barWidth: 4,
        barSpacing: 3,
        minBarHeight: 4,
      ),
    ),
  );
}

void main() {
  final hostKey = GlobalKey<HostState>();

  Future<HostState> boot(WidgetTester tester) async {
    await tester.pumpWidget(_Host(key: hostKey));
    return hostKey.currentState!;
  }

  List<Container> bars(WidgetTester tester) => tester
      .widgetList<Container>(
        find.descendant(
          of: find.byKey(const Key('wave')),
          matching: find.byType(Container),
        ),
      )
      .toList();

  List<double> heights(WidgetTester tester) =>
      bars(tester).map((c) => c.constraints!.maxHeight).toList();

  testWidgets('starts as a row of minimum-height bars', (tester) async {
    await boot(tester);
    expect(heights(tester), List<double>.filled(8, 4));
    expect(
      tester.getSize(find.byKey(const Key('wave'))).height,
      44,
      reason: 'the widget owns its height',
    );
  });

  testWidgets('a new frame appends on the right, oldest first', (tester) async {
    final host = await boot(tester);
    host.frame(1.0);
    await tester.pump();
    host.frame(0.5);
    await tester.pump();
    final h = heights(tester);
    // 44 - 4 = 40 max; 4 + 0.5 * 36 = 22.
    expect(h.sublist(6), [40, 22]);
    expect(h.sublist(0, 6), everyElement(4.0));
  });

  testWidgets('the ring wraps after barCount frames', (tester) async {
    final host = await boot(tester);
    for (var i = 0; i < 10; i++) {
      host.frame(i.isEven ? 1.0 : 0.0);
      await tester.pump();
    }
    final h = heights(tester);
    expect(h, hasLength(8));
    expect(h.last, 4, reason: 'last frame was silence');
    expect(h[h.length - 2], 40);
  });

  testWidgets('heights stay inside min..height-4, even for bad levels', (
    tester,
  ) async {
    final host = await boot(tester);
    for (final l in [-1.0, 2.0, 0.3]) {
      host.frame(l);
      await tester.pump();
    }
    expect(heights(tester), everyElement(inInclusiveRange(4.0, 40.0)));
  });

  testWidgets('a rebuild without a new seq does not advance', (tester) async {
    final host = await boot(tester);
    host.frame(0.8);
    await tester.pump();
    final before = heights(tester);
    host
      ..level = 0.1
      ..rebuild();
    await tester.pump();
    expect(heights(tester), before);
  });

  testWidgets('frozen ignores frames and turns the bars grey', (tester) async {
    final host = await boot(tester);
    host.frame(0.9);
    await tester.pump();
    expect(
      bars(tester).map((c) => (c.decoration! as BoxDecoration).color).toSet(),
      {PsColors.accent},
    );

    host.freeze(true);
    await tester.pump();
    final frozen = heights(tester);
    host.frame(0.2);
    await tester.pump();
    expect(heights(tester), frozen);
    expect(
      bars(tester).map((c) => (c.decoration! as BoxDecoration).color).toSet(),
      {PsColors.line},
    );

    // Resuming does not append a bar for the frames missed while frozen.
    host.freeze(false);
    await tester.pump();
    expect(heights(tester), frozen);
  });
}
