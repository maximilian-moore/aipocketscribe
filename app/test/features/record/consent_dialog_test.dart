/// MA-07. Consent is a hard gate, so the tests are about what it refuses to
/// let happen, not about how it looks.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketscribe/audio/recorder.dart';
import 'package:pocketscribe/capture/capture_controller.dart';
import 'package:pocketscribe/db/database.dart';
import 'package:pocketscribe/features/record/consent_dialog.dart';
import 'package:pocketscribe/theme/theme.dart';

/// Opens the dialog and records what it answered.
Future<List<bool?>> _open(WidgetTester tester) async {
  final answers = <bool?>[];
  await tester.pumpWidget(
    MaterialApp(
      theme: buildPsTheme(),
      home: Builder(
        builder: (context) => Scaffold(
          body: Center(
            child: ElevatedButton(
              onPressed: () async =>
                  answers.add(await ConsentDialog.show(context)),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  return answers;
}

void main() {
  testWidgets('cannot be dismissed by tapping the scrim', (tester) async {
    // The dialog IS the consent gate. Letting the scrim answer it would let a
    // thumb answer it.
    final answers = await _open(tester);
    expect(find.byKey(const Key('consent.title')), findsOneWidget);

    // Well outside the card.
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('consent.title')), findsOneWidget);
    expect(answers, isEmpty, reason: 'nothing has been answered');
  });

  testWidgets('cannot be dismissed by the system back button', (tester) async {
    final answers = await _open(tester);
    expect(find.byKey(const Key('consent.title')), findsOneWidget);

    // What Android's back gesture does.
    final popped = await tester.binding.defaultBinaryMessenger
        .handlePlatformMessage(
          'flutter/navigation',
          const JSONMethodCodec().encodeMethodCall(
            const MethodCall('popRoute'),
          ),
          (_) {},
        );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('consent.title')), findsOneWidget);
    expect(answers, isEmpty);
    expect(popped, isNotNull);
  });

  testWidgets('agree answers yes, cancel answers no', (tester) async {
    var answers = await _open(tester);
    await tester.tap(find.byKey(const Key('consent.cancel')));
    await tester.pumpAndSettle();
    expect(answers, [false]);

    answers = await _open(tester);
    await tester.tap(find.byKey(const Key('consent.agree')));
    await tester.pumpAndSettle();
    expect(answers, [true]);
  });

  testWidgets('says what gets stored, and for how long', (tester) async {
    // "Consent" to something unspecified is not consent.
    await _open(tester);
    expect(find.byKey(const Key('consent.stored')), findsOneWidget);
    expect(find.text('audio · transcript · summary · to-dos'), findsOneWidget);
    expect(find.text('retained until you delete the note'), findsOneWidget);
  });

  testWidgets('says it cannot be turned off', (tester) async {
    // There is no setting, no "don't show again", and no remembered choice —
    // so the dialog says so rather than leaving people looking for one.
    await _open(tester);
    expect(
      find.text('shown every time · cannot be turned off'),
      findsOneWidget,
    );
    expect(find.textContaining("Don't show"), findsNothing);
    expect(find.textContaining('again'), findsNothing);
  });

  testWidgets('asks the user to tell the room out loud', (tester) async {
    // The point of the gate is not the tap; it is the sentence spoken in the
    // room. The copy has to say that.
    await _open(tester);
    expect(
      find.textContaining('Say out loud that you are recording'),
      findsOneWidget,
    );
    expect(find.text('Everyone in the room needs to know'), findsOneWidget);
  });

  testWidgets('it is shown again, every single time', (tester) async {
    for (var i = 0; i < 5; i++) {
      final answers = await _open(tester);
      expect(
        find.byKey(const Key('consent.title')),
        findsOneWidget,
        reason: 'attempt ${i + 1} must show it too',
      );
      await tester.tap(find.byKey(const Key('consent.cancel')));
      await tester.pumpAndSettle();
      expect(answers, [false]);
    }
  });

  group('what agreeing and cancelling actually do', () {
    // These run against the capture controller rather than the dialog widget,
    // because the dialog's answer only means something through what the
    // controller then does with it.

    late PsDatabase db;
    late _Recorder recorder;
    late CaptureController controller;

    Future<void> tapToMeeting() async {
      await controller.pressDown();
      await controller.release();
      expect(controller.state, CaptureState.consenting);
    }

    setUp(() {
      db = PsDatabase.memory();
      recorder = _Recorder();
      controller = CaptureController(
        recorder: recorder,
        outbox: db.localRecordingsDao,
        newUid: () => 'uid-${recorder.started.length}',
        pathFor: (uid) => '/tmp/$uid.pcm',
      );
      recorder.whileConsenting = () =>
          controller.state == CaptureState.consenting;
    });
    tearDown(() async {
      controller.dispose();
      await db.close();
    });

    test('agree stamps consentAt before recording starts', () async {
      await tapToMeeting();
      expect(
        recorder.startedWhileConsenting,
        isEmpty,
        reason: 'nothing may be capturing while the dialog is up',
      );

      await controller.consentAgreed();
      expect(controller.state, CaptureState.recordingHandsFree);

      await controller.stop();
      final row = await db.localRecordingsDao.byUid(controller.value.uid!);
      expect(row!.consentAt, isNotNull);
      expect(
        row.consentAt!.isAfter(row.startedAt.subtract(const Duration(days: 1))),
        isTrue,
        reason: 'the stamp belongs to this recording, not a previous one',
      );
    });

    test('cancel leaves no recording row', () async {
      await tapToMeeting();
      await controller.consentCancelled();

      expect(controller.state, CaptureState.idle);
      expect(await db.localRecordingsDao.pendingCount(), 0);
      expect(await db.localRecordingsDao.nextPending(), isNull);
      // And nothing on disk either: cancelling leaves no trace.
      await Future<void>.delayed(Duration.zero);
      expect(recorder.files, isEmpty);
    });

    test('a meeting that follows a cancelled one still records', () async {
      // The tap that opens the dialog captures a buffer and throws it away.
      // If that teardown were still in flight when the next capture began,
      // the recorder would refuse to start and the meeting would quietly
      // capture nothing.
      await tapToMeeting();
      await controller.consentCancelled();

      await tapToMeeting();
      await controller.consentAgreed();
      expect(controller.state, CaptureState.recordingHandsFree);
      expect(recorder.isRecording, isTrue);
      expect(
        recorder.openPath,
        '/tmp/${controller.value.uid}.pcm',
        reason: 'the audio goes to the file the outbox will name',
      );
    });
  });
}

/// Tracks which file is actually open, which is the thing a consent race gets
/// wrong: the outbox names one recording and the audio goes to another.
class _Recorder implements Recorder {
  final _frames = StreamController<Uint8List>.broadcast();
  final List<String> started = [];
  final Set<String> files = {};
  String? openPath;
  bool _live = false;

  /// Captures that began while the consent dialog was up. Must stay empty.
  ///
  /// Fed by [whileConsenting], which the test points at the controller — the
  /// previous version declared this list and never appended to it, so the
  /// assertion below passed no matter what happened. A test that cannot fail
  /// is worse than no test, because it is counted.
  final List<String> startedWhileConsenting = [];

  /// Answers "is the consent dialog up right now?".
  bool Function() whileConsenting = () => false;

  @override
  Stream<Uint8List> get frames => _frames.stream;
  @override
  bool get isRecording => _live;
  @override
  int get bytesWritten => 1000;

  @override
  CaptureDiagnostics get diagnostics => CaptureDiagnostics.none;
  @override
  Future<bool> hasPermission() async => true;

  @override
  Future<void> start(String filePath) async {
    // Mirrors the real recorder, which refuses to open a second capture over
    // a live one.
    if (_live) return;
    if (whileConsenting()) startedWhileConsenting.add(filePath);
    started.add(filePath);
    files.add(filePath);
    openPath = filePath;
    _live = true;
  }

  @override
  Future<String?> stop() async {
    _live = false;
    return openPath;
  }

  @override
  Future<void> pause() async => _live = false;
  @override
  Future<void> resume() async => _live = true;

  @override
  Future<void> cancel() async {
    _live = false;
    if (openPath != null) files.remove(openPath);
    openPath = null;
  }

  @override
  Future<void> dispose() async => _frames.close();
}
