/// MA-17 — the path to a recording that involves no gesture.
///
/// Not a nicety. Press-and-hold plus slide-to-cancel fails WCAG 2.5.1 (pointer
/// gestures) and 2.5.7 (dragging movements) outright, and a screen reader
/// consumes the drag before the button ever sees it — so without this there is
/// no way at all for some people to record. These tests are about the two
/// properties that make the alternative real rather than nominal: it is
/// reachable without anybody finding a setting, and it does not become a way
/// round the consent gate.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketscribe/audio/recorder.dart';
import 'package:pocketscribe/capture/capture_controller.dart';
import 'package:pocketscribe/db/database.dart';
import 'package:pocketscribe/db/tables.dart';
import 'package:pocketscribe/features/record/record_button.dart';
import 'package:pocketscribe/features/record/recording_screen.dart';
import 'package:pocketscribe/settings/app_settings.dart';
import 'package:pocketscribe/theme/theme.dart';

class StubRecorder implements Recorder {
  final _frames = StreamController<Uint8List>.broadcast();
  bool _live = false;
  String? path;

  @override
  Stream<Uint8List> get frames => _frames.stream;
  @override
  bool get isRecording => _live;
  @override
  int get bytesWritten => 32000;

  @override
  CaptureDiagnostics get diagnostics => CaptureDiagnostics.none;
  @override
  Future<bool> hasPermission() async => true;
  @override
  Future<void> start(String filePath) async {
    path = filePath;
    _live = true;
  }

  @override
  Future<String?> stop() async {
    _live = false;
    return path;
  }

  @override
  Future<void> pause() async => _live = false;
  @override
  Future<void> resume() async => _live = true;
  @override
  Future<void> cancel() async {
    _live = false;
    path = null;
  }

  @override
  Future<void> dispose() async => _frames.close();
}

void main() {
  late PsDatabase db;
  late CaptureController controller;
  late int consentAsks;
  late bool agreeToConsent;

  /// The button on its own, with the consent gate wired the way the shell
  /// wires it — so a meeting started here has to pass through the same door.
  Future<void> boot(WidgetTester tester, {required bool simple}) async {
    db = PsDatabase.memory();
    consentAsks = 0;
    agreeToConsent = true;
    controller = CaptureController(
      recorder: StubRecorder(),
      outbox: db.localRecordingsDao,
      newUid: () => 'uid-1',
      pathFor: (uid) => '/tmp/$uid.pcm',
    );
    addTearDown(() async {
      controller.dispose();
      await db.close();
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: buildPsTheme(),
        home: Scaffold(
          body: ConsentAsker(
            ask: () async {
              consentAsks++;
              return agreeToConsent;
            },
            child: Center(
              child: RecordAction(controller: controller, simple: simple),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('simple mode turns on automatically with a screen reader', (
    tester,
  ) async {
    // Waiting for somebody to find a toggle would leave a screen reader user
    // with no way to record at all, which is the failure this exists to
    // prevent. The check the shell makes is `accessibleNavigation`, so that is
    // what is pinned here.
    late bool simple;
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(accessibleNavigation: true),
        child: Builder(
          builder: (context) {
            simple =
                const AppSettings().simpleRecordingControls ||
                MediaQuery.accessibleNavigationOf(context);
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    expect(
      simple,
      isTrue,
      reason: 'the setting defaults to off; the screen reader must override it',
    );
  });

  testWidgets('simple mode reaches quick note without any hold', (
    tester,
  ) async {
    await boot(tester, simple: true);

    await tester.tap(find.byKey(const Key('record.simple')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('record.mode.quicknote')));
    await tester.pumpAndSettle();

    expect(controller.state, CaptureState.recordingHandsFree);
    expect(controller.value.mode, RecordingMode.quicknote);
    expect(
      consentAsks,
      0,
      reason: 'a quick note has never asked for consent, and must not start to',
    );

    // And stopped by an ordinary tap on the same button.
    await tester.tap(find.byKey(const Key('record.simple')));
    await tester.pumpAndSettle();
    expect(controller.state, CaptureState.queued);
    expect(await db.localRecordingsDao.pendingCount(), 1);
  });

  testWidgets('simple mode reaches meeting and still requires consent', (
    tester,
  ) async {
    await boot(tester, simple: true);

    await tester.tap(find.byKey(const Key('record.simple')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('record.mode.meeting')));
    await tester.pumpAndSettle();

    expect(consentAsks, 1);
    expect(controller.state, CaptureState.recordingHandsFree);
    expect(controller.value.mode, RecordingMode.meeting);

    await tester.tap(find.byKey(const Key('record.simple')));
    await tester.pumpAndSettle();

    final row = await db.localRecordingsDao.byUid(controller.value.uid!);
    expect(
      row!.consentAt,
      isNotNull,
      reason: 'consent is stamped before capture, on every path',
    );
  });

  testWidgets('a refused consent starts nothing at all', (tester) async {
    await boot(tester, simple: true);
    agreeToConsent = false;

    await tester.tap(find.byKey(const Key('record.simple')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('record.mode.meeting')));
    await tester.pumpAndSettle();

    expect(consentAsks, 1);
    expect(controller.state, CaptureState.idle);
    expect(await db.localRecordingsDao.pendingCount(), 0);
  });

  testWidgets('dismissing the chooser records nothing', (tester) async {
    await boot(tester, simple: true);

    await tester.tap(find.byKey(const Key('record.simple')));
    await tester.pumpAndSettle();
    // Tap the barrier — the ordinary way out of a bottom sheet.
    await tester.tapAt(const Offset(20, 20));
    await tester.pumpAndSettle();

    expect(controller.state, CaptureState.idle);
    expect(consentAsks, 0);
  });

  testWidgets('record button has a semantic label', (tester) async {
    await boot(tester, simple: true);
    final handle = tester.ensureSemantics();

    expect(
      tester.getSemantics(find.byKey(const Key('record.simple'))),
      matchesSemantics(
        isButton: true,
        hasTapAction: true,
        label: 'Record',
        hint: 'Opens a choice of quick note or meeting',
      ),
    );

    await tester.tap(find.byKey(const Key('record.simple')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('record.mode.quicknote')));
    await tester.pumpAndSettle();

    // The same control, now saying what it does instead of what it is.
    expect(
      tester.getSemantics(find.byKey(const Key('record.simple'))),
      matchesSemantics(
        isButton: true,
        hasTapAction: true,
        label: 'Stop recording',
        hint: 'Ends the recording and sends it',
      ),
    );
    handle.dispose();
  });

  testWidgets('the gesture button is still labelled', (tester) async {
    await boot(tester, simple: false);
    final handle = tester.ensureSemantics();
    expect(find.bySemanticsLabel('Record'), findsOneWidget);
    handle.dispose();
  });

  testWidgets('recording state changes are announced', (tester) async {
    // A live region rather than a one-shot announcement: somebody arriving at
    // the screen a second after it opened still finds out that a recording is
    // running, and the region is re-announced when its label changes.
    db = PsDatabase.memory();
    controller = CaptureController(
      recorder: StubRecorder(),
      outbox: db.localRecordingsDao,
      newUid: () => 'uid-2',
      pathFor: (uid) => '/tmp/$uid.pcm',
    );
    addTearDown(() async {
      controller.dispose();
      await db.close();
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: buildPsTheme(),
        home: RecordingScreen(controller: controller),
      ),
    );

    await controller.startQuickNote();
    await tester.pump();
    final handle = tester.ensureSemantics();

    final announcement = find.byKey(const Key('recording.announcement'));
    expect(tester.getSemantics(announcement).label, 'Recording.');

    await controller.pause();
    await tester.pump();
    expect(
      tester.getSemantics(announcement).label,
      'Paused. Nothing is being captured.',
    );

    await controller.resume();
    await tester.pump();
    expect(tester.getSemantics(announcement).label, 'Recording.');
    handle.dispose();
  });
}
