import 'dart:async';

import 'package:flutter/material.dart';

import '../../api/audio_api.dart';
import '../../audio/playback.dart';
import '../../db/database.dart';
import '../../db/tables.dart';
import '../../theme/buttons.dart';
import '../../theme/theme.dart';
import '../../theme/tokens.dart';
import 'audio_player.dart';

/// A recording that has not become a note yet, opened (MA-22).
///
/// **Its job is to be honest about a recording nobody can read yet**, and to
/// let you listen to it anyway. Before this, a queued recording was a row that
/// could not be tapped: the library said "queued" and there was no way to find
/// out whether the file behind it held a meeting, silence, or nothing at all.
/// Everything on this sheet is either a fact the outbox row already knows or
/// audio from the phone's own disk — nothing here asks the server, so it works
/// in a lift with the radio off, which is exactly where a recording that will
/// not upload is usually being examined.
class PendingSheet extends StatefulWidget {
  const PendingSheet({
    super.key,
    required this.recording,
    this.local,
    this.newPlayer,
    this.onRetry,
    this.onDelete,
    this.canReadAudio,
  });

  final LocalRecording recording;

  /// Wraps the raw capture in a WAV header so it can be played. Null hides the
  /// player rather than offering a control that can only fail.
  final LocalAudio? local;
  final AudioPlayback Function()? newPlayer;

  /// Try the outbox again now. Absent for a recording no retry can help.
  final Future<void> Function()? onRetry;

  /// Delete the row and the audio. Returns once it is gone.
  final Future<void> Function()? onDelete;
  final Future<bool> Function()? canReadAudio;

  @override
  State<PendingSheet> createState() => _PendingSheetState();
}

class _PendingSheetState extends State<PendingSheet> {
  LocalRecording get recording => widget.recording;

  /// Built once and held.
  ///
  /// **A `StatelessWidget` cannot own this.** Building the player inside
  /// `build()` made a second one on every rebuild — a system text-scale change
  /// while the sheet is open was enough — and neither was disposed: the first
  /// kept playing with nothing able to stop it, while the controls drove an
  /// empty one. `NoteSheet` holds its player for the same reason.
  late final RecordingPlayer? _player = _buildPlayer();

  bool _deletionRequested = false;

  bool get _canPlay => !_deletionRequested && !recording.state.isDeletion;

  @override
  void didUpdateWidget(PendingSheet oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (recording.state.isDeletion && !oldWidget.recording.state.isDeletion) {
      _player?.player.pause().ignore();
    }
  }

  bool get _isMeeting => recording.mode == RecordingMode.meeting;

  /// Whether this recording can be deleted from the phone.
  ///
  /// Every pending state can. A `processing` row can be stuck for ever when
  /// the server failed or lost it, so hiding Delete there trapped it in the
  /// library; the confirmation for that state says plainly that a note may
  /// still appear. `done` is already a note and is deleted from the note.
  bool get _deletable =>
      recording.state != RecordingState.done && !recording.state.isDeletion;

  bool get _processing => recording.state == RecordingState.processing;
  bool get _deleting => recording.state == RecordingState.deleting;

  /// Whether trying again could possibly change anything.
  ///
  /// `failed` is where the worker puts a recording it has given up on — a
  /// meeting with no record of consent, an empty capture, a missing file — and
  /// none of those get better by asking again. Offering a button that cannot
  /// work is worse than not offering one.
  ///
  /// For `processing`, "again" means asking the server for its status now
  /// rather than waiting for the next periodic check.
  bool get _retryable =>
      recording.state == RecordingState.queued ||
      recording.state == RecordingState.retryPending ||
      recording.state == RecordingState.uploading ||
      _processing ||
      _deleting;

  static String _clock(Duration d) {
    final m = d.inMinutes.toString().padLeft(2, '0');
    final s = (d.inSeconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  static String _size(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).round()} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  /// What this recording is waiting for, in the row's own words.
  (String, String) get _status {
    final reason = recording.lastError?.trim();
    return switch (recording.state) {
      RecordingState.queued => (
        'Waiting to upload',
        'The audio is safe on this phone.',
      ),
      RecordingState.uploading => (
        'Uploading',
        recording.chunksTotal > 0
            ? 'Chunk ${(recording.chunksAcked + 1).clamp(1, recording.chunksTotal)} '
                  'of ${recording.chunksTotal}.'
            : 'Sending now.',
      ),
      RecordingState.retryPending => (
        'The last attempt failed',
        reason == null || reason.isEmpty
            ? 'It will try again.'
            : '$reason\nIt will try again.',
      ),
      RecordingState.processing => (
        'Uploaded',
        'The server is transcribing it. The note appears when it is done.',
      ),
      RecordingState.failed => (
        'Not sent',
        reason == null || reason.isEmpty
            ? 'The audio is still on this phone.'
            : '$reason\nThe audio is still on this phone.',
      ),
      RecordingState.deleting => (
        'Deletion pending',
        'This phone is waiting for the server to confirm deletion. '
            'It will try again when you reconnect.',
      ),
      RecordingState.deleted => ('Deleted', 'Cleaning up audio on this phone.'),
      RecordingState.done => ('Done', 'This recording is a note now.'),
    };
  }

  bool get _bad =>
      recording.state == RecordingState.failed ||
      recording.state == RecordingState.retryPending;

  @override
  Widget build(BuildContext context) {
    final (title, detail) = _status;

    return DraggableScrollableSheet(
      initialChildSize: 0.6,
      minChildSize: 0.4,
      maxChildSize: 0.92,
      expand: false,
      builder: (context, scroll) => Container(
        decoration: const BoxDecoration(
          color: PsColors.paper,
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        child: Column(
          children: [
            const _Grabber(),
            Expanded(
              child: ListView(
                controller: scroll,
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 28),
                children: [
                  Text(
                    _isMeeting ? 'Meeting' : 'Quick note',
                    key: const Key('pending.title'),
                    style: PsType.sans(size: 22, weight: FontWeight.w600),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '${_clock(Duration(seconds: recording.durationS))} · '
                    '${_size(recording.bytesTotal)} · '
                    '${_when(recording.startedAt)}',
                    key: const Key('pending.meta'),
                    style: PsType.mono(size: 12, color: PsColors.muted),
                  ),
                  const SizedBox(height: 16),
                  _statusBlock(title, detail),
                  const SizedBox(height: 16),
                  if (_player != null)
                    Offstage(
                      offstage: recording.state.isDeletion,
                      child: _player,
                    ),
                  if (!recording.state.isDeletion) ...[
                    _placeholder(
                      'Transcript',
                      recording.state == RecordingState.processing
                          ? 'Being transcribed now. It appears here as a note '
                                'when the server is done.'
                          : 'Not transcribed yet — this recording has not '
                                'reached the server.',
                      const Key('pending.transcript'),
                    ),
                    const SizedBox(height: 14),
                    _placeholder(
                      'Summary',
                      'No summary yet. It is written after transcription.',
                      const Key('pending.summary'),
                    ),
                    if (recording.captureSource.isNotEmpty ||
                        recording.peakLevel > 0) ...[
                      const SizedBox(height: 14),
                      _diagnostics(),
                    ],
                  ],
                  const SizedBox(height: 22),
                  _actions(context),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  RecordingPlayer? _buildPlayer() {
    final local = widget.local;
    final newPlayer = widget.newPlayer;
    if (recording.state.isDeletion || local == null || newPlayer == null) {
      return null;
    }
    // A recording with nothing in it still gets a player. It produces silence,
    // which is the answer somebody opening it is looking for (MA-23).
    return RecordingPlayer(
      source: () => local.playableCopy(
        recording.uid,
        recording.filePath,
        mayRead: () async =>
            _canPlay && (await widget.canReadAudio?.call() ?? true) && _canPlay,
      ),
      player: newPlayer(),
      canPlay: () => _canPlay,
      totalDuration: Duration(seconds: recording.durationS),
    );
  }

  Widget _statusBlock(String title, String detail) {
    final colour = _bad ? PsColors.danger : PsColors.chipInk;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: _bad ? PsColors.dangerTint : PsColors.chipBg,
        borderRadius: BorderRadius.circular(PsRadii.card),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            key: const Key('pending.statusTitle'),
            style: PsType.sans(
              size: 15,
              weight: FontWeight.w600,
            ).copyWith(color: colour),
          ),
          const SizedBox(height: 4),
          Text(
            detail,
            key: const Key('pending.statusDetail'),
            style: PsType.mono(size: 12, color: colour),
          ),
        ],
      ),
    );
  }

  /// A placeholder that is visibly one.
  ///
  /// Muted and italic, never styled like content: a person who opens a queued
  /// recording and sees an empty transcript panel drawn like a real one has
  /// been told the recording is empty, which is a different and much worse
  /// claim than "not yet".
  Widget _placeholder(String heading, String body, Key key) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          heading.toUpperCase(),
          style: PsType.mono(size: 11, color: PsColors.muted2),
        ),
        const SizedBox(height: 5),
        Text(
          body,
          key: key,
          style: PsType.body(color: PsColors.muted)
              .copyWith(fontStyle: FontStyle.italic),
        ),
      ],
    );
  }

  /// What the microphone was doing when this was recorded (MA-24).
  Widget _diagnostics() {
    final source = recording.captureSource.isEmpty
        ? 'not recorded'
        : recording.captureSource;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: PsColors.chipBg,
        borderRadius: BorderRadius.circular(PsRadii.card),
      ),
      child: Text(
        'src $source · peak ${recording.peakLevel.toStringAsFixed(2)} · '
        '${_size(recording.bytesTotal)}',
        key: const Key('pending.diagnostics'),
        style: PsType.mono(size: 11, color: PsColors.chipInk),
      ),
    );
  }

  Widget _actions(BuildContext context) {
    final retry = widget.onRetry;
    final delete = widget.onDelete;
    return Column(
      children: [
        if (retry != null && _retryable)
          PsGhostButton(
            key: const Key('pending.retry'),
            label: _deleting
                ? 'Retry deletion'
                : _processing
                ? 'Check status now'
                : 'Try uploading now',
            expand: true,
            onPressed: () => unawaited(retry()),
          ),
        if (retry != null && _retryable && delete != null && _deletable)
          const SizedBox(height: 10),
        if (delete != null && _deletable)
          PsDangerButton(
            key: const Key('pending.delete'),
            label: 'Delete this recording',
            expand: true,
            onPressed: () => unawaited(_confirmDelete(context, delete)),
          ),
      ],
    );
  }

  Future<void> _confirmDelete(
    BuildContext context,
    Future<void> Function() delete,
  ) async {
    final navigator = Navigator.of(context);
    // Read before the dialog: the row can change while it is open.
    final processing = _processing;
    final agreed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        key: const Key('pending.confirmDelete'),
        backgroundColor: PsColors.card,
        title: Text(
          'Delete this recording?',
          style: PsType.sans(size: 17, weight: FontWeight.w600),
        ),
        content: Text(
          processing
              ? 'This cannot be undone. This deletes the local recording. '
                    'If the server finishes writing it up, you can delete the '
                    'note from the library.'
              : 'This cannot be undone. This removes the local recording. '
                    'The app will ask the server to delete any audio or note '
                    'it received and retry until the server confirms.',
          style: PsType.body(color: PsColors.muted),
        ),
        actions: [
          TextButton(
            key: const Key('pending.confirmDelete.cancel'),
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Keep it'),
          ),
          TextButton(
            key: const Key('pending.confirmDelete.ok'),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (agreed != true || !mounted) return;
    _deletionRequested = true;
    _player?.player.pause().ignore();
    try {
      await delete();
      if (navigator.mounted) navigator.pop();
    } catch (_) {
      _deletionRequested = false;
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not save your deletion. Try again.'),
          ),
        );
      }
    }
  }

  static String _when(DateTime at) {
    final local = at.toLocal();
    final d = local.day.toString().padLeft(2, '0');
    final m = local.month.toString().padLeft(2, '0');
    final h = local.hour.toString().padLeft(2, '0');
    final min = local.minute.toString().padLeft(2, '0');
    return '$d/$m $h:$min';
  }
}

class _Grabber extends StatelessWidget {
  const _Grabber();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 38,
      height: 4,
      margin: const EdgeInsets.symmetric(vertical: 10),
      decoration: BoxDecoration(
        color: PsColors.line,
        borderRadius: BorderRadius.circular(2),
      ),
    );
  }
}
