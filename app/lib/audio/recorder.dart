import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:record/record.dart';

/// Microphone capture, in exactly the format the upload path needs.
///
/// PCM16 / 16 kHz / mono, and not negotiable (MA-ADR-04): raw PCM concatenates
/// by byte-append, which is what lets the server transcribe a half-uploaded
/// recording and what stops a dropped chunk corrupting what came before. 16 kHz
/// mono is also exactly what Whisper wants, so nothing resamples.
///
/// Every frame goes two places at once. The [frames] stream feeds the chunker
/// and the level meter; the same bytes are appended to a file on disk as they
/// arrive. **The file is the durable copy** — it is complete even if the upload
/// never starts, which is the whole of MA-ADR-08.
abstract interface class Recorder {
  /// Raw PCM frames, in capture order. Frame sizes are whatever the platform
  /// chooses; [Chunker] repacks them.
  Stream<Uint8List> get frames;

  /// Is the microphone open right now? False while paused.
  bool get isRecording;

  /// Bytes written to disk so far.
  int get bytesWritten;

  /// What the microphone is doing, for the diagnostics line (MA-24).
  CaptureDiagnostics get diagnostics;

  /// Has the user granted microphone access?
  Future<bool> hasPermission();

  /// Open the microphone and start appending to [filePath].
  Future<void> start(String filePath);

  /// Stop, close the file, and return the path written.
  Future<String?> stop();

  /// Stop capturing without ending the recording. The file stays open and the
  /// elapsed timer keeps running; only the microphone closes.
  Future<void> pause();

  Future<void> resume();

  /// Abandon the recording and delete the file. Used by slide-to-cancel and by
  /// a release too short to be a note.
  Future<void> cancel();

  Future<void> dispose();
}

/// The microphone opened, and then sent nothing at all.
///
/// The failure mode `record` cannot report, because from the plugin's side
/// nothing has gone wrong: `AudioRecord` initialised, `startRecording()`
/// returned, and its read loop is simply handing back empty buffers for ever.
/// No exception is thrown and the stream never closes.
///
/// **This is an observation, not a failure (MA-23).** It used to be thrown,
/// and throwing it ended the recording and deleted the file — which destroyed
/// the only evidence of what the microphone had actually done, at exactly the
/// moment somebody was trying to find out. A diagnostic that deletes its own
/// input is worse than no diagnostic. So it is carried on
/// [CaptureDiagnostics.noAudioReason] instead, and the capture runs to the end
/// regardless: what is on disk afterwards is what the microphone gave us,
/// including nothing.
class MicrophoneSilent implements Exception {
  const MicrophoneSilent(this.attempted);

  /// Which configurations were tried, so a bug report says something more
  /// useful than "it did not work".
  final String attempted;

  static const message =
      'No audio reached the app from the microphone. Turn Bluetooth off and '
      'try again — if it still fails, run the microphone check in '
      'Device & account and send the result.';

  @override
  String toString() => '$message [tried: $attempted]';
}

/// What the microphone is actually doing, for the diagnostics line (MA-24).
///
/// Everything here is an observation about the capture in progress. Nothing
/// reads it to make a decision: no recording is ended, discarded or refused on
/// the strength of any of it. That separation is the whole of MA-23.
class CaptureDiagnostics {
  const CaptureDiagnostics({this.openedWith = '', this.noAudioReason});

  static const none = CaptureDiagnostics();

  /// Which configuration opened the microphone — `mic`, `voiceRecognition`,
  /// or one of those noting which failure it followed.
  final String openedWith;

  /// Set when every source tried has delivered nothing. Cleared the moment a
  /// frame arrives, because a late first frame means the microphone works and
  /// the watchdog was simply early.
  final String? noAudioReason;

  bool get heardNothing => noAudioReason != null;
}

/// A call into the audio plugin that never came back.
///
/// **This is the failure that used to have no name and no end.** The `record`
/// package guards every platform call with one process-wide semaphore, and
/// `record_android` answers a `stop()` only from its capture thread — which is
/// parked inside a blocking `AudioRecord.read()` whenever the microphone is
/// delivering nothing. A stop made in that state never returns, never releases
/// the semaphore, and every later call queues behind it for the life of the
/// process. The app looked frozen because it was.
///
/// [PsRecorder] is arranged so this cannot normally be reached — see
/// [Microphone.discard] — and the timeout exists so that anything unforeseen
/// still ends in a message rather than a screen that never moves.
class MicrophoneUnresponsive implements Exception {
  const MicrophoneUnresponsive(this.call);

  /// Which call hung, for the bug report.
  final String call;

  static const message =
      'The microphone stopped responding. Close and reopen PocketScribe, then '
      'record again.';

  @override
  String toString() => '$message [call: $call]';
}

/// The part of the `record` package this app actually uses.
///
/// A seam, and it exists for one reason: [PsRecorder] is where the microphone
/// is opened, watched and given up on, and until this was here none of that
/// could be tested at all. `AudioRecorder` cannot be implemented from outside
/// its own library, so a test had no way to hand the recorder a microphone
/// that opens and then says nothing — which is exactly the case a real phone
/// found and no test could reproduce.
abstract interface class Microphone {
  Future<bool> hasPermission();

  /// Open the microphone with [config] and return its PCM frames.
  Future<Stream<Uint8List>> openStream(RecordConfig config);

  /// End a capture that is **known to be delivering audio**.
  ///
  /// Never call this on a stream that has not produced a frame. In
  /// `record_android` the Dart `stop()` is answered from the capture thread's
  /// `finally` block, and that thread only reaches it by coming back round a
  /// loop whose body is a blocking `AudioRecord.read()`. With no audio
  /// arriving the read never returns, so the stop never answers — and because
  /// the package serialises every platform call behind one process-wide
  /// semaphore, nothing else ever runs either. Use [discard] instead.
  Future<void> stop();

  Future<void> pause();
  Future<void> resume();

  /// Throw this capture away without waiting for it to wind down.
  ///
  /// The safe counterpart to [stop]. `dispose` on the plugin side asks the
  /// capture thread to finish and returns immediately rather than waiting for
  /// the callback that a blocked thread will never send. The instance is not
  /// reused: the next [openStream] gets a fresh one, because asking a plugin
  /// recorder that believes it is still recording to start again makes it
  /// perform exactly the blocking stop this avoids.
  ///
  /// A native thread may be left parked until the process ends. That is the
  /// price, and it is far cheaper than a microphone the app cannot reopen
  /// until it is force-quit.
  Future<void> discard();

  Future<void> dispose();
}

/// [Microphone] over the `record` package. The only place it is named.
///
/// Deliberately thin: it holds no timeouts and no policy, because the one
/// thing it does add is the thing the plugin cannot do for itself — a capture
/// gets its own `AudioRecorder`, and a discarded one is never handed out
/// again. See [Microphone.discard] for why reuse is what wedges the plugin.
class RecordPackageMicrophone implements Microphone {
  RecordPackageMicrophone({AudioRecorder Function()? create})
    : _create = create ?? AudioRecorder.new;

  /// How a new plugin recorder is built. Injected so a test can count them.
  final AudioRecorder Function() _create;

  AudioRecorder? _current;

  AudioRecorder get _recorder => _current ??= _create();

  @override
  Future<bool> hasPermission() => _recorder.hasPermission();

  @override
  Future<Stream<Uint8List>> openStream(RecordConfig config) =>
      _recorder.startStream(config);

  /// The three teardown-and-transport calls go to the recorder that exists,
  /// or nowhere.
  ///
  /// `_recorder` builds one on demand, and its constructor is not free: it
  /// registers a native recorder and two event channels that only a matching
  /// `dispose` removes. Routing these through the getter meant a `stop()`
  /// after a `discard()` — which the failure paths do reach — built a fresh
  /// recorder purely to stop it, and then leaked it. There is also nothing to
  /// stop, pause or resume when no capture is open.
  @override
  Future<void> stop() async {
    await _current?.stop();
  }

  @override
  Future<void> pause() async {
    await _current?.pause();
  }

  @override
  Future<void> resume() async {
    await _current?.resume();
  }

  @override
  Future<void> discard() async {
    final recorder = _current;
    // Dropped before the await, so nothing can hand this instance out again
    // while it is being torn down — and so the next call builds a fresh one
    // even if the dispose below never finishes.
    _current = null;
    if (recorder == null) return;
    try {
      await recorder.dispose();
    } catch (_) {
      // A recorder that will not even dispose is abandoned where it stands.
      // There is nothing further to try, and the whole point of this call is
      // that it does not wait.
    }
  }

  @override
  Future<void> dispose() => discard();
}

/// The real one, over the `record` package.
class PsRecorder implements Recorder {
  PsRecorder({Microphone? microphone})
    : _recorder = microphone ?? RecordPackageMicrophone();

  static const int sampleRate = 16000;
  static const int channels = 1;

  /// How much is buffered before the file is forced to disk.
  ///
  /// `IOSink.add` only buffers inside the process, so without this the "the
  /// file is the durable copy" promise would be false for however much the OS
  /// had not written yet — and being killed mid-recording is exactly the case
  /// MA-ADR-08 exists for. One second of audio is the bound on what a sudden
  /// kill can cost, at one small write per second.
  static const int flushEveryBytes = sampleRate * 2;

  /// How long the microphone gets to produce its first frame before the open
  /// is treated as having failed.
  ///
  /// Generous: a cold `AudioRecord` on a slow phone takes tens to a couple of
  /// hundred milliseconds to deliver anything, and accusing a working
  /// microphone of being dead is its own bug. Nothing at all after this long
  /// is not a slow start.
  static const firstFrameGrace = Duration(milliseconds: 1500);

  /// How long any single call into the microphone gets before it is treated as
  /// never coming back.
  ///
  /// **The backstop that makes a permanently stuck screen impossible.** The
  /// arrangement above is meant to keep the app away from every call that can
  /// block, but "meant to" is not a guarantee across plugin versions and
  /// phones nobody here has. Awaiting a plugin without a bound is what left
  /// the recording screen up over a released finger, so nothing is awaited
  /// without one.
  ///
  /// Generous on purpose: opening `AudioRecord` is tens to a few hundred
  /// milliseconds even on a slow phone, and a timeout that fired on a working
  /// microphone would be its own bug.
  static const callTimeout = Duration(seconds: 3);

  final Microphone _recorder;
  final StreamController<Uint8List> _frames =
      StreamController<Uint8List>.broadcast();

  StreamSubscription<Uint8List>? _sub;
  IOSink? _sink;
  String? _path;
  int _bytesWritten = 0;
  int _sinceFlush = 0;
  bool _recording = false;

  /// Set synchronously, before the first await in [start].
  ///
  /// `_recording` cannot do this job: it is only true after the stream is open,
  /// so a second `start()` arriving in between would sail past the guard,
  /// orphan the first `IOSink` — never flushed, never closed — and open the
  /// microphone twice.
  bool _starting = false;

  /// Whether this capture has ever seen a frame.
  ///
  /// The one fact that separates a microphone that is open from one that
  /// merely says it is — and the flag that decides whether [Microphone.stop]
  /// may be called at all.
  bool _sawFrame = false;

  /// Whether the second audio source has been tried yet, so the fallback
  /// happens once rather than in a loop.
  bool _triedFallback = false;

  /// Whether [resume] must open a fresh microphone rather than resuming one.
  ///
  /// Set by a pause that had no plugin capture safe to pause — see [pause].
  bool _reopenOnResume = false;

  /// Fires if [firstFrameGrace] passes with nothing captured.
  Timer? _firstFrameWatch;

  /// Whether this capture has already reported a microphone failure.
  ///
  /// One capture is one failure. A pause landing inside a reopen can otherwise
  /// raise twice — once for the pause and once when the reopen finds the
  /// recording gone — and the second message arrives after the screen has
  /// already come down, over whatever the user did next.
  bool _failureRaised = false;

  /// A write that failed. The recording is compromised from that point, and
  /// something has to say so rather than reporting a byte count that is a lie.
  Object? _writeError;

  /// Non-null once a disk write has failed.
  Object? get writeError => _writeError;

  @override
  Stream<Uint8List> get frames => _frames.stream;

  @override
  bool get isRecording => _recording;

  @override
  int get bytesWritten => _bytesWritten;

  /// Every call into the microphone, bounded. See [callTimeout].
  Future<T> _guard<T>(String what, Future<T> Function() call) => call().timeout(
    callTimeout,
    onTimeout: () => throw MicrophoneUnresponsive(what),
  );

  /// **Deliberately not bounded.** On Android this call raises the system
  /// permission dialog and completes only when the user answers it, and a
  /// person takes as long as they take. A timeout here would answer "no" on
  /// their behalf and send them to Settings for a permission they were in the
  /// middle of granting — which is a bug this app has already shipped once,
  /// and the reason the answer is advisory rather than a veto.
  ///
  /// Nothing is risked by waiting. The calls that can hang for a reason other
  /// than a person are the ones [_guard] covers.
  @override
  Future<bool> hasPermission() => _recorder.hasPermission();

  @override
  Future<void> start(String filePath) async {
    if (_recording || _starting) return;
    _starting = true;
    _path = filePath;
    _bytesWritten = 0;
    _sinceFlush = 0;
    _writeError = null;
    try {
      await _start(filePath);
    } finally {
      _starting = false;
    }
  }

  Future<void> _start(String filePath) async {
    final file = File(filePath);
    await file.parent.create(recursive: true);
    _sink = file.openWrite();
    // A sink error surfaces here rather than at the `add` that caused it, so
    // this is the only place a disk-full or revoked-permission write can be
    // noticed at all.
    _sink!.done.catchError((Object e) {
      _writeError ??= e;
      if (!_frames.isClosed) _frames.addError(e);
    });

    _sawFrame = false;
    _triedFallback = false;
    _reopenOnResume = false;
    _failureRaised = false;
    _openedWith = '';
    _noAudioReason = null;

    try {
      await _openAndListen(_primary);
    } catch (e) {
      // Deliberately swallowed and retried on the other source. A phone whose
      // `MIC` source will not open can still record from `VOICE_RECOGNITION`;
      // one that records nothing cannot do anything at all. A second failure
      // is real and is rethrown, because at that point there is no microphone
      // to be had.
      //
      // Discarded first, and that is not tidiness. A plugin recorder that
      // believes it is still recording answers a second `startStream` by
      // stopping itself and waiting for a capture thread that may never come
      // back — the exact wedge this class exists to avoid.
      _triedFallback = true;
      await _discardQuietly();
      await _openAndListen(_fallback, after: e);
    }
    _recording = true;
  }

  /// Open the microphone with [config] and start reading it.
  ///
  /// Also starts the clock on [firstFrameGrace]. Cancelling the previous
  /// subscription first matters on the retry path: two live subscriptions on
  /// the same broadcast controller would write every frame to the file twice.
  Future<void> _openAndListen(RecordConfig config, {Object? after}) async {
    final stream = await _guard(
      'openStream',
      () => _recorder.openStream(config),
    );
    final name = identical(config, _primary) ? 'mic' : 'voiceRecognition';
    _openedWith = after == null ? name : '$name (after $after)';
    await _sub?.cancel();
    _sub = stream.listen(
      _onFrame,
      onError: _frames.addError,
      cancelOnError: false,
    );
    _watchForFirstFrame();
  }

  void _watchForFirstFrame() {
    _firstFrameWatch?.cancel();
    _firstFrameWatch = Timer(firstFrameGrace, _noAudioArrived);
  }

  /// The grace period expired with nothing captured.
  ///
  /// **This is the case an exception-triggered fallback cannot catch.** In
  /// `record_android` the audio effects are attached behind an `isAvailable()`
  /// check and logged rather than thrown when they fail, and a capture source
  /// that produces nothing does not raise either: the plugin's read loop
  /// spins, `buffer.isNotEmpty()` is never true, and nothing is ever emitted.
  /// A fallback that only fires on an exception can never run on the phone
  /// that needs it most.
  ///
  /// So silence is what triggers the retry. **And the retry discards rather
  /// than stops** — see [Microphone.discard]. Stopping here is what froze the
  /// app: this method runs precisely when the plugin's capture thread is
  /// blocked, which is precisely when its stop can never answer.
  ///
  /// **The retry is the only thing it does (MA-23).** Reopening on the second
  /// source is a real recovery and is worth attempting. What follows if that
  /// is silent too is a note on [diagnostics] and nothing else: the capture
  /// continues, the file stays, and the user finds out from the diagnostics
  /// line rather than from a recording that ended itself.
  Future<void> _noAudioArrived() async {
    _firstFrameWatch = null;
    if (_sawFrame || !_capturing) return;
    if (!_triedFallback) {
      _triedFallback = true;
      final attempted = _openedWith;
      try {
        await _sub?.cancel();
        _sub = null;
        await _discardQuietly();
        // Let go, cancelled or paused while the discard was in flight.
        // Reopening now would put a microphone back on for a recording that is
        // over, or resume one somebody has just paused.
        if (!_capturing) return;
        await _openAndListen(_fallback);
        // Checked again on the other side of the reopen, because opening a
        // microphone is real asynchronous work and a release lands in the
        // middle of it more often than not. Without this a pause reopens the
        // microphone it just closed and a *paused* meeting goes on writing to
        // its file — the consent hole that pausing exists to close.
        //
        // It notes what happened rather than failing (MA-23). The recording
        // is already over by the time this runs, so there is nothing left to
        // stop — and the note is what the diagnostics line reads.
        if (!_capturing) {
          await _abandonStream();
          _noteNoAudio(
            '$attempted was silent, and the recording ended before '
            'voiceRecognition could be opened',
          );
        }
      } catch (e) {
        _noteNoAudio('$attempted was silent, then voiceRecognition: $e');
      }
      return;
    }
    _noteNoAudio('mic, then voiceRecognition');
  }

  /// A capture is open and wants audio: recording, not paused, file still open.
  bool get _capturing => _sink != null && _recording;

  /// Close a stream that was opened for a recording which has since ended.
  ///
  /// Everything the reopen set up has to come back down, not just the
  /// microphone: a live subscription would keep appending to a closed
  /// recording's file, and an armed watchdog would tear down whatever capture
  /// happened to be running when it fired.
  Future<void> _abandonStream() async {
    _firstFrameWatch?.cancel();
    _firstFrameWatch = null;
    await _sub?.cancel();
    _sub = null;
    await _discardQuietly();
  }

  /// Throw the plugin recorder away, swallowing whatever it says about it.
  ///
  /// Nothing useful follows from a failure here: the instance is already being
  /// abandoned, and the next capture builds a fresh one.
  Future<void> _discardQuietly() async {
    try {
      await _guard('discard', _recorder.discard);
    } catch (_) {
      // Deliberately empty. See above.
    }
  }

  /// Keep a timeout's own error, wrap anything else.
  ///
  /// The two are the same failure to the user — the microphone stopped
  /// answering — and both have the same fix, so they get the same message.
  static MicrophoneUnresponsive _unresponsive(Object error, String what) =>
      error is MicrophoneUnresponsive
      ? error
      : MicrophoneUnresponsive('$what: $error');

  /// Report a capture failure to whoever is listening to [frames], once.
  void _raise(Object error) {
    if (_failureRaised) return;
    _failureRaised = true;
    if (!_frames.isClosed) _frames.addError(error);
  }

  /// The configuration every recording opens on, and the one that has to work.
  ///
  /// Four deliberate choices, three of them corrections:
  ///
  /// **No effects.** Auto gain, echo cancellation and noise suppression are
  /// attached to the audio session before `startRecording()`, and on some
  /// audio HALs that makes the native start fail — silently, because
  /// `AudioRecord.startRecording()` throws nothing when the policy layer
  /// refuses it. The next blocking read then waits for data that never comes.
  /// The effects are worth having and are **not** worth failing to record for.
  ///
  /// **`manageBluetooth: false`.** The plugin's default is `true`, which
  /// registers an audio-device callback before the recorder exists — and
  /// Android fires it immediately with every connected device. One paired
  /// smartwatch, car, or set of earbuds is enough for the plugin to route
  /// capture over Bluetooth SCO to an accessory microphone that may deliver
  /// nothing at all. Nothing in this app asked for that, and a recorder whose
  /// input depends on what happens to be paired is not a recorder.
  ///
  /// **`audioSource: mic`.** The phone's microphone, named rather than left to
  /// `DEFAULT`, so what is being recorded does not change with the audio mode
  /// the rest of the system happens to be in.
  ///
  /// **`audioInterruption: none`.** The plugin's own state machine pauses the
  /// capture on any loss of audio focus — a notification chime is enough on
  /// some phones — and tells the app nothing about it. This class owns pause;
  /// the plugin must not have a second opinion, or a meeting loses a minute
  /// mid-sentence and the recording screen goes on counting.
  static const _primary = RecordConfig(
    encoder: AudioEncoder.pcm16bits,
    sampleRate: sampleRate,
    numChannels: channels,
    autoGain: false,
    echoCancel: false,
    noiseSuppress: false,
    audioInterruption: AudioInterruptionMode.none,
    androidConfig: AndroidRecordConfig(
      manageBluetooth: false,
      audioSource: AndroidAudioSource.mic,
    ),
  );

  /// The second source, tried once when the first delivers silence.
  ///
  /// `VOICE_RECOGNITION` is the source Android documents for speech capture
  /// and the one least likely to be pre-processed by the device, which makes
  /// it the useful thing to differ on. Everything else is identical: this is a
  /// different route to the same microphone, not a different recording.
  static const _fallback = RecordConfig(
    encoder: AudioEncoder.pcm16bits,
    sampleRate: sampleRate,
    numChannels: channels,
    autoGain: false,
    echoCancel: false,
    noiseSuppress: false,
    audioInterruption: AudioInterruptionMode.none,
    androidConfig: AndroidRecordConfig(
      manageBluetooth: false,
      audioSource: AndroidAudioSource.voiceRecognition,
    ),
  );

  /// Which config actually opened the microphone, for diagnostics.
  String get openedWith => _openedWith;
  String _openedWith = '';

  /// Why nothing has arrived, when nothing has. See [CaptureDiagnostics].
  String? _noAudioReason;

  @override
  CaptureDiagnostics get diagnostics => CaptureDiagnostics(
    openedWith: _openedWith,
    noAudioReason: _noAudioReason,
  );

  /// Record that a source delivered nothing. **Never ends the capture.**
  ///
  /// The counterpart to [_raise], and the difference between them is MA-23:
  /// `_raise` reports a failure that stops the recording, and this reports an
  /// observation that does not. Everything about a microphone sending silence
  /// belongs on this side of that line — the audio the user is trying to
  /// diagnose is the audio a failure here would delete.
  void _noteNoAudio(String attempted) {
    _noAudioReason = attempted;
  }

  void _onFrame(Uint8List frame) {
    if (frame.isEmpty) return;
    final sink = _sink;
    if (sink == null) return;

    // The microphone is producing audio, so it is not the stalled kind. Done
    // on the first frame only: this runs on the capture path for every frame
    // of every recording, and there is nothing to learn from the second one.
    if (!_sawFrame) {
      _sawFrame = true;
      _firstFrameWatch?.cancel();
      _firstFrameWatch = null;
      // A late first frame means the microphone works and the watchdog was
      // early. Saying otherwise on the diagnostics line for the rest of a
      // recording that is plainly capturing audio would be a lie.
      _noAudioReason = null;
    }

    // Disk first, so the durable copy is never behind what the rest of the app
    // has already seen. `add` buffers in-process, so it is followed by a flush
    // roughly once a second — see [flushEveryBytes]. Without that, "the file is
    // complete even if the upload never starts" would only be true of the part
    // the OS happened to have written.
    try {
      sink.add(frame);
    } catch (e) {
      _writeError ??= e;
      if (!_frames.isClosed) _frames.addError(e);
      return;
    }
    _bytesWritten += frame.length;
    _sinceFlush += frame.length;
    if (_sinceFlush >= flushEveryBytes) {
      _sinceFlush = 0;
      // Not awaited: this runs on the capture stream and must not stall it. A
      // failure arrives through `sink.done` either way.
      sink.flush().catchError((Object e) {
        _writeError ??= e;
        if (!_frames.isClosed) _frames.addError(e);
      });
    }
    if (!_frames.isClosed) _frames.add(frame);
  }

  @override
  Future<String?> stop() async {
    _firstFrameWatch?.cancel();
    _firstFrameWatch = null;
    if (!_recording && _sink == null) return null;
    // Read before the state moves: it decides which of the two teardowns is
    // safe, and only a capture that has delivered audio may be stopped.
    final heardSomething = _sawFrame;
    _recording = false;

    if (heardSomething) {
      try {
        await _guard('stop', _recorder.stop);
      } catch (_) {
        // **Swallowed on purpose, and it must stay swallowed.** Everything
        // reaching this line has audio on disk, and the outbox row that names
        // it has not been written yet. Reporting a failure here would make
        // `CaptureController._finish` abandon a recording that is complete —
        // losing a note to a slow teardown. The instance is thrown away
        // instead, and the next capture opens a fresh one.
        await _discardQuietly();
      }
    } else {
      // Nothing arrived, so the plugin's capture thread is blocked in a read
      // that will never return and its stop could never answer. Nothing is
      // lost by not asking: there is no audio to flush.
      await _discardQuietly();
    }

    await _sub?.cancel();
    _sub = null;
    await _sink?.flush();
    await _sink?.close();
    _sink = null;
    return _path;
  }

  @override
  Future<void> pause() async {
    if (!_recording) return;
    // A paused microphone is supposed to send nothing, so the watchdog would
    // accuse a working one. It comes back on resume if the recording still
    // has not heard anything.
    _firstFrameWatch?.cancel();
    _firstFrameWatch = null;

    if (!_sawFrame) {
      // Pausing a capture that has never delivered a frame is the same trap as
      // stopping one: the plugin answers from a thread that is not coming
      // back, so the plugin capture is thrown away rather than paused.
      //
      // **It used to fail here, and that was the third silence check (MA-23).**
      // The pause is honoured instead: the file stays open, the elapsed clock
      // keeps its own time, and [resume] opens a fresh microphone rather than
      // resuming one that was discarded. A recording that has heard nothing so
      // far is exactly the recording somebody is trying to diagnose, and
      // ending it on their behalf takes the evidence with it.
      _recording = false;
      _reopenOnResume = true;
      await _sub?.cancel();
      _sub = null;
      await _discardQuietly();
      _noteNoAudio('paused before any audio arrived');
      return;
    }

    try {
      await _guard('pause', _recorder.pause);
    } catch (e) {
      _recording = false;
      await _discardQuietly();
      _raise(_unresponsive(e, 'pause'));
      return;
    }
    _recording = false;
  }

  @override
  Future<void> resume() async {
    if (_recording) return;
    if (_sink == null) return;

    // A capture paused before it delivered anything was discarded rather than
    // paused, so there is no plugin recorder left to resume — see [pause].
    // Opening a new one appends to the same still-open file, which is what
    // makes the pause a pause rather than the end of the recording.
    if (_reopenOnResume) {
      _reopenOnResume = false;
      _recording = true;
      try {
        await _openAndListen(_triedFallback ? _fallback : _primary);
      } catch (e) {
        _recording = false;
        await _discardQuietly();
        _raise(_unresponsive(e, 'resume'));
      }
      return;
    }

    try {
      await _guard('resume', _recorder.resume);
    } catch (e) {
      await _discardQuietly();
      _raise(_unresponsive(e, 'resume'));
      return;
    }
    _recording = true;
    if (!_sawFrame) _watchForFirstFrame();
  }

  @override
  Future<void> cancel() async {
    await stop();
    // Read after stopping rather than from its return value: `stop()` answers
    // null when it has already run, and a recording that was stopped and then
    // discarded — an empty capture, a failure noticed on the way down — would
    // leave its file on the phone for ever, invisible to the app and
    // undeletable through it.
    final path = _path;
    if (path == null) return;
    try {
      final file = File(path);
      if (file.existsSync()) await file.delete();
    } on FileSystemException {
      // Nothing left to do about it, and it must not take the app down: the
      // user asked to cancel, and they have.
    }
    _path = null;
    _bytesWritten = 0;
  }

  @override
  Future<void> dispose() async {
    await stop();
    await _frames.close();
    try {
      await _guard('dispose', _recorder.dispose);
    } catch (_) {
      // The app is done with this recorder either way.
    }
  }
}
