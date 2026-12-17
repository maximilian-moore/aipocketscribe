import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketscribe/audio/recorder.dart';
import 'package:pocketscribe/capture/capture_controller.dart';
import 'package:pocketscribe/db/database.dart';
import 'package:pocketscribe/features/record/record_button.dart';
import 'package:pocketscribe/theme/theme.dart';
import 'package:pocketscribe/theme/tokens.dart';

class StubRecorder implements Recorder {
  final _frames = StreamController<Uint8List>.broadcast();
  final List<String> started = [];
  bool cancelled = false;

  @override
  Stream<Uint8List> get frames => _frames.stream;
  @override
  bool get isRecording => started.isNotEmpty && !cancelled;
  @override
  int get bytesWritten => 64000;

  @override
  CaptureDiagnostics get diagnostics => CaptureDiagnostics.none;
  @override
  Future<bool> hasPermission() async => true;
  @override
  Future<void> start(String filePath) async {
    started.add(filePath);
    // Mirrors the real recorder: starting is what makes it live again. Without
    // this the stub stays "cancelled" for the rest of its life, and a second
    // capture in the same test looks like it never began.
    cancelled = false;
  }

  @override
  Future<String?> stop() async => started.isEmpty ? null : started.last;
  @override
  Future<void> pause() async {}
  @override
  Future<void> resume() async {}
  @override
  Future<void> cancel() async => cancelled = true;
  @override
  Future<void> dispose() async => _frames.close();
}

late PsDatabase db;
late Recorder recorder;
late StubRecorder stub;
late CaptureController controller;
var _uid = 0;

/// Records whether the consent gate was reached, and answers it.
class _Consent {
  _Consent(this.answer);
  final bool answer;
  int asked = 0;

  Future<bool> call() async {
    asked++;
    return answer;
  }
}

Widget _host(_Consent consent) => MaterialApp(
  theme: buildPsTheme(),
  home: Scaffold(
    body: Center(
      child: ConsentAsker(
        ask: consent.call,
        child: RecordAction(controller: controller),
      ),
    ),
  ),
);

/// Let the gesture's queued work finish, and the frames it causes.
///
/// A pointer handler cannot await, so a release schedules work that outlives
/// the event: the controller's queue first, then the button's continuation
/// that reaches the consent gate. Explicit pumps rather than `pumpAndSettle`,
/// which does not terminate here — the record button animates continuously
/// while a recording is live, so "no frames scheduled" is a state it never
/// reaches.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

/// Builds the fixture **inside the test body**, not in `setUp`.
///
/// That is load-bearing rather than stylistic. `setUp` runs outside the async
/// zone `testWidgets` creates, so a `StreamController` — or any future — made
/// there is driven by a zone `tester.pump` never advances. The symptom is
/// brutal: cancelling the recorder's frame subscription simply never
/// completes, so the capture controller stalls mid-transition and every test
/// hangs, while the same code works perfectly on a device.
void _boot(WidgetTester tester) {
  db = PsDatabase.memory();
  recorder = StubRecorder();
  stub = recorder as StubRecorder;
  controller = CaptureController(
    recorder: recorder,
    outbox: db.localRecordingsDao,
    newUid: () => 'uid-${++_uid}',
    pathFor: (uid) => '/tmp/$uid.pcm',
  );
  addTearDown(() async {
    controller.dispose();
    await db.close();
  });
}

void main() {
  testWidgets('long press shows the slide-to-cancel label', (tester) async {
    // The one escape target, and it has to be reachable without lifting the
    // finger — so it appears while the press is still down.
    _boot(tester);
    final consent = _Consent(false);
    await tester.pumpWidget(_host(consent));
    expect(find.byKey(const Key('record.slideToCancel')), findsNothing);

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(RecordAction)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const Key('record.slideToCancel')), findsOneWidget);
    expect(find.text('slide to cancel'), findsOneWidget);

    await gesture.up();
    await _settle(tester);
  });

  testWidgets('the cancel label turns danger as the finger approaches', (
    tester,
  ) async {
    // The outcome has to be obvious before it happens, not after.
    _boot(tester);
    final consent = _Consent(false);
    await tester.pumpWidget(_host(consent));
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(RecordAction)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    Color labelColour() =>
        tester.widget<Text>(find.text('slide to cancel')).style!.color!;

    expect(labelColour(), PsColors.muted);

    await gesture.moveBy(const Offset(-60, 0));
    await tester.pump();
    expect(
      labelColour(),
      PsColors.danger,
      reason: 'close enough that the next few pixels will discard it',
    );

    await gesture.up();
    await _settle(tester);
  });

  testWidgets('a tap does not start recording before consent is given', (
    tester,
  ) async {
    // The whole reason tap is the meeting gesture: an accidental tap must cost
    // a dismissed dialog, never a stray recording of a room nobody asked.
    _boot(tester);
    final consent = _Consent(false);
    await tester.pumpWidget(_host(consent));

    await tester.tap(find.byType(RecordAction));
    await _settle(tester);

    expect(consent.asked, 1, reason: 'the gate was reached');
    expect(controller.state, CaptureState.idle);
    expect(
      stub.isRecording,
      isFalse,
      reason: 'nothing is capturing after a refused consent',
    );
    expect(await db.localRecordingsDao.pendingCount(), 0);
  });

  testWidgets('agreeing to consent is what starts the meeting', (tester) async {
    _boot(tester);
    final consent = _Consent(true);
    await tester.pumpWidget(_host(consent));

    await tester.tap(find.byType(RecordAction));
    await _settle(tester);

    expect(consent.asked, 1);
    expect(controller.state, CaptureState.recordingHandsFree);
    expect(stub.isRecording, isTrue);
  });

  testWidgets('sliding left past the threshold discards the recording', (
    tester,
  ) async {
    _boot(tester);
    final consent = _Consent(false);
    await tester.pumpWidget(_host(consent));
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(RecordAction)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(controller.state, CaptureState.recordingHeld);

    await gesture.moveBy(const Offset(-120, 0));
    await _settle(tester);

    expect(controller.state, CaptureState.idle);
    expect(stub.cancelled, isTrue);
    expect(await db.localRecordingsDao.pendingCount(), 0);
    expect(
      consent.asked,
      0,
      reason: 'a cancelled hold must never fall into the meeting flow',
    );
  });

  testWidgets('a hold released too soon gives a hint, not a note', (
    tester,
  ) async {
    _boot(tester);
    final consent = _Consent(false);
    await tester.pumpWidget(_host(consent));
    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(RecordAction)),
    );
    // Past the engage threshold, under the one-second minimum.
    await tester.pump(const Duration(milliseconds: 400));
    await gesture.up();
    await _settle(tester);

    expect(controller.value.hint, 'Hold to record. Tap for a meeting.');
    expect(await db.localRecordingsDao.pendingCount(), 0);
    expect(
      consent.asked,
      0,
      reason: 'an aborted hold must not open a different mode',
    );
  });

  testWidgets('the button announces itself and what its gestures do', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    _boot(tester);
    final consent = _Consent(false);
    await tester.pumpWidget(_host(consent));
    expect(find.bySemanticsLabel('Record'), findsOneWidget);
    handle.dispose();
  });
}
