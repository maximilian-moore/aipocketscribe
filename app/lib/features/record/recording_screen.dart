import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../audio/recorder.dart';
import '../../capture/capture_controller.dart';
import '../../theme/buttons.dart';
import '../../theme/theme.dart';
import '../../theme/tokens.dart';
import 'live_waveform.dart';

/// The screen with no dashboard equivalent, and the one worth the most design
/// effort (design brief §5.5).
///
/// **It used to poll for a live transcript, and there has never been one to
/// poll for (MA-28).** The backend does support it — `/ingest` takes chunks as
/// they arrive and the draft endpoint transcribes whatever prefix has landed —
/// but the phone does not upload until the recording stops, so the panel asked
/// about a recording the server had never heard of and showed an empty box for
/// the whole take. The screen now says when transcription happens instead of
/// implying it is already under way. `DraftPoller` and the endpoint are both
/// kept for MA-29, which is where uploading during capture would go.
///
/// What is left is the honest part, and it is what the screen is for: a timer,
/// a ring and a ribbon that move only when audio is genuinely arriving.
class RecordingScreen extends StatefulWidget {
  const RecordingScreen({
    super.key,
    required this.controller,
    this.onFinished,
    this.onAborted,
    this.showDiagnostics = false,
  });

  final CaptureController controller;

  /// Whether to show the capture diagnostics line (MA-24). Off by default: it
  /// is a line of numbers, and most recordings do not need one.
  final bool showDiagnostics;

  /// Called once the recording is queued, so the caller can move on to the
  /// processing screen.
  final void Function(String uid)? onFinished;

  /// Called when the recording ended without reaching the outbox — cancelled,
  /// too short, or a microphone that would not open.
  ///
  /// Without this the screen simply stayed up after a failure, showing a timer
  /// counting off the wall clock over a microphone that was never opened. That
  /// is the exact shape of the bug this screen is supposed to make impossible:
  /// a recording that looks like it is working and is not.
  final VoidCallback? onAborted;

  @override
  State<RecordingScreen> createState() => _RecordingScreenState();
}

/// The states that mean this recording is over and produced nothing.
const _abortedStates = {
  CaptureState.idle,
  CaptureState.cancelled,
  CaptureState.tooShort,
};

class _RecordingScreenState extends State<RecordingScreen> {
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onCapture);
    // The clock ticks on its own rather than on audio frames arriving. Tying
    // the displayed time to frame delivery means a stalled microphone shows a
    // frozen timer and gives the user no clue that anything is wrong.
    _ticker = Timer.periodic(
      const Duration(milliseconds: 250),
      (_) => setState(() {}),
    );
  }

  @override
  void dispose() {
    _ticker?.cancel();
    widget.controller.removeListener(_onCapture);
    super.dispose();
  }

  /// Set once this screen has handed control back, so a later notification
  /// cannot pop a second route out from under whatever replaced it.
  bool _left = false;

  void _onCapture() {
    final status = widget.controller.value;
    if (!_left) {
      if (status.state == CaptureState.queued && status.uid != null) {
        _left = true;
        widget.onFinished?.call(status.uid!);
      } else if (_abortedStates.contains(status.state)) {
        _left = true;
        widget.onAborted?.call();
      }
    }
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final status = widget.controller.value;
    final paused = status.state == CaptureState.paused;
    // A held quick note lasts exactly as long as the press, so there is
    // nothing for Pause to do — and a button that does nothing is worse than
    // no button. Stop takes the full width instead, and it now works.
    final held = status.state == CaptureState.recordingHeld;

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            _StateAnnouncement(state: status.state),
            _Header(paused: paused),
            const SizedBox(height: 8),
            _PulseRing(level: paused ? 0 : status.level, paused: paused),
            const SizedBox(height: 14),
            _ElapsedTimer(elapsed: widget.controller.elapsed),
            const SizedBox(height: 10),
            // Advances on `frameSeq`, which only an arriving audio frame
            // bumps. The ticker below rebuilds four times a second whether or
            // not audio arrived, and appending on those ticks would paint a
            // healthy ribbon over a stalled microphone.
            LiveWaveform(
              key: const Key('recording.waveform'),
              level: status.level,
              frozen: paused,
              seq: status.frameSeq,
              height: 68,
              barCount: 40,
              barWidth: 4,
              barSpacing: 3,
              minBarHeight: 4,
            ),
            if (paused) const _PausedNotice(),
            const SizedBox(height: 12),
            // The flexible half. Everything above it is fixed height, so
            // anything added there overflows a short phone.
            Expanded(
              child: Column(
                children: [
                  if (widget.showDiagnostics && !paused)
                    _DiagnosticsLine(
                      diagnostics: widget.controller.diagnostics,
                      capturedBytes: status.capturedBytes,
                      level: status.level,
                      peak: status.peak,
                      elapsed: widget.controller.elapsed,
                    ),
                  const Expanded(child: _WhenItIsWrittenUp()),
                ],
              ),
            ),
            _Controls(
              paused: paused,
              pausable: !held,
              onStop: widget.controller.stop,
              onPause: widget.controller.pause,
              onResume: widget.controller.resume,
            ),
            const SizedBox(height: 16),
          ],
        ),
      ),
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.paused});

  final bool paused;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
      child: Text(
        // **Not "streaming to server", which is what it used to say.** The
        // phone uploads when the recording stops (MA-28), so a header
        // promising a live upload was describing something that has never
        // happened — and it was the reason an empty transcript panel below it
        // read as a fault rather than as nothing to show yet.
        paused ? 'paused · the microphone is closed' : 'recording',
        key: const Key('recording.header'),
        textAlign: TextAlign.center,
        style: PsType.mono(size: 12, color: PsColors.muted),
      ),
    );
  }
}

/// Says what the recording is doing, for a screen reader (MA-17).
///
/// A live region rather than `SemanticsService.announce`, which is deprecated
/// and, more to the point, fires once: somebody who reaches the screen a
/// second after it opened would never hear that a recording is running. A
/// region is a property of the screen and can be read at any time, and it is
/// re-announced when its label changes — which is exactly what a state change
/// is.
///
/// Zero-sized because it is not for anybody's eyes. The same states are
/// already visible in the ring, the timer and the waveform.
class _StateAnnouncement extends StatelessWidget {
  const _StateAnnouncement({required this.state});

  final CaptureState state;

  static String labelFor(CaptureState state) => switch (state) {
    CaptureState.recordingHeld ||
    CaptureState.recordingHandsFree => 'Recording.',
    CaptureState.paused => 'Paused. Nothing is being captured.',
    CaptureState.stopping ||
    CaptureState.finalising => 'Stopping the recording.',
    CaptureState.queued => 'Recording saved. It is on its way to the server.',
    _ => 'Not recording.',
  };

  @override
  Widget build(BuildContext context) {
    return Semantics(
      key: const Key('recording.announcement'),
      liveRegion: true,
      label: labelFor(state),
      child: const SizedBox.shrink(),
    );
  }
}

/// The pulse ring: breathing with the voice, not strobing at it.
class _PulseRing extends StatelessWidget {
  const _PulseRing({required this.level, required this.paused});

  final double level;
  final bool paused;

  @override
  Widget build(BuildContext context) {
    const base = 132.0;
    // Bounded growth, and eased: a ring driven linearly by amplitude jumps on
    // every consonant, which reads as strobing rather than breathing.
    final ring = base * (1 + math.sqrt(level.clamp(0, 1)) * 0.35);
    final colour = paused ? PsColors.muted : PsColors.accent;

    return SizedBox(
      height: base * 1.45,
      child: Center(
        child: Stack(
          alignment: Alignment.center,
          children: [
            AnimatedContainer(
              key: const Key('recording.pulseRing'),
              duration: const Duration(milliseconds: 140),
              curve: Curves.easeOut,
              width: paused ? base : ring,
              height: paused ? base : ring,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: colour.withValues(alpha: 0.14),
              ),
            ),
            Container(
              width: base * 0.62,
              height: base * 0.62,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: colour,
                boxShadow: paused ? const [] : PsShadows.accentGlow,
              ),
              child: Icon(
                paused ? Icons.pause : Icons.mic_none,
                color: PsColors.onFill,
                size: 34,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _ElapsedTimer extends StatelessWidget {
  const _ElapsedTimer({required this.elapsed});

  final Duration elapsed;

  @override
  Widget build(BuildContext context) {
    final minutes = elapsed.inMinutes.toString().padLeft(2, '0');
    final seconds = (elapsed.inSeconds % 60).toString().padLeft(2, '0');
    return Text(
      '$minutes:$seconds',
      key: const Key('recording.elapsed'),
      style: PsType.mono(
        size: 38,
        color: PsColors.ink,
        weight: FontWeight.w500,
      ),
    );
  }
}

class _PausedNotice extends StatelessWidget {
  const _PausedNotice();

  @override
  Widget build(BuildContext context) {
    // A live region rather than a one-off announcement: the state is a
    // property of the screen, not an event, so a screen reader that arrives
    // late still finds out. `SemanticsService.announce` is also deprecated.
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Semantics(
        liveRegion: true,
        label: 'Paused. Nothing is being captured right now.',
        child: Text(
          'nothing is being captured right now',
          key: const Key('recording.pausedNotice'),
          style: PsType.body(color: PsColors.muted),
        ),
      ),
    );
  }
}

class _Controls extends StatelessWidget {
  const _Controls({
    required this.paused,
    required this.pausable,
    required this.onStop,
    required this.onPause,
    required this.onResume,
  });

  final bool paused;

  /// Whether pausing means anything for this recording. False for a quick note
  /// being held: the press is the recording.
  final bool pausable;

  final Future<void> Function() onStop;
  final Future<void> Function() onPause;
  final Future<void> Function() onResume;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24),
      child: Row(
        children: [
          if (pausable) ...[
            Expanded(
              child: PsGhostButton(
                key: const Key('recording.pause'),
                label: paused ? 'Resume' : 'Pause',
                expand: true,
                onPressed: () => paused ? onResume() : onPause(),
              ),
            ),
            const SizedBox(width: 12),
          ],
          Expanded(
            child: PsPrimaryButton(
              key: const Key('recording.stop'),
              label: 'Stop',
              expand: true,
              onPressed: () => onStop(),
            ),
          ),
        ],
      ),
    );
  }
}

/// What the microphone is actually doing, in numbers (MA-24).
///
/// Off by default, and the only thing on this screen written for somebody
/// diagnosing rather than recording. It exists because "it didn't work" and
/// "src mic · 0 KB · lvl 0.00 · peak 0.00" are very different bug reports, and
/// only one of them can be acted on.
///
/// **It never decides anything.** Every number here is an observation; the
/// recording runs to the end whatever they say. That separation is MA-23, and
/// it is the whole reason the figures can be trusted — a diagnostic that ends
/// the recording it is measuring destroys its own evidence.
class _DiagnosticsLine extends StatelessWidget {
  const _DiagnosticsLine({
    required this.diagnostics,
    required this.capturedBytes,
    required this.level,
    required this.peak,
    required this.elapsed,
  });

  final CaptureDiagnostics diagnostics;
  final int capturedBytes;
  final double level;
  final double peak;
  final Duration elapsed;

  static String _clock(Duration d) {
    final m = d.inMinutes.toString().padLeft(2, '0');
    final s = (d.inSeconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final source = diagnostics.openedWith.isEmpty
        ? 'opening'
        : diagnostics.openedWith;
    final kb = (capturedBytes / 1024).toStringAsFixed(0);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
      child: Column(
        children: [
          Text(
            'src $source · $kb KB · lvl ${level.toStringAsFixed(2)} · '
            'peak ${peak.toStringAsFixed(2)} · ${_clock(elapsed)}',
            key: const Key('recording.diagnostics'),
            textAlign: TextAlign.center,
            style: PsType.mono(size: 11, color: PsColors.muted2),
          ),
          if (diagnostics.heardNothing) ...[
            const SizedBox(height: 4),
            Text(
              // Deliberately not an alarm, and deliberately not a verdict. It
              // used to be a red strip that arrived two seconds in, over a
              // recording the app was about to end; it is now a note about
              // what has happened so far, on a recording that continues.
              'no audio yet · tried ${diagnostics.noAudioReason}',
              key: const Key('recording.noAudioNote'),
              textAlign: TextAlign.center,
              style: PsType.mono(size: 11, color: PsColors.tintInk),
            ),
          ],
        ],
      ),
    );
  }
}

/// Says when the words appear, instead of pretending they already are.
///
/// The panel here used to poll for a live transcript of a recording the server
/// had not been sent yet, so it showed an empty box for the whole take (MA-28).
/// One sentence that is true beats a live feature that is not connected to
/// anything.
class _WhenItIsWrittenUp extends StatelessWidget {
  const _WhenItIsWrittenUp();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Text(
          'The transcript is written when you stop. The audio is saved on '
          'this phone first, so nothing is lost if the network is not there.',
          key: const Key('recording.transcriptLater'),
          textAlign: TextAlign.center,
          style: PsType.mono(size: 12, color: PsColors.muted),
        ),
      ),
    );
  }
}
