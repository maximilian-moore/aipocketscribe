import 'package:flutter/material.dart';

import '../../api/recordings_api.dart';
import '../../sync/draft_poller.dart';
import '../../theme/buttons.dart';
import '../../theme/theme.dart';
import '../../theme/tokens.dart';

/// "Writing it up" — the honest waiting screen (MA-12).
///
/// The final transcript runs `large-v3`, which is slower than real time and was
/// chosen for German quality, so a long meeting genuinely takes minutes after
/// it ends. The design's requirement is that the wait is made **legible rather
/// than hidden**: four rows, each saying what has actually happened, and no
/// invented progress anywhere.
///
/// Where the server reports no percentage, this shows the stage without a bar.
/// A fabricated bar that creeps to 99% and sits there is worse than no bar —
/// it turns "this takes a few minutes" into "this is broken".
class ProcessingScreen extends StatefulWidget {
  const ProcessingScreen({
    super.key,
    required this.api,
    required this.uid,
    required this.recordedBytes,
    required this.duration,
    this.onOpenNote,
    this.onBackToLibrary,
    this.pollInterval = const Duration(seconds: 3),
  });

  final RecordingsApi api;
  final String uid;

  /// Bytes actually written to disk. **Not a figure from a mock-up** — the
  /// design canvas labels a 38:04 recording as "61 MB", but at PCM16 / 16 kHz
  /// / mono it is 73,088,000 bytes, which [formatBytes] renders as "73 MB".
  /// Computing it is the difference between a number that is right and one
  /// that was drawn.
  final int recordedBytes;

  final Duration duration;
  final void Function(int noteId)? onOpenNote;
  final VoidCallback? onBackToLibrary;
  final Duration pollInterval;

  @override
  State<ProcessingScreen> createState() => _ProcessingScreenState();
}

class _ProcessingScreenState extends State<ProcessingScreen> {
  late final ProgressPoller _poller = ProgressPoller(
    api: widget.api,
    uid: widget.uid,
    interval: widget.pollInterval,
  );

  @override
  void initState() {
    super.initState();
    _poller.start();
  }

  @override
  void dispose() {
    _poller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: ValueListenableBuilder<RecordingProgress?>(
          valueListenable: _poller,
          builder: (context, progress, _) => Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('writing it up', style: PsType.heading(28)),
                const SizedBox(height: 6),
                Text(
                  '${_minutes(widget.duration)} captured. You can close the app.',
                  key: const Key('processing.subtitle'),
                  style: PsType.body(color: PsColors.muted),
                ),
                const SizedBox(height: 24),
                _StageRow(
                  key: const Key('processing.saved'),
                  title: 'Saved on this device',
                  // Done before this screen ever appears: the file is written
                  // as the audio arrives, so it is safe the moment recording
                  // stops (MA-ADR-08).
                  state: _RowState.done,
                  detail:
                      '${_clock(widget.duration)} · ${formatBytes(widget.recordedBytes)}'
                      ' · safe if you lose signal',
                ),
                _StageRow(
                  key: const Key('processing.uploaded'),
                  title: 'Uploaded',
                  state: progress?.upload.complete == true
                      ? _RowState.done
                      : _RowState.running,
                  // Not "streamed while you were talking" (MA-28). The
                  // audio goes up after the recording stops, which is what
                  // this row is watching happen.
                  detail: 'sent from this device',
                ),
                _StageRow(
                  key: const Key('processing.transcript'),
                  title: 'Final transcript',
                  state: _stateOf(progress?.transcript),
                  detail: _transcriptDetail(progress?.transcript),
                  percent: progress?.transcript.percent,
                ),
                _StageRow(
                  key: const Key('processing.enrich'),
                  title: 'Summary, topics, to-dos',
                  state: _stateOf(progress?.enrich),
                  detail: _enrichDetail(progress?.enrich),
                ),
                const Spacer(),
                PsPrimaryButton(
                  key: const Key('processing.openNote'),
                  label: 'Open the draft note',
                  expand: true,
                  // Disabled until the note actually exists. A button that
                  // opens nothing is worse than one that is visibly not ready
                  // yet.
                  onPressed: progress?.noteId == null
                      ? null
                      : () => widget.onOpenNote?.call(progress!.noteId!),
                ),
                const SizedBox(height: 10),
                PsGhostButton(
                  key: const Key('processing.back'),
                  label: 'Back to library',
                  expand: true,
                  onPressed: widget.onBackToLibrary,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  static _RowState _stateOf(StageProgress? stage) {
    if (stage == null) return _RowState.waiting;
    if (stage.isDone) return _RowState.done;
    if (stage.isFailed) return _RowState.failed;
    if (stage.isUnavailable) return _RowState.unavailable;
    if (stage.isWaiting) return _RowState.waiting;
    return _RowState.running;
  }

  static String _transcriptDetail(StageProgress? stage) {
    if (stage == null) return 'waiting for the upload to finish';
    if (stage.isDone) return 'done';
    if (stage.isFailed) return 'this recording could not be transcribed';
    if (stage.stage == 'draft') {
      return 'a rough draft is being made as it arrives';
    }
    // No estimate is offered where none exists. "large-v3 runs slower than
    // real time" is a true thing to say while waiting; "about 4 min left" when
    // nobody measured it is not.
    return stage.hasPercent
        ? 'large-v3 runs slower than real time'
        : 'large-v3 runs slower than real time · no estimate available';
  }

  static String _enrichDetail(StageProgress? stage) {
    if (stage == null) return 'starts once the transcript is final';
    if (stage.isDone) return 'done';
    if (stage.isUnavailable) {
      // Said plainly rather than left spinning. A meeting is never
      // keyword-extracted, so with no model there will be no summary — and the
      // transcript is unaffected, which is the part that matters.
      return 'no AI model is configured · the transcript is unaffected';
    }
    if (stage.isFailed) return 'summarising failed · the transcript was kept';
    return 'starts once the transcript is final';
  }

  static String _minutes(Duration d) {
    final minutes = d.inMinutes;
    if (minutes < 1) return '${d.inSeconds} seconds';
    return '$minutes ${minutes == 1 ? 'minute' : 'minutes'}';
  }

  static String _clock(Duration d) {
    final m = d.inMinutes.toString().padLeft(2, '0');
    final s = (d.inSeconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }
}

/// Bytes as a person would say them.
///
/// Decimal units, not binary. Both phone platforms label storage this way, so
/// a figure here divided by 1024 would disagree with the number the user reads
/// in their own settings app. It is also what makes the plan's own example
/// come out right: 38:04 of PCM16 / 16 kHz / mono is 73,088,000 bytes, which
/// is "73 MB" — the figure MA-12 specifies — and "70 MB" in binary units. The
/// point of computing this rather than copying the mock-up's "61 MB" was to
/// put a true number on screen; a third number would have missed it.
String formatBytes(int bytes) {
  if (bytes < 1000) return '$bytes B';
  const mb = 1000 * 1000;
  if (bytes < mb) return '${(bytes / 1000).round()} KB';
  final megabytes = bytes / mb;
  return megabytes >= 10
      ? '${megabytes.round()} MB'
      : '${megabytes.toStringAsFixed(1)} MB';
}

enum _RowState { waiting, running, done, failed, unavailable }

class _StageRow extends StatelessWidget {
  const _StageRow({
    super.key,
    required this.title,
    required this.state,
    required this.detail,
    this.percent,
  });

  final String title;
  final _RowState state;
  final String detail;
  final int? percent;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _Marker(state: state),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: PsType.sans(size: 15, weight: FontWeight.w600),
                ),
                const SizedBox(height: 2),
                Text(detail, style: PsType.mono(size: 12)),
                // A bar only where there is a real number behind it.
                if (percent != null) ...[
                  const SizedBox(height: 8),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(PsRadii.pill),
                    child: LinearProgressIndicator(
                      key: const Key('processing.bar'),
                      value: percent! / 100,
                      minHeight: 4,
                      backgroundColor: PsColors.line2,
                      valueColor: const AlwaysStoppedAnimation(PsColors.accent),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Marker extends StatelessWidget {
  const _Marker({required this.state});

  final _RowState state;

  @override
  Widget build(BuildContext context) {
    final (icon, colour) = switch (state) {
      _RowState.done => (Icons.check_circle, PsColors.ok),
      _RowState.running => (Icons.autorenew, PsColors.accent),
      _RowState.failed => (Icons.error_outline, PsColors.danger),
      _RowState.unavailable => (Icons.remove_circle_outline, PsColors.muted2),
      _RowState.waiting => (Icons.radio_button_unchecked, PsColors.muted2),
    };
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      child: Icon(icon, size: 20, color: colour),
    );
  }
}
