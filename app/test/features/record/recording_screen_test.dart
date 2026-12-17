import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketscribe/audio/recorder.dart';
import 'package:pocketscribe/capture/capture_controller.dart';
import 'package:pocketscribe/db/database.dart';
import 'package:pocketscribe/features/record/live_waveform.dart';
import 'package:pocketscribe/features/record/recording_screen.dart';
import 'package:pocketscribe/theme/theme.dart';
import 'package:pocketscribe/theme/tokens.dart';

/// A recorder that does nothing but stay live, so the screen has a recording
/// to draw.
class StubRecorder implements Recorder {
  final _frames = StreamController<Uint8List>.broadcast();
  bool _live = false;
  String? path;

  @override
  Stream<Uint8List> get frames => _frames.stream;
  @override
  bool get isRecording => _live;
  @override
  int get bytesWritten => _written;

  CaptureDiagnostics diagnosticsValue = CaptureDiagnostics.none;

  @override
  CaptureDiagnostics get diagnostics => diagnosticsValue;
  int _written = 0;
  @override
  Future<bool> hasPermission() async => true;
  @override
  Future<void> start(String filePath) async {
    if (_live) return;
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

  /// Emits one frame at roughly [level] of full scale, so a test can put real
  /// content in the waveform. A ribbon of nothing but zeros looks identical
  /// whether it is frozen or scrolling, which is how a freeze test ends up
  /// unable to fail.
  void emit(double level) {
    const samples = 320;
    final amplitude = (level.clamp(0, 1) * 32767).round();
    final bytes = Uint8List(samples * 2);
    final view = ByteData.view(bytes.buffer);
    for (var i = 0; i < samples; i++) {
      // Alternating sign, so the mean absolute value is the amplitude itself
      // rather than something a DC offset moved.
      view.setInt16(i * 2, i.isEven ? amplitude : -amplitude, Endian.little);
    }
    _written += bytes.length;
    _frames.add(bytes);
  }
}

void main() {
  late PsDatabase db;
  late StubRecorder recorder;
  late CaptureController controller;

  /// Everything is built inside the test body: objects created in `setUp` live
  /// outside the async zone `testWidgets` creates, and futures made there are
  /// driven by a zone `tester.pump` never advances.
  /// A clock the test moves, so the elapsed timer can be checked without
  /// waiting out real seconds.
  var clock = DateTime.utc(2026, 9, 3, 12);

  Future<void> boot(
    WidgetTester tester, {
    bool meeting = true,
    bool showDiagnostics = false,
  }) async {
    db = PsDatabase.memory();
    recorder = StubRecorder();
    clock = DateTime.utc(2026, 9, 3, 12);
    controller = CaptureController(
      recorder: recorder,
      outbox: db.localRecordingsDao,
      newUid: () => 'uid-1',
      pathFor: (uid) => '/tmp/$uid.pcm',
      now: () => clock,
    );
    addTearDown(() async {
      controller.dispose();
      await db.close();
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: buildPsTheme(),
        home: RecordingScreen(
          controller: controller,
          showDiagnostics: showDiagnostics,
        ),
      ),
    );

    if (meeting) {
      await controller.pressDown();
      await controller.release();
      await controller.consentAgreed();
      await tester.pump();
    }
  }

  List<double> waveformBars(WidgetTester tester) => tester
      .widgetList<Container>(
        find.descendant(
          of: find.byKey(const Key('recording.waveform')),
          matching: find.byType(Container),
        ),
      )
      .map((c) => (c.constraints?.maxHeight ?? 0))
      .toList();

  testWidgets('says when the transcript is written, rather than faking one', (
    tester,
  ) async {
    // MA-28. The panel here used to poll for a live transcript of a recording
    // the server had not been sent yet, and showed an empty box for the whole
    // take. One sentence that is true beats a live feature wired to nothing.
    await boot(tester);

    expect(find.byKey(const Key('recording.transcriptLater')), findsOneWidget);
    expect(find.textContaining('written when you stop'), findsOneWidget);
  });

  testWidgets('the header does not claim to be streaming', (tester) async {
    // It said "streaming to server · large-v3" over a phone that uploads
    // nothing until the recording stops.
    await boot(tester);

    final header = tester
        .widget<Text>(find.byKey(const Key('recording.header')))
        .data!;
    expect(header, 'recording');
    expect(header, isNot(contains('streaming')));
  });

  testWidgets('paused state stops the waveform animation', (tester) async {
    await boot(tester);

    // Real levels first. The ribbon has to hold something distinguishable
    // before "it did not move" is a claim worth making: a ring of forty-eight
    // zeros reads the same frozen or scrolling, so this test passed with the
    // freeze deleted until the frames below were added.
    for (final level in [0.9, 0.2, 0.8, 0.3, 0.7]) {
      recorder.emit(level);
      await tester.pump();
    }
    final moving = waveformBars(tester);
    expect(
      moving.toSet().length,
      greaterThan(1),
      reason: 'the ribbon must hold varied levels for a freeze to be visible',
    );

    await controller.pause();
    await tester.pump();
    final frozen = waveformBars(tester);

    // Frames keep arriving in a real app; the ribbon must not move anyway.
    recorder.emit(0.95);
    await tester.pump(const Duration(milliseconds: 300));
    recorder.emit(0.15);
    await tester.pump(const Duration(milliseconds: 300));
    expect(waveformBars(tester), frozen);
  });

  testWidgets('the waveform does not scroll when no audio is arriving', (
    tester,
  ) async {
    // The clock ticks four times a second whether or not the microphone is
    // producing anything. Appending the last level on those ticks paints a
    // steady scrolling ribbon over a dead microphone — which is exactly the
    // reassurance the self-driven timer exists to withhold.
    await boot(tester);
    for (final level in [0.9, 0.2, 0.8]) {
      recorder.emit(level);
      await tester.pump();
    }
    final atStall = waveformBars(tester);

    // Two seconds of ticker rebuilds and not one frame.
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }

    expect(
      waveformBars(tester),
      atStall,
      reason: 'a rebuild that carried no new audio must not advance the ribbon',
    );
  });

  testWidgets('paused state announces that nothing is being captured', (
    tester,
  ) async {
    // Colour alone does not reach a screen reader, and a paused recording that
    // looks live is the failure this screen has to avoid.
    await boot(tester);
    await controller.pause();
    await tester.pump();

    expect(find.byKey(const Key('recording.pausedNotice')), findsOneWidget);
    expect(find.text('nothing is being captured right now'), findsOneWidget);
    expect(
      tester.widget<Text>(find.byKey(const Key('recording.header'))).data,
      contains('the microphone is closed'),
    );
  });

  testWidgets('timer keeps counting across a pause and resume without '
      'resetting', (tester) async {
    await boot(tester);

    String shown() =>
        tester.widget<Text>(find.byKey(const Key('recording.elapsed'))).data!;

    // Twelve seconds of recording.
    clock = clock.add(const Duration(seconds: 12));
    await tester.pump(const Duration(milliseconds: 300));
    expect(shown(), '00:12');

    await controller.pause();
    await tester.pump();
    final atPause = shown();
    expect(atPause, '00:12');

    // Five minutes of being paused must not count.
    clock = clock.add(const Duration(minutes: 5));
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      shown(),
      atPause,
      reason: 'a pause holds the count rather than letting it run on',
    );

    await controller.resume();
    clock = clock.add(const Duration(seconds: 8));
    await tester.pump(const Duration(milliseconds: 300));
    expect(
      shown(),
      '00:20',
      reason:
          'resuming continues the same count rather than starting a new one',
    );
  });

  testWidgets('stop hands the recording on', (tester) async {
    String? finished;
    db = PsDatabase.memory();
    recorder = StubRecorder();
    controller = CaptureController(
      recorder: recorder,
      outbox: db.localRecordingsDao,
      newUid: () => 'uid-9',
      pathFor: (uid) => '/tmp/$uid.pcm',
    );
    addTearDown(() async {
      controller.dispose();
      await db.close();
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: buildPsTheme(),
        home: RecordingScreen(
          controller: controller,
          onFinished: (uid) => finished = uid,
        ),
      ),
    );
    await controller.pressDown();
    await controller.release();
    await controller.consentAgreed();
    // A recording no microphone contributed a byte to is not handed on at
    // all, so a test that means to exercise handing one on has to record
    // something.
    recorder.emit(0.6);
    await tester.pump();

    await tester.tap(find.byKey(const Key('recording.stop')));
    await tester.pump();
    await tester.pump();

    expect(finished, 'uid-9');
  });

  group('capture diagnostics', () {
    testWidgets('are absent unless asked for', (tester) async {
      await boot(tester);
      recorder.emit(0.5);
      await tester.pump();

      expect(find.byKey(const Key('recording.diagnostics')), findsNothing);
    });

    testWidgets('say what the microphone is doing', (tester) async {
      // "It didn't work" and "src mic · 0 KB · lvl 0.00" are very different
      // bug reports, and only one of them can be acted on.
      await boot(tester, showDiagnostics: true);
      recorder.diagnosticsValue = const CaptureDiagnostics(openedWith: 'mic');
      recorder.emit(0.8);
      // Twice: a frame reaches the controller's listener in a microtask, so
      // the first pump renders the state from before it arrived.
      await tester.pump();
      await tester.pump();

      final line = tester
          .widget<Text>(find.byKey(const Key('recording.diagnostics')))
          .data!;
      expect(line, contains('src mic'));
      expect(line, contains('KB'));
      expect(line, contains('lvl'));
      expect(line, contains('peak'));
    });

    testWidgets('a peak survives the room going quiet', (tester) async {
      // The live level falls back to zero within a tenth of a second, so
      // without a peak there is nothing left on screen to say the microphone
      // ever heard anything.
      await boot(tester, showDiagnostics: true);
      recorder.emit(0.9);
      await tester.pump();
      await tester.pump();
      for (var i = 0; i < 60; i++) {
        recorder.emit(0);
      }
      await tester.pump();
      await tester.pump();

      final line = tester
          .widget<Text>(find.byKey(const Key('recording.diagnostics')))
          .data!;
      expect(line, isNot(contains('peak 0.00')));
    });

    testWidgets('a silent microphone is noted, not alarmed about', (
      tester,
    ) async {
      // MA-23. This was a red strip that arrived two seconds in, over a
      // recording the app was about to end. It is now a note about what has
      // happened so far, on a recording that carries on.
      await boot(tester, showDiagnostics: true);
      recorder.diagnosticsValue = const CaptureDiagnostics(
        openedWith: 'voiceRecognition (after mic)',
        noAudioReason: 'mic, then voiceRecognition',
      );
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.byKey(const Key('recording.noAudioNote')), findsOneWidget);
      expect(find.textContaining('no audio yet'), findsOneWidget);
      expect(
        controller.state,
        CaptureState.recordingHandsFree,
        reason: 'and the recording is still running',
      );
    });

    testWidgets('the note goes when audio arrives', (tester) async {
      await boot(tester, showDiagnostics: true);
      recorder.diagnosticsValue = const CaptureDiagnostics(
        noAudioReason: 'mic, then voiceRecognition',
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const Key('recording.noAudioNote')), findsOneWidget);

      recorder.diagnosticsValue = const CaptureDiagnostics(openedWith: 'mic');
      recorder.emit(0.4);
      await tester.pump();
      await tester.pump();

      expect(find.byKey(const Key('recording.noAudioNote')), findsNothing);
    });
  });

  testWidgets('a held quick note gets a Stop that works', (tester) async {
    // The screen appears the moment a hold engages, and for the whole of a
    // quick note its only two controls did nothing: `stop()` ignored
    // `recordingHeld`, and pausing a press has no meaning. A button that does
    // nothing is worse than no button.
    await boot(tester, meeting: false);
    await controller.pressDown();
    await tester.pump(const Duration(milliseconds: 400));
    expect(controller.state, CaptureState.recordingHeld);

    expect(find.byKey(const Key('recording.pause')), findsNothing);

    recorder.emit(0.6);
    clock = clock.add(const Duration(seconds: 4));
    await tester.tap(find.byKey(const Key('recording.stop')));
    await tester.pump();
    await tester.pump();

    expect(controller.state, CaptureState.queued);
    expect(await db.localRecordingsDao.pendingCount(), 1);
  });

  testWidgets('a meeting keeps its Pause button', (tester) async {
    await boot(tester);
    expect(find.byKey(const Key('recording.pause')), findsOneWidget);
  });

  testWidgets('a recording that never starts takes the screen with it', (
    tester,
  ) async {
    // A microphone that will not open leaves the controller idle. Without an
    // exit the screen simply stayed up, counting off the wall clock over a
    // microphone that had never been opened — the exact illusion this screen
    // exists to prevent.
    var aborted = 0;
    db = PsDatabase.memory();
    recorder = StubRecorder();
    controller = CaptureController(
      recorder: recorder,
      outbox: db.localRecordingsDao,
      newUid: () => 'uid-x',
      pathFor: (uid) => '/tmp/$uid.pcm',
    );
    addTearDown(() async {
      controller.dispose();
      await db.close();
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: buildPsTheme(),
        home: RecordingScreen(
          controller: controller,
          onAborted: () => aborted++,
        ),
      ),
    );

    await controller.pressDown();
    await controller.release();
    await controller.consentAgreed();
    await tester.pump();
    expect(aborted, 0);

    await controller.cancel();
    await tester.pump();
    expect(aborted, 1);

    // And only once, whatever the controller does afterwards.
    await controller.pressDown();
    await controller.release();
    await tester.pump();
    expect(aborted, 1);
  });

  testWidgets('BL-006-T09 the meeting waveform is a LiveWaveform that reacts '
      'to speech, freezes grey when paused, and ignores ticks', (tester) async {
    await boot(tester);

    final wave = find.byKey(const Key('recording.waveform'));
    expect(wave, findsOneWidget);
    expect(tester.widget(wave), isA<LiveWaveform>());
    expect(waveformBars(tester), hasLength(40));
    expect(waveformBars(tester), everyElement(4.0), reason: 'silence is 4px');

    // Full scale reaches the 64px ceiling, never more.
    // The frame is delivered on a microtask; the rebuild lands next pump.
    Future<void> frame(double level) async {
      recorder.emit(level);
      await tester.pump();
      await tester.pump();
    }

    await frame(1.0);
    expect(waveformBars(tester).last, closeTo(64, 0.01));

    // Conversational speech, RMS 0.018 (about -34.9 dBFS).
    await frame(0.018);
    final speech = waveformBars(tester).last;
    expect(speech, greaterThanOrEqualTo(30));
    expect(waveformBars(tester), everyElement(inInclusiveRange(4.0, 64.0)));

    // No new frames: ticker rebuilds alone do not advance the ribbon.
    final seq = controller.value.frameSeq;
    final still = waveformBars(tester);
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 250));
    }
    expect(controller.value.frameSeq, seq);
    expect(waveformBars(tester), still);

    await controller.pause();
    await tester.pump();
    final colours = tester
        .widgetList<Container>(
          find.descendant(of: wave, matching: find.byType(Container)),
        )
        .map((c) => (c.decoration! as BoxDecoration).color)
        .toSet();
    expect(colours, {PsColors.line});
    final frozen = waveformBars(tester);
    await frame(0.9);
    expect(waveformBars(tester), frozen);
  });
}
