/// [PsRecorder] against a microphone a test can misbehave on purpose.
///
/// This class had no tests at all, which is how the bug a real phone found got
/// past the suite: everything above it was tested against a `Recorder` stub
/// that always worked, and the one place that actually opens a microphone —
/// and decides when to give up on one — was never exercised.
///
/// The cases here are the ones a device can be in and a stub never was: a
/// microphone that throws, one that opens and then says nothing at all, and
/// one that hands back frames of digital silence.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketscribe/audio/recorder.dart';
import 'package:record/record.dart';

/// A microphone that does exactly what the test tells it to.
class FakeMicrophone implements Microphone {
  final List<RecordConfig> opened = [];
  final List<StreamController<Uint8List>> streams = [];

  int stops = 0;
  int discards = 0;
  bool permitted = true;

  /// Configurations that refuse to open, keyed on the audio source — the one
  /// axis the two configurations differ on.
  bool micThrows = false;
  bool fallbackThrows = false;

  /// Make `stop()` never answer.
  ///
  /// **The state no stub ever modelled, and the one the phone was in.**
  /// `record_android` answers a stop from its capture thread, and that thread
  /// only gets there by coming back round a loop whose body is a blocking
  /// read. A microphone delivering nothing never lets it, so the stop never
  /// returns — and the package's process-wide semaphore means nothing else
  /// ever runs again either.
  bool stopHangs = false;

  /// Make the permission question never answer either.
  bool permissionHangs = false;

  StreamController<Uint8List>? get current =>
      streams.isEmpty ? null : streams.last;

  /// Which audio source the most recent open asked for.
  AndroidAudioSource? get lastSource =>
      opened.isEmpty ? null : opened.last.androidConfig.audioSource;

  @override
  Future<bool> hasPermission() {
    if (permissionHangs) return Completer<bool>().future;
    return Future<bool>.value(permitted);
  }

  /// How long an open takes. Non-zero is what a real one is like, and it is
  /// where a release or a pause lands.
  Duration openDelay = Duration.zero;

  @override
  Future<Stream<Uint8List>> openStream(RecordConfig config) async {
    if (openDelay > Duration.zero) await Future<void>.delayed(openDelay);
    final source = config.androidConfig.audioSource;
    if (source == AndroidAudioSource.mic && micThrows) {
      throw StateError('AudioRecord: MIC unavailable');
    }
    if (source == AndroidAudioSource.voiceRecognition && fallbackThrows) {
      throw StateError('AudioRecord: failed to initialise');
    }
    opened.add(config);
    final stream = StreamController<Uint8List>.broadcast();
    streams.add(stream);
    return stream.stream;
  }

  /// Deliver one frame on the most recently opened stream.
  void emit({int samples = 160, int amplitude = 4000}) {
    final frame = Uint8List(samples * 2);
    final view = ByteData.view(frame.buffer);
    for (var i = 0; i < samples; i++) {
      view.setInt16(i * 2, i.isEven ? amplitude : -amplitude, Endian.little);
    }
    current?.add(frame);
  }

  /// Deliver a frame of digital silence — what Android hands back when the
  /// microphone is open but the app is not allowed to hear anything.
  void emitSilence({int samples = 160}) {
    current?.add(Uint8List(samples * 2));
  }

  @override
  Future<void> stop() {
    stops++;
    if (stopHangs) return Completer<void>().future;
    return Future<void>.value();
  }

  @override
  Future<void> discard() async => discards++;

  @override
  Future<void> pause() async {}

  @override
  Future<void> resume() async {}

  @override
  Future<void> dispose() async {
    for (final stream in streams) {
      await stream.close();
    }
  }
}

void main() {
  late Directory dir;
  late FakeMicrophone mic;
  late PsRecorder recorder;
  late String path;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('ps-recorder-test');
    mic = FakeMicrophone();
    recorder = PsRecorder(microphone: mic);
    path = '${dir.path}/note.pcm';
  });

  tearDown(() async {
    await recorder.dispose();
    if (dir.existsSync()) await dir.delete(recursive: true);
  });

  /// Long enough for the watchdog to have fired, plus room for the retry it
  /// orders to finish.
  Future<void> pastTheGrace() async {
    await Future<void>.delayed(
      PsRecorder.firstFrameGrace + const Duration(milliseconds: 250),
    );
  }

  test('opens on the configuration every phone can deliver', () async {
    await recorder.start(path);
    expect(mic.opened, hasLength(1));

    final config = mic.opened.single;
    expect(
      config.androidConfig.audioSource,
      AndroidAudioSource.mic,
      reason: 'the phone microphone, named rather than left to DEFAULT',
    );
    expect(
      config.androidConfig.manageBluetooth,
      isFalse,
      reason: 'a paired watch must not decide where the audio comes from',
    );
    expect(
      config.echoCancel || config.noiseSuppress || config.autoGain,
      isFalse,
      reason: 'effects can make the native start fail, and fail silently',
    );
    expect(
      config.audioInterruption,
      AudioInterruptionMode.none,
      reason: 'this app owns pause; the plugin must not have a second opinion',
    );

    mic.emit();
    await Future<void>.delayed(Duration.zero);
    expect(recorder.bytesWritten, 320);
  });

  test('frames reach the file, not only the stream', () async {
    await recorder.start(path);
    mic.emit();
    await Future<void>.delayed(Duration.zero);
    await recorder.stop();

    expect(File(path).lengthSync(), 320);
  });

  test('a source the microphone refuses falls back to the other', () async {
    mic.micThrows = true;
    await recorder.start(path);

    expect(mic.opened, hasLength(1));
    expect(
      mic.lastSource,
      AndroidAudioSource.voiceRecognition,
      reason: 'a phone whose MIC source will not open can still record',
    );
    expect(
      mic.discards,
      1,
      reason:
          'the half-started recorder is dropped before the retry, or the '
          'plugin answers the second open by stopping itself and waiting',
    );
  });

  test(
    'a microphone that will not open at all is reported, not swallowed',
    () async {
      mic.micThrows = true;
      mic.fallbackThrows = true;

      await expectLater(recorder.start(path), throwsA(isA<StateError>()));
    },
  );

  group('a microphone that opens and then says nothing', () {
    test('is retried on plain PCM rather than waited on for ever', () async {
      // The case the exception-triggered fallback cannot reach. In
      // `record_android` the AEC/NS/AGC effects are attached behind an
      // `isAvailable()` check and logged rather than thrown when they fail, so
      // asking for effects a device cannot deliver does not make the open
      // throw — it can just leave the read loop handing back empty buffers.
      // Nothing raises, nothing closes, and without a watchdog the app waits
      // for a first frame that is never coming.
      await recorder.start(path);
      expect(mic.opened, hasLength(1));
      expect(mic.lastSource, AndroidAudioSource.mic);

      await pastTheGrace();

      expect(mic.opened, hasLength(2), reason: 'the microphone is reopened');
      expect(
        mic.lastSource,
        AndroidAudioSource.voiceRecognition,
        reason: 'and reopened on the source that may not have been silent',
      );
      expect(
        mic.discards,
        1,
        reason: 'the silent one is discarded before the retry',
      );
      expect(
        mic.stops,
        0,
        reason:
            'and never stopped — stopping a silent capture is the call '
            'that wedges the plugin for the rest of the session',
      );
    });

    test('records normally once the retry produces audio', () async {
      await recorder.start(path);
      await pastTheGrace();

      mic.emit();
      await Future<void>.delayed(Duration.zero);
      expect(recorder.bytesWritten, 320);
    });

    test('the retried frames are written once, not twice', () async {
      // Both subscriptions would be live if the first were not cancelled, and
      // every frame would be appended to the file twice — a recording that
      // plays back at double speed, in a file whose byte count agrees with
      // itself and with nothing else.
      await recorder.start(path);
      await pastTheGrace();

      mic.emit();
      await Future<void>.delayed(Duration.zero);
      await recorder.stop();

      expect(File(path).lengthSync(), 320);
    });

    test('notes it on the diagnostics when plain PCM is silent too', () async {
      // MA-23: it used to raise here, and raising ended the recording and
      // deleted the file. A microphone sending nothing is exactly the
      // microphone somebody is trying to diagnose, so the capture continues
      // and the observation is recorded instead.
      final errors = <Object>[];
      recorder.frames.listen((_) {}, onError: errors.add);

      await recorder.start(path);
      await pastTheGrace();
      expect(
        recorder.diagnostics.heardNothing,
        isFalse,
        reason: 'the retry gets its own grace period',
      );

      await pastTheGrace();

      expect(errors, isEmpty, reason: 'silence never ends the recording');
      expect(recorder.diagnostics.heardNothing, isTrue);
      expect(
        recorder.diagnostics.noAudioReason,
        contains('voiceRecognition'),
        reason: 'a bug report needs to say what was tried',
      );
      expect(
        recorder.isRecording,
        isTrue,
        reason: 'the capture is still open, and still the user\'s to end',
      );
    });

    test('a frame arriving in time cancels the whole thing', () async {
      final errors = <Object>[];
      recorder.frames.listen((_) {}, onError: errors.add);

      await recorder.start(path);
      mic.emit();
      await Future<void>.delayed(Duration.zero);

      await pastTheGrace();
      await pastTheGrace();

      expect(mic.opened, hasLength(1), reason: 'nothing was wrong with it');
      expect(errors, isEmpty);
    });

    test(
      'digital silence counts as audio arriving, and is not retried',
      () async {
        // Frames of zeros are a different failure with a different fix, and the
        // recorder is not the layer that tells them apart — reopening the
        // microphone does not stop the system muting the app. What matters here
        // is that a stream which is delivering *something* is not torn down
        // underneath a recording that may be fine.
        await recorder.start(path);
        mic.emitSilence();
        await Future<void>.delayed(Duration.zero);

        await pastTheGrace();

        expect(mic.opened, hasLength(1));
        expect(recorder.bytesWritten, 320);
      },
    );
  });

  group('a recording that ends while the retry is opening', () {
    /// Let the watchdog fire and the retry's open begin, but not finish.
    Future<void> intoTheReopen() async {
      await Future<void>.delayed(
        PsRecorder.firstFrameGrace + const Duration(milliseconds: 100),
      );
    }

    test('does not resume a paused one', () async {
      // Opening a microphone is real asynchronous work, and a pause lands in
      // the middle of it more often than not. Without a second check on the
      // far side of that open, the retry hands a live stream back to a
      // recording somebody has just paused — and a paused meeting goes on
      // writing to its file, which is the consent hole pausing exists to
      // close.
      mic.openDelay = const Duration(milliseconds: 400);
      await recorder.start(path);

      await intoTheReopen();
      await recorder.pause();
      await Future<void>.delayed(const Duration(milliseconds: 600));

      expect(recorder.isRecording, isFalse);
      mic.emit();
      await Future<void>.delayed(Duration.zero);
      expect(
        recorder.bytesWritten,
        0,
        reason: 'a paused recording captures nothing',
      );
    });

    test('says so on the diagnostics rather than failing', () async {
      // MA-23: the pause is honoured and the observation recorded. Ending the
      // recording here would take the evidence with it.
      final errors = <Object>[];
      recorder.frames.listen((_) {}, onError: errors.add);

      mic.openDelay = const Duration(milliseconds: 400);
      await recorder.start(path);
      await intoTheReopen();
      await recorder.pause();
      await Future<void>.delayed(const Duration(milliseconds: 600));

      expect(errors, isEmpty);
      expect(recorder.diagnostics.heardNothing, isTrue);
    });

    test('leaves no microphone open behind it', () async {
      mic.openDelay = const Duration(milliseconds: 400);
      await recorder.start(path);
      await intoTheReopen();
      await recorder.pause();
      await Future<void>.delayed(const Duration(milliseconds: 600));

      expect(
        mic.discards,
        greaterThanOrEqualTo(2),
        reason: 'the one that was silent, and the one opened for nobody',
      );
      expect(mic.stops, 0, reason: 'neither had delivered a frame');
    });
  });

  test(
    'a stopped recording does not fail later for having gone quiet',
    () async {
      final errors = <Object>[];
      recorder.frames.listen((_) {}, onError: errors.add);

      await recorder.start(path);
      await recorder.stop();
      await pastTheGrace();
      await pastTheGrace();

      expect(errors, isEmpty);
      expect(
        mic.opened,
        hasLength(1),
        reason: 'nothing is reopened after a stop',
      );
    },
  );

  test('cancelling after a stop still deletes the file', () async {
    // `stop()` answers null once it has already run, and `cancel()` used to
    // give up on that null — so a recording that was stopped and then
    // discarded left its audio on the phone for ever: invisible to the app,
    // undeletable through it, and counted against storage.
    await recorder.start(path);
    mic.emit();
    await Future<void>.delayed(Duration.zero);

    await recorder.stop();
    expect(File(path).existsSync(), isTrue);

    await recorder.cancel();
    expect(File(path).existsSync(), isFalse);
  });

  /// The failure that froze the app, and the arrangement that ends it.
  ///
  /// Every earlier round of fixes was written against a stub whose `stop()`
  /// returned. The phone's did not, and could not: `record_android` answers a
  /// stop from a capture thread parked in a blocking read, and the `record`
  /// package serialises every platform call behind one process-wide
  /// semaphore. One stop on a silent microphone therefore took the whole
  /// plugin down for the life of the process — which is why the recording
  /// screen stayed up after the finger came off the button, and why every
  /// press afterwards did nothing at all.
  group('a plugin that stops answering', () {
    test('a stop that never returns still ends the recording', () async {
      mic.stopHangs = true;
      await recorder.start(path);
      mic.emit();
      await Future<void>.delayed(Duration.zero);

      // The bound is the whole point: this used to be an await with no end.
      final stopped = await recorder.stop().timeout(
        PsRecorder.callTimeout + const Duration(seconds: 2),
      );

      expect(stopped, path);
      expect(
        File(path).lengthSync(),
        320,
        reason: 'the audio was already on disk and must survive (MA-ADR-08)',
      );
      expect(
        mic.discards,
        1,
        reason:
            'the instance that would not answer is thrown away, so the '
            'next recording opens a fresh one',
      );
    });

    test('a silent capture is never stopped, so the next one works', () async {
      // `stopHangs` is armed and must never be reached. Nothing here asks a
      // microphone that has delivered no audio to stop.
      mic.stopHangs = true;
      final errors = <Object>[];
      recorder.frames.listen((_) {}, onError: errors.add);

      await recorder.start(path);
      await pastTheGrace();
      await pastTheGrace();

      expect(mic.stops, 0, reason: 'the call that wedges is never made');
      expect(errors, isEmpty, reason: 'silence is a diagnostic, not a failure');
      expect(recorder.diagnostics.heardNothing, isTrue);

      // And the recorder is still usable, which is the part the user sees.
      await recorder.stop();
      final second = '${dir.path}/second.pcm';
      await recorder.start(second);
      mic.emit();
      await Future<void>.delayed(Duration.zero);

      expect(recorder.bytesWritten, 320);
      expect(mic.stops, 0);
    });

    test(
      'pausing before any audio arrives pauses rather than hanging',
      () async {
        // A pause on a capture that has delivered nothing is the same trap as a
        // stop, so the plugin capture is discarded rather than paused — but the
        // pause itself is honoured (MA-23), and resuming opens a fresh
        // microphone onto the same still-open file.
        mic.stopHangs = true;
        final errors = <Object>[];
        recorder.frames.listen((_) {}, onError: errors.add);

        await recorder.start(path);
        await recorder.pause();
        await Future<void>.delayed(Duration.zero);

        expect(mic.stops, 0);
        expect(recorder.isRecording, isFalse);
        expect(errors, isEmpty, reason: 'a pause is not a failure');
        expect(recorder.diagnostics.heardNothing, isTrue);

        await recorder.resume();
        mic.emit();
        await Future<void>.delayed(Duration.zero);

        expect(recorder.isRecording, isTrue);
        expect(recorder.bytesWritten, 320, reason: 'the same file, continued');
        expect(
          recorder.diagnostics.heardNothing,
          isFalse,
          reason: 'audio arrived, so the earlier observation no longer holds',
        );
      },
    );

    test('the permission question is deliberately not bounded', () async {
      // On Android this call raises the system permission dialog and only
      // completes when the user answers it — and a person takes as long as
      // they take. A timeout here would answer "no" on their behalf and send
      // them to Settings for a permission they were in the middle of
      // granting, which is a bug this app has already shipped once.
      mic.permissionHangs = true;

      var answered = false;
      unawaited(recorder.hasPermission().then((_) => answered = true));
      await Future<void>.delayed(
        PsRecorder.callTimeout + const Duration(milliseconds: 200),
      );

      expect(
        answered,
        isFalse,
        reason: 'still waiting on the person, which is correct',
      );
    });

    test('a discarded plugin recorder is not rebuilt to be stopped', () async {
      // The real adapter, not the fake: `_recorder` builds an `AudioRecorder`
      // on demand, and that constructor registers a native recorder and two
      // event channels that only a matching dispose removes. A teardown call
      // arriving after a discard would build one purely to stop it, and then
      // leak it — and the failure paths do reach exactly that.
      var creates = 0;
      final adapter = RecordPackageMicrophone(
        create: () {
          creates++;
          throw StateError('nothing here should build a plugin recorder');
        },
      );

      await adapter.stop();
      await adapter.pause();
      await adapter.resume();
      await adapter.discard();

      expect(creates, 0);
    });
  });
}
