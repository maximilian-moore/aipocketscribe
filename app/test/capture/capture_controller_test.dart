/// The state machine, with no widgets involved.
///
/// The gesture model is the part of this product most able to go subtly wrong
/// in a way that costs somebody a recording — or records a room that was never
/// asked — so the rules are tested directly rather than through a button.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketscribe/audio/recorder.dart';
import 'package:pocketscribe/capture/capture_controller.dart';
import 'package:pocketscribe/db/database.dart';
import 'package:pocketscribe/db/tables.dart';

/// A recorder that records what was asked of it, and nothing else.
class FakeRecorder implements Recorder {
  final _frames = StreamController<Uint8List>.broadcast();
  final List<String> started = [];

  bool cancelled = false;
  bool stopped = false;
  bool paused = false;
  int _bytes = 0;

  /// Make the microphone refuse to open, the way a revoked permission or a
  /// call holding the mic does.
  Object? startThrows;

  /// Make the way down fail, after a real recording has been made.
  Object? stopThrows;

  /// Whether the user has allowed the microphone. False is a fresh install
  /// where nothing has asked yet, or a permission revoked from Settings.
  bool permitted = true;

  /// What `hasPermission` answers, when that should differ from whether the
  /// microphone actually opens. Null means "same as [permitted]".
  bool? permissionAnswer;

  /// Make the permission question itself fail, the way a platform channel that
  /// never answers does.
  Object? permissionThrows;

  /// How many times the permission was asked for.
  int permissionChecks = 0;

  /// Files that still exist. `cancel()` is what removes one.
  final Set<String> files = {};

  @override
  Stream<Uint8List> get frames => _frames.stream;

  @override
  bool get isRecording => started.isNotEmpty && !stopped && !paused;

  @override
  int get bytesWritten => _bytes;

  CaptureDiagnostics diagnosticsValue = CaptureDiagnostics.none;

  @override
  CaptureDiagnostics get diagnostics => diagnosticsValue;

  @override
  Future<bool> hasPermission() async {
    permissionChecks++;
    if (permissionThrows != null) throw permissionThrows!;
    // Defaults to tracking [permitted], but can be set apart from it: a phone
    // whose query lies is exactly the case worth testing.
    return permissionAnswer ?? permitted;
  }

  @override
  Future<void> start(String filePath) async {
    // Silently, exactly as the real one does: a capture that is still open
    // refuses a new one and says nothing about it. Modelling that matters —
    // a stub that cheerfully reopens can never show what a failure left
    // behind.
    if (isRecording) return;
    if (startThrows != null) throw startThrows!;
    // A real denial is not "the permission query said no". Android refuses to
    // open the microphone, and that refusal is what the app actually sees.
    // Modelling a denial as a false query answer while `start` quietly
    // succeeded is what let the app ship refusing to record on a phone whose
    // permission had been granted: the tests agreed with the bug.
    if (!permitted) throw StateError('AudioRecord: permission denied');
    started.add(filePath);
    files.add(filePath);
    stopped = false;
    cancelled = false;
  }

  /// Pretend some audio arrived.
  ///
  /// Zeros by default, which is a frame of digital silence — enough to prove
  /// that audio is *arriving*, which is what most of these tests are about.
  /// Pass [sound] for a frame with something in it: the two are not the same
  /// claim, and a phone can do the first without the second.
  void emit({int bytes = 32000, bool sound = false}) {
    _bytes += bytes;
    final frame = Uint8List(bytes);
    if (sound) {
      for (var i = 0; i < bytes; i++) {
        frame[i] = i.isEven ? 0x40 : 0xC0;
      }
    }
    _frames.add(frame);
  }

  /// Fail the capture the way a real one does: through the frame stream,
  /// after the microphone has already been opened.
  void fail(Object error) => _frames.addError(error);

  /// An error raised on the frame stream while `stop()` is in flight — a disk
  /// that fills as the recording is being closed, which is the window
  /// `_finish` has already read `_captureFailed` and not yet enqueued in.
  Object? failWhileStopping;

  @override
  Future<String?> stop() async {
    stopped = true;
    final late = failWhileStopping;
    if (late != null) {
      failWhileStopping = null;
      _frames.addError(late);
      // Let the listener run before the await in `_finish` completes.
      await Future<void>.delayed(Duration.zero);
    }
    if (stopThrows != null) throw stopThrows!;
    return started.isEmpty ? null : started.last;
  }

  /// An error raised on the frame stream from inside `pause()` or `resume()`.
  ///
  /// How the real recorder reports a microphone that was never delivering, or
  /// one that stopped answering: out of band, while the call itself returns
  /// normally.
  Object? failWhilePausing;

  @override
  Future<void> pause() async {
    paused = true;
    await _maybeFailInBand();
  }

  @override
  Future<void> resume() async {
    paused = false;
    await _maybeFailInBand();
  }

  Future<void> _maybeFailInBand() async {
    final error = failWhilePausing;
    if (error == null) return;
    failWhilePausing = null;
    _frames.addError(error);
    // Let the listener run before the caller's await completes.
    await Future<void>.delayed(Duration.zero);
  }

  @override
  Future<void> cancel() async {
    cancelled = true;
    stopped = true;
    files.clear();
  }

  @override
  Future<void> dispose() async => _frames.close();
}

/// A clock the test drives, so thresholds are exercised rather than waited on.
class FakeClock {
  DateTime _now = DateTime.utc(2026, 9, 3, 12);

  DateTime call() => _now;

  void advance(Duration d) => _now = _now.add(d);
}

late PsDatabase db;
late FakeRecorder recorder;
late FakeClock clock;
late CaptureController controller;
var _uidCounter = 0;

CaptureController _build() {
  recorder = FakeRecorder();
  clock = FakeClock();
  return CaptureController(
    recorder: recorder,
    outbox: db.localRecordingsDao,
    newUid: () => 'uid-${++_uidCounter}',
    pathFor: (uid) => '/tmp/$uid.pcm',
    now: clock.call,
  );
}

void main() {
  setUp(() {
    db = PsDatabase.memory();
    controller = _build();
  });
  tearDown(() async {
    controller.dispose();
    await db.close();
  });

  /// Hold past the engage threshold, which is how a quick note starts.
  Future<void> holdPast() async {
    await controller.pressDown();
    clock.advance(const Duration(milliseconds: 400));
    // The engage timer is real; let it fire.
    await Future<void>.delayed(const Duration(milliseconds: 350));
  }

  group('the tap path is the meeting path', () {
    test('release under 300ms opens the meeting consent path', () async {
      await controller.pressDown();
      clock.advance(const Duration(milliseconds: 120));
      await controller.release();
      expect(controller.state, CaptureState.consenting);
      expect(controller.value.mode, RecordingMode.meeting);
    });

    test('a meeting never enters recordingHeld', () async {
      await controller.pressDown();
      clock.advance(const Duration(milliseconds: 120));
      await controller.release();
      await controller.consentAgreed();
      expect(controller.state, CaptureState.recordingHandsFree);

      // And from there, a release does nothing at all: nobody is holding it.
      await controller.release();
      expect(controller.state, CaptureState.recordingHandsFree);
    });

    test('consent cancelled writes nothing to disk', () async {
      await controller.pressDown();
      clock.advance(const Duration(milliseconds: 100));
      await controller.release();
      await controller.consentCancelled();

      expect(controller.state, CaptureState.idle);
      expect(recorder.files, isEmpty, reason: 'no file may survive a cancel');
      expect(await db.localRecordingsDao.pendingCount(), 0);
    });

    test('consent agreed enters hands-free recording', () async {
      await controller.pressDown();
      clock.advance(const Duration(milliseconds: 100));
      await controller.release();
      await controller.consentAgreed();
      expect(controller.state, CaptureState.recordingHandsFree);
      expect(recorder.isRecording, isTrue);
    });

    test(
      'a consented meeting reaches the outbox with a consent stamp',
      () async {
        await controller.pressDown();
        clock.advance(const Duration(milliseconds: 100));
        await controller.release();
        await controller.consentAgreed();
        recorder.emit();
        clock.advance(const Duration(seconds: 30));
        await controller.stop();

        expect(controller.state, CaptureState.queued);
        final row = await db.localRecordingsDao.byUid(controller.value.uid!);
        expect(row!.mode, RecordingMode.meeting);
        expect(
          row.consentAt,
          isNotNull,
          reason: 'the DAO and the database both refuse it otherwise',
        );
      },
    );
  });

  group('the hold path is the quick note path', () {
    test('held past 300ms enters recordingHeld', () async {
      await holdPast();
      expect(controller.state, CaptureState.recordingHeld);
      expect(controller.value.mode, RecordingMode.quicknote);
    });

    test(
      'audio capture starts at press-down, not at the 300ms threshold',
      () async {
        // People start talking as they press. Waiting for the threshold would
        // throw away the beginning of the sentence.
        await controller.pressDown();
        expect(controller.state, CaptureState.armed);
        expect(
          recorder.started,
          hasLength(1),
          reason:
              'the microphone is already open while the gesture is unresolved',
        );
      },
    );

    test('the first 300ms of audio survives into a held recording', () async {
      await controller.pressDown();
      final pathAtPress = recorder.started.single;
      recorder.emit(); // audio arriving during the armed window
      final bytesBeforeEngage = recorder.bytesWritten;

      clock.advance(const Duration(milliseconds: 400));
      await Future<void>.delayed(const Duration(milliseconds: 350));
      expect(controller.state, CaptureState.recordingHeld);

      expect(
        recorder.started,
        hasLength(1),
        reason: 'engaging must not restart capture into a different file',
      );
      expect(recorder.started.single, pathAtPress);
      expect(recorder.bytesWritten, greaterThanOrEqualTo(bytesBeforeEngage));
    });

    test('release at 500ms is discarded as too short', () async {
      await controller.pressDown();
      clock.advance(const Duration(milliseconds: 400));
      await Future<void>.delayed(const Duration(milliseconds: 350));
      clock.advance(const Duration(milliseconds: 100)); // 500ms total
      await controller.release();

      expect(controller.state, CaptureState.idle);
      expect(controller.value.hint, 'Hold to record. Tap for a meeting.');
      expect(await db.localRecordingsDao.pendingCount(), 0);
      expect(recorder.files, isEmpty);
    });

    test('release at 500ms does NOT open the meeting path', () async {
      // An aborted hold opening a different mode than the one the user was in
      // is the worst possible surprise.
      await controller.pressDown();
      clock.advance(const Duration(milliseconds: 400));
      await Future<void>.delayed(const Duration(milliseconds: 350));
      clock.advance(const Duration(milliseconds: 100));
      await controller.release();
      expect(controller.state, isNot(CaptureState.consenting));
      expect(controller.value.mode, isNull);
    });

    test('a hold released past the minimum reaches queued', () async {
      await holdPast();
      recorder.emit();
      clock.advance(const Duration(seconds: 3));
      await controller.release();
      expect(controller.state, CaptureState.queued);
      final row = await db.localRecordingsDao.byUid(controller.value.uid!);
      expect(row!.mode, RecordingMode.quicknote);
      expect(row.consentAt, isNull, reason: 'a quick note needs no consent');
    });
  });

  group('cancelling', () {
    test('slide left past -80px cancels and deletes the file', () async {
      await holdPast();
      controller.slide(-90);
      await Future<void>.delayed(Duration.zero);
      expect(controller.state, CaptureState.idle);
      expect(recorder.cancelled, isTrue);
      expect(recorder.files, isEmpty);
    });

    test('cancel leaves no row in the outbox', () async {
      await holdPast();
      recorder.emit();
      controller.slide(-120);
      await Future<void>.delayed(Duration.zero);
      expect(await db.localRecordingsDao.pendingCount(), 0);
    });

    test('a slide that does not reach the threshold does not cancel', () async {
      await holdPast();
      controller.slide(-40);
      await Future<void>.delayed(Duration.zero);
      expect(controller.state, CaptureState.recordingHeld);
      expect(recorder.cancelled, isFalse);
    });
  });

  group('pause and resume', () {
    test('pause then resume keeps a single recording, not two', () async {
      await controller.pressDown();
      clock.advance(const Duration(milliseconds: 100));
      await controller.release();
      await controller.consentAgreed();
      // Two starts by design: the armed buffer from the press is discarded
      // when the gesture resolves to a tap, and the consented meeting opens a
      // fresh file. What must not happen is a third.
      final startsBeforePause = recorder.started.length;
      final path = recorder.started.last;

      await controller.pause();
      expect(controller.state, CaptureState.paused);
      await controller.resume();
      expect(controller.state, CaptureState.recordingHandsFree);

      expect(
        recorder.started,
        hasLength(startsBeforePause),
        reason: 'resuming must continue the same file, not open a second',
      );
      expect(recorder.started.last, path);
    });

    test('the timer keeps counting across a pause and resume', () async {
      await controller.pressDown();
      clock.advance(const Duration(milliseconds: 100));
      await controller.release();
      await controller.consentAgreed();

      await Future<void>.delayed(const Duration(milliseconds: 60));
      await controller.pause();
      final atPause = controller.value.elapsed;
      await Future<void>.delayed(const Duration(milliseconds: 60));
      await controller.resume();
      await Future<void>.delayed(const Duration(milliseconds: 60));
      await controller.stop();

      expect(
        controller.value.elapsed,
        greaterThanOrEqualTo(atPause),
        reason: 'a pause must not reset the count',
      );
    });

    test(
      'a clock that jumps backwards does not rewind the recording',
      () async {
        // `DateTime.now()` is a wall clock, and a wall clock is not monotonic:
        // an NTP correction after boot, or a user setting the date, moves it.
        // Uncorrected, a backwards jump mid-recording counts the timer down and
        // writes a negative `durationS` into the outbox — a row claiming a
        // recording that ran for minus four minutes.
        await controller.pressDown();
        clock.advance(const Duration(milliseconds: 100));
        await controller.release();
        await controller.consentAgreed();
        recorder.emit();

        clock.advance(const Duration(seconds: 30));
        final before = controller.elapsed;
        expect(before, greaterThanOrEqualTo(const Duration(seconds: 30)));

        clock.advance(const Duration(minutes: -4));
        expect(
          controller.elapsed,
          greaterThanOrEqualTo(before),
          reason: 'the count holds rather than running backwards',
        );

        await controller.stop();
        final row = (await db.localRecordingsDao.nextPending())!;
        expect(
          row.durationS,
          greaterThanOrEqualTo(0),
          reason: 'a negative duration is not a thing a recording can have',
        );
      },
    );

    test('stop from hands-free reaches queued', () async {
      await controller.pressDown();
      clock.advance(const Duration(milliseconds: 100));
      await controller.release();
      await controller.consentAgreed();
      recorder.emit();
      clock.advance(const Duration(seconds: 20));
      await controller.stop();
      expect(controller.state, CaptureState.queued);
    });

    test('stop from paused also reaches queued', () async {
      await controller.pressDown();
      clock.advance(const Duration(milliseconds: 100));
      await controller.release();
      await controller.consentAgreed();
      recorder.emit();
      await controller.pause();
      await controller.stop();
      expect(controller.state, CaptureState.queued);
    });
  });

  test('there is no transition into any locked state', () async {
    // Dropping the lock closed a consent hole: a locked quick note could be
    // set down and left running for an hour in a room nobody asked. There is
    // no state to reach, and nothing that keeps recording after release.
    expect(
      CaptureState.values.map((s) => s.name),
      isNot(contains(matches(RegExp('lock', caseSensitive: false)))),
    );

    await holdPast();
    recorder.emit();
    clock.advance(const Duration(seconds: 5));
    await controller.release();
    expect(
      controller.state,
      CaptureState.queued,
      reason: 'release always ends a held recording',
    );
    expect(recorder.isRecording, isFalse);
  });

  test('a second press while busy is ignored', () async {
    await holdPast();
    final path = recorder.started.single;
    await controller.pressDown();
    expect(recorder.started.single, path);
    expect(controller.state, CaptureState.recordingHeld);
  });

  test('the level meter follows the input, and resets when idle', () async {
    await holdPast();
    recorder.emit();
    await Future<void>.delayed(Duration.zero);
    expect(controller.value.level, inInclusiveRange(0, 1));

    clock.advance(const Duration(seconds: 3));
    await controller.release();
    expect(controller.value.level, 0);
  });

  group('a recorder that fails is never mistaken for one that works', () {
    test(
      'a microphone that will not open does not become an empty note',
      () async {
        // Permission revoked mid-session, or the mic held by a call. Without
        // this the button pulses, slide-to-cancel appears, and on release a row
        // with no audio in it is queued as though a note had been made.
        recorder.startThrows = Exception('microphone unavailable');
        await controller.pressDown();

        expect(controller.state, CaptureState.idle);
        expect(controller.value.error, isNotNull);
        expect(controller.value.hint, contains('microphone'));

        // And the hold threshold must not promote it behind our backs.
        clock.advance(const Duration(milliseconds: 400));
        await Future<void>.delayed(const Duration(milliseconds: 350));
        expect(controller.state, CaptureState.idle);
        expect(await db.localRecordingsDao.pendingCount(), 0);
      },
    );

    test(
      'a recorder that throws on the way down still queues the recording',
      () async {
        // The file is on disk either way (MA-ADR-08). Losing the row loses the
        // recording just as thoroughly as losing the file would.
        await holdPast();
        recorder.emit();
        clock.advance(const Duration(seconds: 4));
        recorder.stopThrows = Exception('the plugin fell over');

        await controller.release();

        expect(controller.state, CaptureState.queued);
        final row = await db.localRecordingsDao.byUid(controller.value.uid!);
        expect(row, isNotNull, reason: 'the audio on disk is still claimed');
        expect(
          controller.value.error,
          isNotNull,
          reason: 'and the failure is not hidden',
        );
      },
    );
  });

  group('a cancelled pointer', () {
    test('an armed gesture can be aborted before the hold threshold', () async {
      // A PointerCancelEvent — an OS edge swipe, an incoming call — arrives
      // here more often than not. It used to be a no-op, and the hold timer
      // then promoted the state to a recording nobody could stop.
      await controller.pressDown();
      expect(controller.state, CaptureState.armed);

      await controller.cancel();
      expect(controller.state, CaptureState.idle);

      clock.advance(const Duration(milliseconds: 400));
      await Future<void>.delayed(const Duration(milliseconds: 350));
      expect(
        controller.state,
        CaptureState.idle,
        reason: 'the hold timer must not resurrect a cancelled gesture',
      );
      expect(recorder.files, isEmpty);
      expect(await db.localRecordingsDao.pendingCount(), 0);
    });

    test('and the next press still works afterwards', () async {
      // The stuck state blocked every subsequent press through isBusy, so
      // this is the half that made it fatal rather than merely wrong.
      await controller.pressDown();
      await controller.cancel();

      await holdPast();
      expect(controller.state, CaptureState.recordingHeld);
    });
  });

  test('two teardowns in a row do not overlap', () async {
    // Tap to open the consent dialog, then cancel it before the tap's
    // discarded buffer has finished being torn down. The real recorder is not
    // safely reentrant, so the two cleanups must queue rather than race.
    await controller.pressDown();
    clock.advance(const Duration(milliseconds: 100));
    await controller.release();
    expect(controller.state, CaptureState.consenting);

    await controller.consentCancelled();
    await Future<void>.delayed(Duration.zero);

    expect(controller.state, CaptureState.idle);
    expect(recorder.files, isEmpty);

    // And the machine still works.
    await holdPast();
    expect(controller.state, CaptureState.recordingHeld);
  });

  test(
    'cancelling a consented meeting is deliberate, not accidental',
    () async {
      // Architecture §6 shows slide-left-to-cancel only out of recordingHeld. A
      // hands-free meeting has no pointer captured, so nothing in the UI can
      // reach this — but the API is public, and a future caller reaching for
      // cancel() instead of stop() would silently discard a recording somebody
      // consented to. Pinned so that becomes a failing test rather than a
      // surprise.
      await controller.pressDown();
      clock.advance(const Duration(milliseconds: 100));
      await controller.release();
      await controller.consentAgreed();
      recorder.emit();

      await controller.cancel();
      expect(controller.state, CaptureState.idle);
      expect(
        await db.localRecordingsDao.pendingCount(),
        0,
        reason: 'cancel discards a meeting outright — use stop() to keep one',
      );
    },
  );

  group('the microphone permission', () {
    // Nothing in the app asked for it. On a fresh install that made every
    // recording a recording of nothing: the file was created, the timer ran
    // off the wall clock, and the screen looked exactly like a working one.
    test('a refused microphone is a failure, not an empty note', () async {
      recorder.permitted = false;
      await holdPast();
      clock.advance(const Duration(seconds: 3));
      await controller.release();

      expect(controller.state, CaptureState.idle);
      expect(controller.value.error, isA<MicrophoneDenied>());
      expect(controller.value.hint, MicrophoneDenied.message);
      expect(await db.localRecordingsDao.pendingCount(), 0);
      expect(
        recorder.started,
        isEmpty,
        reason: 'the microphone must not be opened without permission',
      );
    });

    test('a refused microphone never reaches the consent dialog', () async {
      // The tap resolves into `consenting` only if the press before it opened
      // a microphone. Asking somebody to consent to a recording that cannot
      // happen is a dialog with nothing behind it.
      recorder.permitted = false;
      await controller.pressDown();
      clock.advance(const Duration(milliseconds: 100));
      await controller.release();

      expect(controller.state, CaptureState.idle);
      expect(controller.value.error, isA<MicrophoneDenied>());
      expect(recorder.started, isEmpty);
    });

    test('a microphone revoked mid-consent stops the meeting', () async {
      await controller.pressDown();
      clock.advance(const Duration(milliseconds: 100));
      await controller.release();
      expect(controller.state, CaptureState.consenting);

      // Revoked from Settings while the dialog was up.
      recorder.permitted = false;
      await controller.consentAgreed();

      expect(controller.state, CaptureState.idle);
      expect(controller.value.error, isA<MicrophoneDenied>());
      expect(
        await db.localRecordingsDao.pendingCount(),
        0,
        reason: 'a consented meeting that captured nothing is still nothing',
      );
    });

    test(
      'a permission answer of no does not veto a microphone that opens',
      () async {
        // The bug a tester hit: they granted the permission at launch and were
        // still told, on every press, to allow it in Settings. The query
        // answered false, and because that answer returned before `start` was
        // ever reached, the app refused to try the one thing that would have
        // worked.
        //
        // The query is advisory. Opening the microphone is the authoritative
        // test, and the OS is the real gate — a permission Android has not
        // granted makes `start` fail, which is the case below this one.
        recorder.permitted = true;
        recorder.permissionAnswer = false;
        await holdPast();
        clock.advance(const Duration(seconds: 3));
        recorder.emit();
        await controller.release();

        expect(controller.state, CaptureState.queued);
        expect(controller.value.error, isNull);
        expect(recorder.started, hasLength(1));
        expect(await db.localRecordingsDao.pendingCount(), 1);
      },
    );

    test(
      'a permission question that throws does not stop the attempt',
      () async {
        // Same rule. An unanswerable question is not a reason to refuse to open
        // a microphone that works — and if it does not work, the failure below
        // reports it.
        recorder.permissionThrows = StateError('the platform channel is gone');
        await holdPast();
        clock.advance(const Duration(seconds: 3));
        recorder.emit();
        await controller.release();

        expect(controller.state, CaptureState.queued);
        expect(recorder.started, hasLength(1));
      },
    );

    test('a microphone that will not open is still reported as denied', () async {
      // The wording matters: a query that said no *and* a start that failed is
      // a real denial, and Settings is where that gets fixed.
      recorder.permitted = false;
      await holdPast();
      expect(controller.state, CaptureState.idle);
      expect(controller.value.error, isA<MicrophoneDenied>());
      expect(controller.value.hint, MicrophoneDenied.message);
    });

    test('priming asks without reporting a refusal', () async {
      // Being told off for a permission you have not yet tried to use is
      // noise. The message belongs on the press that needs it.
      recorder.permitted = false;
      expect(await controller.primeMicrophone(), isFalse);
      expect(recorder.permissionChecks, 1);
      expect(controller.value.hint, isNull);
      expect(controller.state, CaptureState.idle);
    });

    test('a granted microphone records as before', () async {
      await holdPast();
      recorder.emit();
      clock.advance(const Duration(seconds: 3));
      await controller.release();
      expect(controller.state, CaptureState.queued);
      expect(recorder.started, hasLength(1));
    });
  });

  group('stop works for every recording on screen', () {
    test('stop ends a held quick note', () async {
      // The recording screen is up from the moment a hold engages, and its
      // Stop button used to do nothing at all for the whole of a quick note.
      await holdPast();
      recorder.emit();
      clock.advance(const Duration(seconds: 4));

      await controller.stop();
      expect(controller.state, CaptureState.queued);
      expect(await db.localRecordingsDao.pendingCount(), 1);

      final row = await db.localRecordingsDao.byUid(controller.value.uid!);
      expect(row!.mode, RecordingMode.quicknote);
      expect(row.durationS, 4);
    });

    test('a release after stop does not queue a second recording', () async {
      await holdPast();
      recorder.emit();
      clock.advance(const Duration(seconds: 4));
      await controller.stop();
      await controller.release();
      expect(await db.localRecordingsDao.pendingCount(), 1);
    });

    test('stop still does nothing before a recording has engaged', () async {
      await controller.pressDown();
      await controller.stop();
      expect(controller.state, CaptureState.armed);
      expect(await db.localRecordingsDao.pendingCount(), 0);
    });
  });

  group('a recording with nothing in it', () {
    test('is kept, so there is something left to look at', () async {
      // MA-23. This used to delete the file and queue nothing, and that is the
      // behaviour that left a tester with no way to find out what their
      // microphone was doing: every attempt erased itself. The row is written
      // instead, and says plainly what happened.
      await holdPast();
      final uid = controller.value.uid!;
      clock.advance(const Duration(seconds: 30));
      await controller.release();

      final row = await db.localRecordingsDao.byUid(uid);
      expect(row, isNotNull);
      expect(row!.bytesTotal, 0);
      expect(controller.value.hint, contains('No audio reached the app'));
    });

    test('does not open the processing screen', () async {
      // `queued` is what the shell watches to push the processing screen, and
      // that screen would poll the server for a uid it is never going to be
      // sent. A progress bar that can only wait for ever is a worse answer
      // than the hint.
      await holdPast();
      clock.advance(const Duration(seconds: 30));
      await controller.release();

      expect(controller.state, CaptureState.idle);
      expect(controller.value.uid, isNull);
    });

    test('is never uploaded, because there is nothing in it', () async {
      // Kept is not the same as sent. No retry will put audio into an empty
      // file, and a retryable row would sit at the head of the outbox blocking
      // every real recording behind it.
      await holdPast();
      final uid = controller.value.uid!;
      clock.advance(const Duration(seconds: 30));
      await controller.release();

      final row = await db.localRecordingsDao.byUid(uid);
      expect(row!.state, RecordingState.failed);
      expect(row.lastError, contains('no audio was captured'));
      expect(await db.localRecordingsDao.nextPending(), isNull);
    });

    test('keeps its file, because the file is the evidence', () async {
      await holdPast();
      clock.advance(const Duration(seconds: 30));
      await controller.release();

      expect(
        recorder.files,
        hasLength(1),
        reason: 'deleting it is what left nothing to diagnose',
      );
    });

    test('one frame of anything is enough to be a recording', () async {
      // The rule is "did any audio reach the disk", not "was any of it loud".
      // A recording made in a quiet room is still a recording, and refusing
      // one on a judgement about its contents would throw away the real thing
      // it was trying to protect.
      await holdPast();
      recorder.emit();
      clock.advance(const Duration(seconds: 30));
      await controller.release();

      expect(controller.state, CaptureState.queued);
      expect(await db.localRecordingsDao.pendingCount(), 1);
    });
  });

  group('digital silence is not the same as nothing', () {
    test('frames of zeros arrive, and are reported as silence', () async {
      // Android's own answer to a microphone the system will not let this app
      // hear: the stream opens, frames arrive at the usual rate, and every
      // sample in them is zero. Bytes climb, the file grows, and nothing in
      // the app notices until the server does.
      await holdPast();
      recorder.emit();
      await Future<void>.delayed(Duration.zero);

      expect(controller.value.capturedBytes, greaterThan(0));
      expect(
        controller.value.heardSound,
        isFalse,
        reason: 'bytes arriving is not the same as sound arriving',
      );
    });

    test('a single sample above zero settles the question', () async {
      await holdPast();
      recorder.emit(sound: true);
      await Future<void>.delayed(Duration.zero);

      expect(controller.value.heardSound, isTrue);
    });

    test('and it stays settled when the room goes quiet again', () async {
      // A pause between sentences is not a broken microphone. Once a
      // recording has heard something, it has heard something.
      await holdPast();
      recorder.emit(sound: true);
      await Future<void>.delayed(Duration.zero);
      recorder.emit();
      await Future<void>.delayed(Duration.zero);

      expect(controller.value.heardSound, isTrue);
    });

    test('a silent recording is still kept', () async {
      // Deliberately: this is a warning, not a veto. Telling silence apart
      // from a quiet room is a judgement, and getting it wrong would delete
      // the recording it was meant to protect.
      await holdPast();
      recorder.emit();
      clock.advance(const Duration(seconds: 30));
      await controller.release();

      expect(controller.state, CaptureState.queued);
    });
  });

  group('after a capture fails', () {
    test('the microphone is released, so the next press still works', () async {
      // `Recorder.start` refuses while a capture is still open, and refuses
      // quietly. A failure that left the recorder thinking it was recording
      // therefore turned the record button into a decoration for the rest of
      // the session: every later press opened nothing, raised nothing, and put
      // the recording screen up over a microphone nobody had asked for.
      await holdPast();
      recorder.fail(const MicrophoneSilent('processed, then plain PCM'));
      await Future<void>.delayed(Duration.zero);
      expect(controller.state, CaptureState.idle);
      expect(recorder.stopped, isTrue, reason: 'the microphone is closed');

      await holdPast();
      recorder.emit();
      clock.advance(const Duration(seconds: 3));
      await controller.release();

      expect(controller.state, CaptureState.queued);
      expect(recorder.started, hasLength(2));
    });

    test('an empty capture takes its empty file with it', () async {
      await holdPast();
      recorder.fail(const MicrophoneSilent('processed, then plain PCM'));
      await Future<void>.delayed(Duration.zero);

      expect(recorder.files, isEmpty);
    });

    test('audio already captured is kept, not deleted', () async {
      // Not every capture failure is a microphone that never opened. A disk
      // that fills at minute twenty arrives here too, and by then the file
      // holds twenty minutes of somebody's meeting. Deleting it would break
      // the one promise this app makes about recordings — MA-ADR-08's file is
      // the durable copy — at the moment it matters most. The upload worker's
      // orphan recovery is what picks it up afterwards.
      await holdPast();
      recorder.emit();
      await Future<void>.delayed(Duration.zero);
      recorder.fail(StateError('disk full'));
      await Future<void>.delayed(Duration.zero);

      expect(recorder.files, isNotEmpty);
      expect(recorder.stopped, isTrue, reason: 'the microphone still closes');
    });

    test('a failure while the microphone closes queues nothing', () async {
      // `_finish` reads the failure flag before it awaits `recorder.stop()`.
      // A failure landing inside that window used to sail past the check and
      // write an outbox row anyway — for a recording that had just reported
      // itself broken, and whose file its own teardown may have removed. An
      // upload that can only ever fail.
      await holdPast();
      recorder.emit();
      clock.advance(const Duration(seconds: 5));
      recorder.failWhileStopping = StateError('disk full');

      await controller.release();

      expect(await db.localRecordingsDao.pendingCount(), 0);
      expect(controller.state, CaptureState.idle);
    });
  });

  test('a microphone that goes silent does not end the recording', () async {
    // MA-23. The recorder reports silence on `diagnostics` and nothing else,
    // so a capture that hears nothing runs until the user stops it — and the
    // controller passes the observation through without acting on it.
    await holdPast();
    recorder.diagnosticsValue = const CaptureDiagnostics(
      openedWith: 'voiceRecognition (after mic)',
      noAudioReason: 'mic, then voiceRecognition',
    );
    clock.advance(const Duration(seconds: 5));
    await Future<void>.delayed(Duration.zero);

    expect(controller.state, CaptureState.recordingHeld);
    expect(controller.value.error, isNull);
    expect(controller.diagnostics.heardNothing, isTrue);
    expect(controller.diagnostics.openedWith, 'voiceRecognition (after mic)');
  });

  /// A microphone failure that arrives while pausing or resuming.
  ///
  /// The recorder reports these out of band, on the frame stream, while the
  /// call itself returns normally — so the line after the await used to
  /// overwrite the failure the controller had just recorded.
  group('a recorder that fails while pausing', () {
    /// A consented meeting, recording hands-free.
    Future<void> meetingUnderWay() async {
      await controller.pressDown();
      clock.advance(const Duration(milliseconds: 120));
      await controller.release();
      await controller.consentAgreed();
      expect(controller.state, CaptureState.recordingHandsFree);
    }

    test('a pause that fails does not leave a paused screen', () async {
      await meetingUnderWay();

      recorder.failWhilePausing = const MicrophoneUnresponsive('pause');
      await controller.pause();

      expect(
        controller.state,
        CaptureState.idle,
        reason:
            'the failure already ended this recording and said why; a paused '
            'screen here could be resumed into a microphone that is no '
            'longer open',
      );
      expect(controller.value.hint, MicrophoneUnresponsive.message);
    });

    test('a resume that fails does not put the screen back up', () async {
      await meetingUnderWay();
      await controller.pause();
      expect(controller.state, CaptureState.paused);

      recorder.failWhilePausing = const MicrophoneUnresponsive('resume');
      await controller.resume();

      expect(controller.state, CaptureState.idle);
      expect(controller.value.hint, MicrophoneUnresponsive.message);
    });
  });
}
