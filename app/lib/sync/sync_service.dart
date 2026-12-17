import 'dart:async';
import 'dart:io';

import '../api/failures.dart';
import '../api/recordings_api.dart';
import '../db/daos/recordings_dao.dart';
import '../db/database.dart';
import '../db/tables.dart';
import 'connectivity.dart';
import 'upload_worker.dart';

/// The thing that makes a queued recording leave the phone.
///
/// MA-08 built [UploadWorker] and nine tests for it. Nothing ever constructed
/// one. The outbox filled up correctly, the library showed "1 queued"
/// correctly, and no byte was ever sent — a recording made on the phone stayed
/// on the phone for ever, with every visible part of the system reporting that
/// it was on its way. This class is the missing half: it owns a worker, and it
/// decides when to run it.
///
/// **Four triggers, and no timer while there is nothing to do.** The
/// architecture rules out idle polling, so the worker runs when there is a
/// reason to think it would get somewhere:
///
/// 1. Start-up, after claiming any audio a killed process left behind.
/// 2. The outbox gaining a row that wants sending.
/// 3. The network appearing to come back ([NetworkWatcher]).
/// 4. The app returning to the foreground — [kick], called by the shell.
///
/// The one repeating timer is [confirmInterval], and it only runs while a
/// recording is actually uploaded and waiting on the server. It stops as soon
/// as none is.
class SyncService {
  SyncService({
    required this.worker,
    required this.outbox,
    required this.recordings,
    this.listAudioFiles,
    this.startedAtOf,
    this.onChanged,
    this.deletionAccount,
    this.cancelUpload,
    this.playbackPathsFor,
    this.deleteFile = _unlink,
    this.confirmInterval = const Duration(seconds: 10),
    Duration networkInterval = const Duration(seconds: 20),
    Future<bool> Function()? networkProbe,
  }) {
    _network = networkProbe == null
        ? NetworkWatcher(onBack: kick, interval: networkInterval)
        : NetworkWatcher(
            onBack: kick,
            interval: networkInterval,
            probe: networkProbe,
          );
  }

  final UploadWorker worker;
  final LocalRecordingsDao outbox;

  /// Used for one question only: has the note arrived yet? See
  /// [_confirmDelivered].
  final RecordingsApi recordings;

  /// Every audio file on disk, for the orphan sweep at start-up. Null in tests
  /// that have no filesystem to sweep.
  final Future<List<String>> Function()? listAudioFiles;

  /// When an orphaned file was recorded. Its modification time, in the app.
  final DateTime Function(String path)? startedAtOf;

  /// Something the user can see has changed — a recording became a note. The
  /// shell refreshes the library on this.
  final void Function()? onChanged;

  final String? deletionAccount;
  final Future<void> Function(String uid)? cancelUpload;
  final FutureOr<Iterable<String>> Function(String uid)? playbackPathsFor;
  final Future<void> Function(String path) deleteFile;

  final Duration confirmInterval;

  late final NetworkWatcher _network;
  StreamSubscription<List<LocalRecording>>? _outboxSub;
  Timer? _confirmTimer;
  bool _started = false;
  bool _stopped = false;
  bool _confirming = false;
  Future<void>? _deletionRun;

  /// Claim orphans, start watching, and drain whatever is already queued.
  ///
  /// The orphan sweep runs **once, here, before any recording can have
  /// started**. [UploadWorker.recoverOrphans] claims any audio file with no
  /// outbox row, and a recording that is still being made is exactly that —
  /// so running it at any later moment would queue a file the microphone is
  /// still writing into.
  Future<void> start() async {
    if (_started || _stopped) return;
    _started = true;
    _network.start();
    _outboxSub = outbox.watchAll().listen(_onOutboxChanged);
    await _recoverOrphans();
    await kick();
  }

  /// Try to move everything forward, now.
  ///
  /// Safe to call as often as you like: [UploadWorker.drain] collapses
  /// overlapping calls into the one already running, and cuts short a backoff
  /// rather than starting a second attempt beside it.
  Future<void> kick() async {
    if (_stopped) return;
    final deleting = _settleDeletions();
    await worker.drain();
    await deleting;
    await _confirmDelivered();
  }

  /// Sign-out, or switching servers. Stops the worker mid-backoff rather than
  /// leaving it to wake up against a server this phone is no longer signed in
  /// to.
  void stop() {
    if (_stopped) return;
    _stopped = true;
    worker.stop();
    _network.stop();
    _confirmTimer?.cancel();
    _confirmTimer = null;
    unawaited(_outboxSub?.cancel());
    _outboxSub = null;
  }

  void dispose() => stop();

  void _onOutboxChanged(List<LocalRecording> rows) {
    if (_stopped) return;

    // A recording was just queued, or a retry came due. The worker collapses
    // this into a drain already running, so an outbox that changes on every
    // acknowledged chunk does not start a second one.
    final wantsSending = rows.any(
      (r) =>
          r.state == RecordingState.queued ||
          r.state == RecordingState.retryPending,
    );
    if (wantsSending) unawaited(worker.drain());

    // Only poll while an upload or deletion has more work left.
    final awaiting = rows.any(
      (r) => r.state == RecordingState.processing || _canSettleDeletion(r),
    );
    if (awaiting) {
      _confirmTimer ??= Timer.periodic(confirmInterval, (_) {
        unawaited(_settleDeletions());
        unawaited(_confirmDelivered());
      });
    } else {
      _confirmTimer?.cancel();
      _confirmTimer = null;
    }
  }

  /// Ask the server whether each uploaded recording has become a note.
  ///
  /// This is the only step that lets local audio go, and it is deliberately
  /// the server's answer rather than an assumption: `markDone` fires on a
  /// `note_id` coming back from `/api/recordings/{uid}/progress`, and until
  /// one does, the file stays on the phone. A failure here is silent and
  /// retried — the recording is uploaded, the note is coming, and there is
  /// nothing for the user to do about a request that did not land.
  Future<void> _confirmDelivered() async {
    if (_stopped || _confirming) return;
    _confirming = true;
    try {
      var changed = false;
      for (final row in await outbox.awaitingConfirmation()) {
        if (_stopped) return;
        final RecordingProgress progress;
        try {
          progress = await recordings.progress(row.uid);
        } on ServerFailure catch (e) {
          if (e.status == 404) {
            // The server has no record of it (never had, or deleted), so it will
            // never become a note.
            // Move it out of `processing` so it stops looking stuck. The audio
            // stays on the phone; the user decides whether to delete it.
            await outbox.markUnsendable(row.uid, _noServerRecord);
          }
          // Any other server error is transient: try again next tick.
          continue;
        } catch (_) {
          // Unreachable, or signed out. The row keeps its audio and comes back
          // round on the next tick.
          continue;
        }
        final noteId = progress.noteId;
        if (noteId != null) {
          await worker.confirmStored(row.uid, noteId);
          changed = true;
        } else if (progress.transcript.isFailed) {
          // Transcription failed on the server. Same as above: never delete
          // the audio, just stop presenting the row as in progress.
          await outbox.markUnsendable(row.uid, _serverFailed);
        }
      }
      if (changed) onChanged?.call();
    } finally {
      _confirming = false;
    }
  }

  static const _serverFailed =
      'Server transcription failed. The audio is still on this phone.';
  static const _noServerRecord =
      'The server no longer has this recording. '
      'The audio is still on this phone.';

  /// Persist the choice before unlinking, so startup recovery never claims a
  /// discarded file. The UI can close while the network request is pending.
  Future<void> deletePending(String uid, {required bool cancelOnServer}) async {
    await outbox.markDeleting(
      uid,
      account: cancelOnServer ? deletionAccount : null,
    );
    unawaited(_settleDeletions());
  }

  bool _canSettleDeletion(LocalRecording row) =>
      row.state == RecordingState.deleted ||
      (row.state == RecordingState.deleting &&
          row.deletionAccount == deletionAccount &&
          cancelUpload != null);

  Future<void> _settleDeletions() {
    if (_stopped) return Future.value();
    return _deletionRun ??= _finishDeletions().whenComplete(() {
      _deletionRun = null;
    });
  }

  Future<void> _finishDeletions() async {
    for (final row in await outbox.awaitingDeletion()) {
      if (_stopped) return;
      final pcmGone = await _deleteAudio(row.filePath);
      var playbackGone = true;
      try {
        final paths = await playbackPathsFor?.call(row.uid) ?? const [];
        for (final path in paths) {
          if (!await _deleteAudio(path)) playbackGone = false;
        }
      } on Exception {
        // Keep the marker and retry if the platform could not find the cache.
        playbackGone = false;
      }
      if (_stopped) return;

      if (row.state == RecordingState.deleting) {
        if (!_canSettleDeletion(row)) continue;
        try {
          await cancelUpload!(row.uid);
        } on ApiFailure {
          // A timeout, old server or expired session is not an acknowledgement.
          continue;
        }
        if (_stopped) return;
        await outbox.markServerCancelled(row.uid);
        onChanged?.call();
      }
      if (pcmGone && playbackGone) {
        await outbox.removeCleanedDeletion(row.uid);
      }
    }
  }

  Future<bool> _deleteAudio(String path) async {
    try {
      await deleteFile(path);
      return true;
    } on FileSystemException {
      return false;
    }
  }

  static Future<void> _unlink(String path) async {
    try {
      await File(path).delete();
    } on PathNotFoundException {
      // Already gone, including after a crash between unlink and row removal.
    }
  }

  Future<void> _recoverOrphans() async {
    final list = listAudioFiles;
    final startedAt = startedAtOf;
    if (list == null || startedAt == null) return;
    try {
      final files = await list();
      if (files.isEmpty) return;
      await worker.recoverOrphans(audioFiles: files, startedAt: startedAt);
    } catch (_) {
      // A directory that cannot be read is not a reason for the app not to
      // start. Nothing has been lost — the files are still there for the next
      // launch.
    }
  }
}
