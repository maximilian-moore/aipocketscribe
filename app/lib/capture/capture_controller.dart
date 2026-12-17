import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart';

import '../audio/amplitude.dart';
import '../audio/chunker.dart';
import '../audio/recorder.dart';
import '../db/daos/recordings_dao.dart';
import '../db/database.dart';
import '../db/tables.dart';

/// The recording state machine — the core of the app (MA-06).
///
/// The gesture decides the recording type, and which gesture you used is
/// decided here rather than in the button:
///
/// | Gesture | Result |
/// |---|---|
/// | Press and hold | Quick note. Records while held, ends on release |
/// | Slide left while holding | Cancels and discards |
/// | Single tap | Meeting. Consent modal first; recording starts only on agreement |
///
/// **Why tap is the meeting and hold is the quick note.** A tap is the gesture
/// you make by accident, and a meeting is the recording you least want to start
/// by accident. The consent modal absorbs that: an accidental tap costs a
/// dismissed dialog, never a stray recording. That makes the modal
/// load-bearing, so it gates the *start* of recording rather than appearing
/// once one is under way.
///
/// **There is no lock.** A quick note lasts exactly as long as the press. That
/// is a deliberate simplification of the WhatsApp model and it closes a consent
/// hole: with a lock, a quick note could be locked, set down, and left running
/// for an hour in a room of people who were never asked — routing around the
/// consent modal entirely. Removing the lock removes the hole, and no cap or
/// nag timer is needed, because an unconsented recording now costs someone
/// holding their thumb on the screen for its whole duration.
///
/// Every transition is unit-testable without a widget: the clock, the recorder
/// and the outbox are all injected.
enum CaptureState {
  /// Nothing happening.
  idle,

  /// Pressed, but not yet held long enough to be a recording. **Audio is
  /// already being captured** — see the note on [pressDown].
  armed,

  /// Held past the threshold. A quick note, recording now.
  recordingHeld,

  /// The consent modal is up. Nothing is being captured and nothing is on
  /// disk.
  consenting,

  /// A meeting, recording without anyone holding anything.
  recordingHandsFree,

  /// A meeting, paused. The file stays open and the timer keeps running.
  paused,

  /// Slid left to cancel. The file is deleted; nothing reaches the outbox.
  cancelled,

  /// Released too soon to be a useful note. Same disposal as [cancelled], but
  /// it earns a hint rather than silence.
  tooShort,

  /// Closing the microphone.
  stopping,

  /// Closing the file and writing the outbox row.
  finalising,

  /// In the outbox. The upload worker takes it from here.
  queued,
}

/// The microphone was refused.
///
/// Its own type rather than a bare string, because it is the one capture
/// failure the user can do something about, and the message has to say so.
/// Everything else — a busy microphone, a hardware error, a full disk — is
/// reported as itself.
class MicrophoneDenied implements Exception {
  const MicrophoneDenied();

  static const message =
      'PocketScribe needs the microphone. Allow it in Settings, then record '
      'again.';

  @override
  String toString() => message;
}

/// Thresholds, named so they are tunable and testable rather than sprinkled
/// through the widget as magic numbers.
class CaptureThresholds {
  const CaptureThresholds();

  /// Released under this, with no drag: a tap, so a meeting.
  Duration get tapMax => const Duration(milliseconds: 300);

  /// Held past this: a quick note is recording.
  Duration get holdEngage => const Duration(milliseconds: 300);

  /// Released under this in total: too short to be a useful note.
  Duration get minNote => const Duration(milliseconds: 1000);

  /// Leftward travel, in logical pixels, that cancels.
  double get cancelSlideDx => -80.0;
}

/// What the screen needs to draw.
@immutable
class CaptureStatus {
  const CaptureStatus({
    required this.state,
    this.mode,
    this.uid,
    this.elapsed = Duration.zero,
    this.level = 0,
    this.slideDx = 0,
    this.hint,
    this.error,
    this.capturedBytes = 0,
    this.heardSound = false,
    this.peak = 0,
    this.frameSeq = 0,
  });

  final CaptureState state;

  /// Null until the gesture has resolved to one.
  final RecordingMode? mode;

  /// The recording's id, generated on the phone. Null before there is one.
  final String? uid;

  /// Audio actually written to disk so far.
  ///
  /// The one number that distinguishes a working microphone from a screen
  /// counting up over silence. The elapsed timer runs off the wall clock by
  /// design — so that a stalled microphone does not freeze the clock and hide
  /// itself — which means the clock alone can never answer "is this
  /// recording?". This can.
  final int capturedBytes;

  /// Whether a single sample above digital zero has ever arrived.
  ///
  /// [capturedBytes] answers "is the microphone sending anything"; this
  /// answers "is it sending anything real". They come apart on Android,
  /// because a permission revoked at the app-ops level is not a refusal: the
  /// microphone opens, frames arrive at the usual rate, and every sample in
  /// them is zero. Bytes pile up, the file grows, the upload succeeds, and the
  /// server is the first thing in the whole system to notice — minutes later,
  /// as "no audio captured".
  ///
  /// A quiet room is not this. Room tone is never exactly zero; digital
  /// silence is a synthetic signal, so testing for it accuses nothing that is
  /// merely quiet.
  final bool heardSound;

  /// Time recorded so far. Excludes anything paused.
  final Duration elapsed;

  /// Live input level, 0..1, for the pulse ring.
  final double level;

  /// How far left the finger has travelled while holding.
  final double slideDx;

  /// The loudest level heard so far, 0..1. Survives the sound stopping, which
  /// is what makes it worth reading on the diagnostics line.
  final double peak;

  /// Counts audio frames that arrived for the current capture.
  ///
  /// Waveforms advance only when this changes, so a stalled microphone stops
  /// the bars instead of a timer scrolling stale levels.
  final int frameSeq;

  /// A one-off message: "Hold to record. Tap for a meeting."
  final String? hint;

  final Object? error;

  bool get isRecording =>
      state == CaptureState.recordingHeld ||
      state == CaptureState.recordingHandsFree;

  bool get isBusy =>
      state != CaptureState.idle &&
      state != CaptureState.queued &&
      state != CaptureState.cancelled &&
      state != CaptureState.tooShort;

  CaptureStatus copyWith({
    CaptureState? state,
    RecordingMode? mode,
    bool clearMode = false,
    String? uid,
    bool clearUid = false,
    Duration? elapsed,
    double? level,
    double? slideDx,
    String? hint,
    bool clearHint = false,
    Object? error,
    int? capturedBytes,
    bool? heardSound,
    double? peak,
    int? frameSeq,
  }) => CaptureStatus(
    state: state ?? this.state,
    mode: clearMode ? null : (mode ?? this.mode),
    uid: clearUid ? null : (uid ?? this.uid),
    elapsed: elapsed ?? this.elapsed,
    level: level ?? this.level,
    slideDx: slideDx ?? this.slideDx,
    hint: clearHint ? null : (hint ?? this.hint),
    error: error ?? this.error,
    capturedBytes: capturedBytes ?? this.capturedBytes,
    heardSound: heardSound ?? this.heardSound,
    peak: peak ?? this.peak,
    frameSeq: frameSeq ?? this.frameSeq,
  );
}

/// Where a recording's audio file goes, and what its id is. Injected so tests
/// need neither a real filesystem nor a real clock.
typedef UidFactory = String Function();
typedef PathFactory = String Function(String uid);

class CaptureController extends ValueNotifier<CaptureStatus> {
  CaptureController({
    required this.recorder,
    required this.outbox,
    required this.newUid,
    required this.pathFor,
    this.thresholds = const CaptureThresholds(),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now,
       super(const CaptureStatus(state: CaptureState.idle));

  final Recorder recorder;
  final LocalRecordingsDao outbox;
  final UidFactory newUid;
  final PathFactory pathFor;
  final CaptureThresholds thresholds;
  final DateTime Function() _now;

  /// Time recorded before the current run, plus when the current run began.
  ///
  /// Measured from the injected clock rather than a `Stopwatch`, for two
  /// reasons. There is then one source of time in this class instead of two
  /// that can disagree — and a stopwatch reads the real clock, so anything
  /// driving the controller with a test clock could not see the timer move at
  /// all. A pause adds to [_accumulated] and clears [_runningSince], so
  /// resuming continues the same count rather than starting a second one.
  Duration _accumulated = Duration.zero;
  DateTime? _runningSince;

  /// How much has actually been recorded, right now.
  ///
  /// Live rather than a stored value, so the screen can tick on its own clock:
  /// the previous version only moved when an audio frame arrived, which meant a
  /// stalled microphone showed a frozen timer and gave the user no clue.
  ///
  /// **Never goes backwards.** `DateTime.now()` is a wall clock, and a wall
  /// clock is not monotonic: an NTP correction after boot, or a user setting
  /// the date, moves it under a running recording. A `Stopwatch` does not have
  /// this problem but cannot be driven by an injected clock, which is why this
  /// carries a high-water mark instead. Left uncorrected, a backwards jump
  /// counts the timer down on screen and writes a **negative** `durationS`
  /// into the outbox — a row claiming a recording that ran for minus four
  /// minutes. A forward jump is unfixable, because no wall clock can tell one
  /// from time that genuinely passed; this fixes the half that is fixable, and
  /// it is the half that corrupts a row.
  ///
  /// Reading it re-anchors on a jump, so counting resumes at once rather than
  /// standing still until the clock has caught back up to where it was.
  Duration get elapsed {
    final since = _runningSince;
    if (since == null) return _accumulated;
    final raw = _accumulated + _now().difference(since);
    if (raw < _highWater) {
      _accumulated = _highWater;
      _runningSince = _now();
      return _highWater;
    }
    _highWater = raw;
    return raw;
  }

  /// The largest [elapsed] ever reported for this recording.
  Duration _highWater = Duration.zero;

  final AmplitudeMeter _meter = AmplitudeMeter();
  StreamSubscription<Uint8List>? _frames;
  int _frameSeq = 0;
  Timer? _holdTimer;
  DateTime? _pressedAt;
  DateTime? _startedAt;
  String? _path;
  bool _dragged = false;
  bool _consented = false;

  /// Queue a teardown behind any teardown already running.
  ///
  /// Overwriting [_pendingCleanup] instead of chaining leaves the first one
  /// orphaned but still running, so two `recorder.cancel()` calls overlap on
  /// the real recorder — which closes a sink and stops a plugin, and is not
  /// safely reentrant. That is reachable from the ordinary flow the plan calls
  /// acceptance 3 and 4: tap to open the consent dialog, then press Cancel
  /// before the tap's discarded buffer has finished being torn down.
  Future<void> _queueCleanup(Future<void> Function() work) {
    final previous = _pendingCleanup;
    final next = previous == null
        ? work()
        : previous.then((_) => work(), onError: (_, _) => work());
    _pendingCleanup = next.catchError((_) {});
    return _pendingCleanup!;
  }

  /// Cleanup that has been started but has not finished.
  ///
  /// A new capture must not begin on top of one still being torn down.
  /// `Recorder.start` refuses while the previous capture is still open, so the
  /// meeting that follows a tap would silently record into the file the tap
  /// was in the middle of discarding — the outbox row would name the new
  /// recording and the audio would be in the old one, or gone with it.
  Future<void>? _pendingCleanup;

  /// Bumped every time a capture starts.
  ///
  /// Cleanup runs detached from the transition that ordered it, so a slow
  /// delete can still be in flight when the next capture begins — a tap
  /// discarding its buffer while the user agrees to consent and a *new*
  /// recording opens, for instance. Without this, that stale cleanup would
  /// stop the recording that just started, and the meeting would silently
  /// capture nothing.
  int _generation = 0;

  CaptureState get state => value.state;

  /// **Every transition sets [value] synchronously, before any I/O.**
  ///
  /// That is what makes this safe to drive from pointer callbacks, which
  /// cannot await. `pressDown` opens the microphone, which is real
  /// asynchronous work — but the move to `armed` happens first, so a release
  /// arriving immediately afterwards still sees a resolved state rather than
  /// `idle`, and a fast tap is never silently swallowed.
  ///
  /// A queue of chained futures was tried here and removed: those futures get
  /// created inside pointer callbacks, and a widget test's async zone does not
  /// drive them, so the whole machine stalled under test while working on a
  /// device. Synchronous state plus idempotent I/O is simpler and testable.

  /// Called on press-down.
  ///
  /// **Audio capture starts here, not at the hold threshold.** Waiting until
  /// 300 ms had passed would throw away the first 300 ms of speech — and people
  /// begin talking as they press, so the lost part is the beginning of the
  /// sentence. If the gesture turns out to be a tap, the buffer is discarded
  /// instead, which costs nothing.
  Future<void> pressDown() async {
    if (value.state != CaptureState.idle) return;
    _dragged = false;
    _pressedAt = _now();
    _startedAt = _pressedAt;
    final uid = newUid();
    _path = pathFor(uid);

    value = value.copyWith(
      state: CaptureState.armed,
      uid: uid,
      clearMode: true,
      elapsed: Duration.zero,
      capturedBytes: 0,
      heardSound: false,
      frameSeq: 0,
      slideDx: 0,
      clearHint: true,
    );

    _accumulated = Duration.zero;
    _highWater = Duration.zero;
    _runningSince = _now();

    // The threshold is armed BEFORE the microphone is opened, not after.
    // Opening it is real work — tens of milliseconds on a cold start — and a
    // countdown that began only once it finished would drift by however long
    // the platform took, so the same hold would engage at 300 ms on one launch
    // and 400 ms on the next.
    _holdTimer = Timer(thresholds.holdEngage, () {
      if (value.state != CaptureState.armed) return;
      // Past the threshold with the finger still down: this is a quick note.
      value = value.copyWith(
        state: CaptureState.recordingHeld,
        mode: RecordingMode.quicknote,
      );
      onHoldEngaged?.call();
    });

    await _startCapture();
  }

  /// Fired when a hold becomes a recording, for the haptic tick.
  VoidCallback? onHoldEngaged;

  /// Fired when a release was too short to keep, for the error haptic.
  VoidCallback? onTooShort;

  /// Horizontal travel while the finger is down.
  void slide(double dx) {
    if (dx.abs() > 4) _dragged = true;
    if (value.state != CaptureState.recordingHeld) {
      value = value.copyWith(slideDx: dx);
      return;
    }
    value = value.copyWith(slideDx: dx);
    if (dx <= thresholds.cancelSlideDx) {
      cancel();
    }
  }

  /// Called on release.
  Future<void> release() async {
    _holdTimer?.cancel();
    final pressedAt = _pressedAt;
    final held = pressedAt == null
        ? Duration.zero
        : _now().difference(pressedAt);

    switch (value.state) {
      case CaptureState.armed:
        // Released before the hold threshold and without dragging: a tap, so
        // the meeting path. The buffered audio is thrown away — a meeting has
        // not been consented to yet, and nothing may reach disk before it is.
        if (!_dragged && held <= thresholds.tapMax) {
          // The state moves first and the buffer is thrown away behind it. The
          // gesture has resolved; making the consent gate wait on a file
          // delete would put a visible stall between the tap and the dialog.
          value = value.copyWith(
            state: CaptureState.consenting,
            mode: RecordingMode.meeting,
            elapsed: Duration.zero,
          );
          unawaited(_queueCleanup(_discardCapture));
          return;
        }
        // Dragged, or released in the window between the thresholds. Either
        // way it is a hold that did not last, and it must NOT fall through
        // into the meeting flow: an aborted hold opening a different mode than
        // the one the user was in is the worst possible surprise.
        await _tooShort();
        return;

      case CaptureState.recordingHeld:
        if (held < thresholds.minNote) {
          await _tooShort();
          return;
        }
        await _finish();
        return;

      default:
        // A hands-free meeting ignores release entirely — nobody is holding
        // anything.
        return;
    }
  }

  /// Start a quick note without a hold (MA-17).
  ///
  /// **This is a lock, and the class documentation above says there is no
  /// lock.** That is the trade MA-17 forces and it is worth being explicit
  /// about rather than quietly reversing a decision.
  ///
  /// The no-lock rule closes a consent hole: a quick note that can be started
  /// and left running is a recording of a room nobody was asked about, which
  /// is exactly what the meeting consent modal exists to prevent. Holding a
  /// thumb on the screen for the whole recording is what made that hole cost
  /// something.
  ///
  /// But press-and-hold plus slide-to-cancel fails WCAG 2.5.1 and 2.5.7 and
  /// cannot be operated with a screen reader at all, so "hold it the whole
  /// time" is not a rule that can apply to everybody. The resolution is not to
  /// weaken the gate but to move what makes it cost something: a recording
  /// started this way owns the whole screen, announces itself to a screen
  /// reader, and is stopped by the one control on it. It is unattended in the
  /// sense that no finger is on the glass, and unmissable in every other.
  ///
  /// A *meeting* still cannot start this way. [requestMeeting] goes through
  /// the same consent state the tap gesture does, and consent is still stamped
  /// before a byte is captured.
  Future<void> startQuickNote() async {
    if (value.state != CaptureState.idle) return;
    _consented = false;
    _dragged = false;
    _pressedAt = null;
    _startedAt = _now();
    final uid = newUid();
    _path = pathFor(uid);
    value = value.copyWith(
      state: CaptureState.recordingHandsFree,
      mode: RecordingMode.quicknote,
      uid: uid,
      elapsed: Duration.zero,
      capturedBytes: 0,
      heardSound: false,
      frameSeq: 0,
      slideDx: 0,
      clearHint: true,
    );
    _accumulated = Duration.zero;
    _highWater = Duration.zero;
    _runningSince = _now();
    await _startCapture();
  }

  /// Ask for a meeting without a tap gesture (MA-17).
  ///
  /// Moves to [CaptureState.consenting] and does nothing else — no uid, no
  /// file, no microphone. The consent dialog hangs off this state rather than
  /// off the gesture that produced it, which is what stops a second input path
  /// from reaching a meeting without one.
  void requestMeeting() {
    if (value.state != CaptureState.idle) return;
    value = const CaptureStatus(
      state: CaptureState.consenting,
      mode: RecordingMode.meeting,
    );
  }

  /// The consent modal was agreed to. Stamps consent *before* any audio is
  /// captured, which is what makes the gate real rather than decorative.
  Future<void> consentAgreed() async {
    if (value.state != CaptureState.consenting) return;
    _consented = true;
    _startedAt = _now();
    final uid = newUid();
    _path = pathFor(uid);
    value = value.copyWith(
      state: CaptureState.recordingHandsFree,
      mode: RecordingMode.meeting,
      uid: uid,
      elapsed: Duration.zero,
      capturedBytes: 0,
      heardSound: false,
      frameSeq: 0,
    );
    _accumulated = Duration.zero;
    _highWater = Duration.zero;
    _runningSince = _now();
    await _startCapture();
  }

  /// The consent modal was cancelled. **Nothing is written to disk.**
  Future<void> consentCancelled() async {
    if (value.state != CaptureState.consenting) return;
    _consented = false;
    value = const CaptureStatus(state: CaptureState.idle);
    final generation = _generation;
    unawaited(
      _queueCleanup(() => _reset(deleteFile: true, forGeneration: generation)),
    );
  }

  /// Pause a hands-free meeting. The microphone closes; the file and the
  /// elapsed count stay.
  Future<void> pause() async {
    if (value.state != CaptureState.recordingHandsFree) return;
    _accumulated = elapsed;
    _runningSince = null;
    await recorder.pause();
    // Read the state again on the far side of the await. A recorder failure
    // arrives out of band, on the frame stream — a microphone that was never
    // delivering, or one that stopped answering — and `_captureFailure` has
    // by then already moved this to idle, said why, and closed the file.
    // Overwriting that with `paused` would leave somebody looking at a paused
    // screen they could resume into a microphone that no longer exists, with
    // the explanation of what went wrong already gone.
    if (value.state != CaptureState.recordingHandsFree) return;
    value = value.copyWith(state: CaptureState.paused, level: 0);
  }

  Future<void> resume() async {
    if (value.state != CaptureState.paused) return;
    _runningSince = _now();
    await recorder.resume();
    // Same window, same reason: a resume onto a microphone that has just
    // failed must not put the recording screen back up over nothing.
    if (value.state != CaptureState.paused) return;
    value = value.copyWith(state: CaptureState.recordingHandsFree);
  }

  /// Stop a recording and keep it.
  ///
  /// `recordingHeld` counts, and it did not used to. The recording screen puts
  /// a Stop button on screen for every recording, and a quick note is on that
  /// screen the moment the hold engages — so for the whole of a quick note the
  /// only control the screen offers did nothing at all. Releasing the finger
  /// ends it too; that is not a reason for the button to be a decoration.
  Future<void> stop() async {
    const stoppable = {
      CaptureState.recordingHeld,
      CaptureState.recordingHandsFree,
      CaptureState.paused,
    };
    if (!stoppable.contains(value.state)) return;
    _holdTimer?.cancel();
    await _finish();
  }

  /// Discard the recording in flight and delete its file.
  Future<void> cancel() async {
    // `armed` counts. A PointerCancelEvent — an OS edge swipe, an incoming
    // call, the control centre being pulled down — arrives before the hold
    // threshold more often than not, and it used to be a no-op here: the
    // widget dropped its pointer route, but the hold timer still promoted the
    // state to `recordingHeld` at 300 ms with no finger down and no route left
    // to ever release it. The microphone then ran until the app was killed,
    // and `isBusy` blocked every new press.
    const stoppable = {
      CaptureState.armed,
      CaptureState.recordingHeld,
      CaptureState.recordingHandsFree,
      CaptureState.paused,
    };
    if (!stoppable.contains(value.state)) return;
    _holdTimer?.cancel();
    value = const CaptureStatus(state: CaptureState.idle);
    final generation = _generation;
    unawaited(
      _queueCleanup(() => _reset(deleteFile: true, forGeneration: generation)),
    );
  }

  // --- internals -------------------------------------------------------------

  Future<void> _startCapture() async {
    // Let any teardown finish first. This is what makes the detached cleanup
    // safe rather than merely fast.
    final pending = _pendingCleanup;
    _pendingCleanup = null;
    if (pending != null) await pending;

    _generation++;
    _captureFailed = false;
    _meter.reset();
    _frameSeq = 0;

    // **The microphone is asked for here, and this is the only place that asks.**
    // Nothing else in the app requested it, so on a fresh install every
    // recording opened a microphone Android had already auto-denied: the file
    // was created, the timer ran off the wall clock, and the recording screen
    // looked exactly like a working one while capturing nothing. Asking on the
    // path that needs it means a denial is a failure with a message rather
    // than a silent empty note.
    //
    // `hasPermission` shows the system prompt the first time. `primeMicrophone`
    // gets that out of the way when the app opens, so a press is not normally
    // racing a dialog — but a permission revoked from Settings mid-session
    // lands here, which is why the check is on this path and not only there.
    // **Advisory, not a veto.** Asking still matters: on Android this is what
    // raises the system prompt on a fresh install. But its answer is not
    // allowed to stop the attempt, because it is not the authoritative test —
    // opening the microphone is.
    //
    // A tester granted the permission at launch and was then told, on every
    // press, that PocketScribe needed the microphone and should be allowed it
    // in Settings. The permission was granted. This check returned false
    // anyway, and because it returned before `recorder.start` was ever
    // reached, the app refused to try the one thing that would have worked.
    //
    // So the answer is kept, and used only to word the failure if the
    // microphone genuinely does not open: a false here plus a start that
    // throws is a real denial worth sending someone to Settings for, and a
    // false here with a start that works was simply wrong.
    final permitted = await _mayUseMicrophone();

    _heardSound = false;
    _frames = recorder.frames.listen((frame) {
      _meter.addFrame(frame);
      if (!_heardSound && _hasSignal(frame)) _heardSound = true;
      _frameSeq++;
      value = value.copyWith(
        frameSeq: _frameSeq,
        level: _meter.level,
        elapsed: elapsed,
        capturedBytes: recorder.bytesWritten,
        heardSound: _heardSound,
        peak: _meter.peak,
      );
    }, onError: _captureFailure);

    // A microphone that refuses to open must not leave a UI that looks like a
    // working recording. Permission revoked mid-session, the mic held by a
    // call, a hardware error — without this the button pulses, slide-to-cancel
    // appears, and on release an empty row is queued as though a note had been
    // made.
    try {
      await recorder.start(_path!);
    } catch (e) {
      _captureFailure(permitted ? e : const MicrophoneDenied());
    }
  }

  /// Ask for the microphone, treating an unanswerable question as a refusal.
  ///
  /// A platform channel that throws is not permission to record. The one thing
  /// this must never do is let a capture proceed on an unknown answer.
  Future<bool> _mayUseMicrophone() async {
    try {
      return await recorder.hasPermission();
    } catch (_) {
      return false;
    }
  }

  /// Get the permission prompt over with before the first gesture.
  ///
  /// Called once when the shell appears. Without it the first press-and-hold
  /// races the system dialog: the hold threshold fires at 300 ms and promotes
  /// the state to a recording while the prompt is still up, so the recording
  /// screen appears over a microphone that has not been opened.
  ///
  /// Deliberately silent about a refusal. Being told off for a permission you
  /// have not yet been asked to use is noise; the message belongs on the press
  /// that needs it.
  Future<bool> primeMicrophone() => _mayUseMicrophone();

  /// Whether anything above digital zero has been captured. See
  /// [CaptureStatus.heardSound].
  bool _heardSound = false;

  /// Whether this frame contains a single non-zero byte.
  ///
  /// Bytes rather than samples, and it stops at the first one it finds: this
  /// runs on the capture path, and once a recording has heard something it is
  /// never asked again. A frame of PCM16 silence is a run of zero bytes
  /// whichever way it is sliced, so there is nothing to gain from decoding it
  /// into samples first.
  static bool _hasSignal(Uint8List frame) {
    for (final byte in frame) {
      if (byte != 0) return true;
    }
    return false;
  }

  /// What the microphone is doing right now (MA-24).
  ///
  /// A live getter rather than a field on [CaptureStatus], for the same reason
  /// [elapsed] is one: it changes on a timer inside the recorder, not on an
  /// arriving frame — and a capture that is delivering no frames is exactly
  /// the capture whose diagnostics somebody is reading.
  CaptureDiagnostics get diagnostics => recorder.diagnostics;

  /// Whether the current capture is known to have failed. Checked before a row
  /// is written, so a failure never becomes a silently empty note.
  bool _captureFailed = false;

  void _captureFailure(Object error) {
    _captureFailed = true;
    _holdTimer?.cancel();
    _holdTimer = null;

    // **Close the microphone.** A failure that arrives on the frame stream —
    // a revoked permission, a disk that filled, a microphone that opened and
    // then went silent — used to leave the recorder believing it was still
    // recording, because nothing told it otherwise. `Recorder.start` refuses
    // while a capture is open and refuses *quietly*, so the next press opened
    // nothing, raised nothing, and put the recording screen up over a
    // microphone that was never asked for. One failure turned the record
    // button into a decoration for the rest of the session, and only a restart
    // brought it back.
    //
    // **The file only goes if it is empty.** Not every capture failure is a
    // microphone that never opened: a disk that fills at minute twenty, or a
    // sink whose close fails, arrives here too — and by then the file holds
    // twenty minutes of somebody's meeting. Deleting that would break the one
    // promise this app makes about recordings (MA-ADR-08: the file is the
    // durable copy, complete even if the upload never starts) at exactly the
    // moment it matters most.
    //
    // Kept audio is not stranded. It has no outbox row, and the upload
    // worker's orphan recovery claims a file with no row — as a quick note,
    // never as a meeting, because consent cannot be inferred from a file.
    final keepAudio = recorder.bytesWritten > 0;
    final generation = _generation;
    unawaited(
      _queueCleanup(
        () => _reset(deleteFile: !keepAudio, forGeneration: generation),
      ),
    );

    value = CaptureStatus(
      state: CaptureState.idle,
      error: error,
      // The platform's own words, not a paraphrase. "Could not record" sent a
      // tester back to guess at permissions when the real cause was the
      // microphone refusing to open in the configuration we asked for — a
      // distinction the message has to carry, because the two have completely
      // different fixes and only one of them is the user's to make.
      hint: switch (error) {
        MicrophoneDenied() => MicrophoneDenied.message,
        // `MicrophoneSilent` is deliberately absent: since MA-23 nothing
        // raises it, because a microphone sending silence no longer ends a
        // recording. It is a diagnostic now, and it is read from
        // [diagnostics] on the recording screen instead.
        // A third fix again: nothing about the microphone is wrong, the audio
        // plugin has stopped answering, and only restarting the app clears it.
        MicrophoneUnresponsive() => MicrophoneUnresponsive.message,
        _ => 'Could not open the microphone: $error',
      },
    );
  }

  /// A tap resolved: throw the buffer away. Nothing about it reaches the
  /// outbox, and the file goes with it.
  Future<void> _discardCapture() async {
    await _reset(deleteFile: true, forGeneration: _generation);
  }

  Future<void> _tooShort() async {
    onTooShort?.call();
    // Straight to idle with the hint. Deleting the file is bookkeeping and
    // happens behind the user, who has already let go and wants to know why
    // nothing was kept.
    value = const CaptureStatus(
      state: CaptureState.idle,
      hint: 'Hold to record. Tap for a meeting.',
    );
    final generation = _generation;
    unawaited(
      _queueCleanup(() => _reset(deleteFile: true, forGeneration: generation)),
    );
  }

  Future<void> _finish() async {
    final uid = value.uid;
    final mode = value.mode;
    if (uid == null || mode == null) {
      await _reset(deleteFile: true);
      value = const CaptureStatus(state: CaptureState.idle);
      return;
    }

    if (_captureFailed) {
      // Nothing was captured, so there is nothing to queue. The failure has
      // already been reported, and an empty row would read as a note that was
      // made and then lost.
      await _reset(deleteFile: true, forGeneration: _generation);
      return;
    }

    value = value.copyWith(state: CaptureState.stopping);
    final duration = elapsed;
    _accumulated = duration;
    _runningSince = null;

    // The file is on disk either way — that is the whole of MA-ADR-08 — so a
    // recorder that throws on the way down must not stop the row being
    // written. Losing the row loses the recording just as thoroughly as
    // losing the file would.
    String? path;
    try {
      path = await recorder.stop();
    } catch (e) {
      value = value.copyWith(error: e);
    }
    // Detached rather than awaited: unsubscribing is bookkeeping, and nothing
    // that follows depends on it having finished. Awaiting a subscription's
    // cancel here also made the whole reset hostage to whichever zone the
    // stream was created in, which is a trap worth simply not standing in.
    unawaited(_frames?.cancel() ?? Future<void>.value());
    _frames = null;

    // Nothing reached the disk. **The recording is kept anyway (MA-23).**
    //
    // This used to delete the file and queue nothing, on the reasoning that an
    // empty recording is not a recording. It is not a recording, but it is
    // evidence: a phone whose microphone delivers nothing is the phone
    // somebody is trying to diagnose, and an app that erases every attempt
    // leaves them with nothing to look at and nothing to send. So the row is
    // written, the file stays, and both say plainly what happened.
    //
    // It is queued straight to `unsendable`, so nothing empty is ever
    // uploaded: there is no transcript in an empty file, and the pipeline
    // answering "no audio captured" minutes later is a slow way to be told
    // something the phone knew within two seconds.
    final capturedNothing = recorder.bytesWritten == 0;

    // Read again, on the other side of the await. A failure arriving while the
    // microphone was closing has already reported itself and already ordered
    // its own teardown, so carrying on would write an outbox row for it — and
    // if that teardown deleted the file, a row naming audio that is not there,
    // which is an upload that can only ever fail.
    if (_captureFailed) return;

    value = value.copyWith(state: CaptureState.finalising, elapsed: duration);

    // A meeting reaches the outbox only with consent. The DAO refuses it and
    // so does the database, but the value has to be right here for either to
    // let it through.
    final consentAt = mode == RecordingMode.meeting
        ? (_consented ? (_startedAt ?? _now()) : null)
        : null;

    await outbox.enqueue(
      LocalRecordingsCompanion.insert(
        uid: uid,
        mode: mode,
        startedAt: _startedAt ?? _now(),
        filePath: path ?? _path!,
        durationS: Value(duration.inSeconds),
        bytesTotal: Value(recorder.bytesWritten),
        chunksTotal: Value((recorder.bytesWritten / Chunker.chunkBytes).ceil()),
        consentAt: Value(consentAt),
        captureSource: Value(diagnostics.openedWith),
        peakLevel: Value(_meter.peak),
      ),
    );

    if (capturedNothing) {
      // Unsendable rather than queued: no retry will put audio into an empty
      // file, and a retryable row would sit at the head of the outbox blocking
      // every real recording behind it.
      await outbox.markUnsendable(
        uid,
        diagnostics.noAudioReason == null
            ? 'no audio was captured on this phone'
            : 'no audio was captured on this phone '
                  '(tried ${diagnostics.noAudioReason})',
      );
    }

    _consented = false;

    // **An empty recording goes back to idle, not to `queued`.** The row and
    // the file are kept either way — that is MA-23 — but `queued` is what the
    // shell watches to open the processing screen, and that screen would then
    // poll the server for a uid it is never going to be sent. A progress bar
    // that can only wait for ever is a worse answer than the hint.
    if (capturedNothing) {
      value = CaptureStatus(
        state: CaptureState.idle,
        hint:
            'No audio reached the app. The recording was kept so you can '
            'check it \u2014 it is in the library, and the microphone check '
            'in Device & account says why.',
      );
      return;
    }

    value = value.copyWith(state: CaptureState.queued, level: 0);
  }

  Future<void> _reset({bool deleteFile = false, int? forGeneration}) async {
    // Ordered for a capture that has since been replaced: leave the new one
    // alone.
    if (forGeneration != null && forGeneration != _generation) return;
    _holdTimer?.cancel();
    _holdTimer = null;
    _accumulated = Duration.zero;
    _highWater = Duration.zero;
    _runningSince = null;
    // Detached rather than awaited: unsubscribing is bookkeeping, and nothing
    // that follows depends on it having finished. Awaiting a subscription's
    // cancel here also made the whole reset hostage to whichever zone the
    // stream was created in, which is a trap worth simply not standing in.
    unawaited(_frames?.cancel() ?? Future<void>.value());
    _frames = null;
    if (deleteFile) {
      await recorder.cancel();
    } else {
      await recorder.stop();
    }
    _meter.reset();
    _frameSeq = 0;
    _pressedAt = null;
    _dragged = false;
    // Cleared here too, so a future path into _finish() cannot inherit a
    // consent that belonged to a previous recording.
    _consented = false;
  }

  /// Back to idle after a queued recording, so the next gesture can start.
  void acknowledge() {
    if (value.state == CaptureState.queued) {
      value = const CaptureStatus(state: CaptureState.idle);
    }
  }

  @override
  void dispose() {
    _holdTimer?.cancel();
    _frames?.cancel();
    super.dispose();
  }
}
