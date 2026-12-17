import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../api/failures.dart';
import '../api/ingest_api.dart';
import '../audio/chunker.dart';

import '../db/daos/recordings_dao.dart';
import '../db/database.dart';
import '../db/tables.dart';
import 'backoff.dart';

/// Drains the outbox, one recording at a time, oldest first (architecture §7).
///
/// The rules it exists to keep:
///
/// * **Audio is never discarded because an upload failed.** A failed upload is
///   the one moment a recording exists only on this phone, so nothing here
///   deletes a file until the server has confirmed the note.
/// * **`chunksAcked` advances only after a 2xx.** That makes the resume point
///   crash-safe by construction: whatever is recorded as acknowledged really
///   was.
/// * **A meeting without consent is never transmitted.** The DAO and the
///   database both refuse to store one, and this refuses to send one — three
///   independent guards on the property that, if it fails, means recording
///   people who were never asked.
class UploadWorker {
  UploadWorker({
    required this.db,
    required this.ingest,
    required this.deviceId,
    this.readFile = _readFile,
    this.deleteFile = _deleteFile,
    this.chunkBytes = Chunker.chunkBytes,
    this.onUnauthorized,
    Future<void> Function(Duration)? sleep,
  }) : _sleep = sleep ?? _realSleep;

  final PsDatabase db;
  final IngestApi ingest;

  /// Identifies this phone on `/ingest`. The account comes from the device
  /// token, never from this.
  final String deviceId;

  /// Injected so the worker is testable without a filesystem.
  final Future<Uint8List> Function(String path) readFile;
  final Future<void> Function(String path) deleteFile;
  final int chunkBytes;

  /// Called when the server rejects this phone's device token.
  ///
  /// Returns whether a fresh one was obtained. A revoked token is not a
  /// transient failure — MA-03's own acceptance is that the phone re-registers
  /// and carries on — and without this hook `UnauthorizedFailure` fed straight
  /// into the same exponential backoff as a network blip, so a revoked device
  /// retried the same dead credential forever and stalled everything behind it.
  final Future<bool> Function()? onUnauthorized;

  final Future<void> Function(Duration) _sleep;

  LocalRecordingsDao get _outbox => db.localRecordingsDao;

  bool _draining = false;
  bool _stopped = false;

  /// Completed to cut a backoff short.
  ///
  /// The sleep between retries can be five minutes. Without something to
  /// interrupt it, `stop()` was not observed for that long — which sign-out
  /// and switching servers both rely on — and a recording queued during the
  /// wait sat undrained until an unrelated trigger happened along.
  Completer<void>? _wake;

  /// What the app bar's quiet "2 queued" count reads.
  Stream<int> get pendingCount => _outbox.watchPendingCount();

  /// Work through everything queued.
  ///
  /// Safe to call whenever: on launch, when a recording is queued, and when
  /// the network comes back. Overlapping calls collapse into the one already
  /// running rather than uploading the same chunk twice.
  Future<void> drain() async {
    if (_draining) {
      // Something was queued while a backoff was sleeping. Cut it short rather
      // than making the new recording wait out a delay it had nothing to do
      // with.
      _wake?.complete();
      return;
    }
    _draining = true;
    // A worker from a rebuilt sync service may still have a chunk on the wire
    // for this database: `stop()` is only seen between chunks. Wait for its
    // drain to end first, so the reset below never takes a row it still owns.
    final previous = _drainsByDb[db];
    final done = Completer<void>();
    _drainsByDb[db] = done.future;
    try {
      if (previous != null) await previous;
      if (_stopped) return;
      // This call owns the drain, and no earlier drain on this database is
      // still running, so any row still marked `uploading` was left by a
      // killed process. Put it back in the queue before looking.
      await _outbox.resetStaleUploading();
      while (!_stopped) {
        final next = await _outbox.nextPending();
        if (next == null) return;
        final sent = await _upload(next);
        if (!sent) {
          // Backed off. Look once more before giving up, because a recording
          // queued during the wait would otherwise sit here until an unrelated
          // trigger came along — but stop if the head of the queue is still
          // the row that just failed. Retrying it in a tight loop is what a
          // backoff exists to prevent, and the network watcher and the next
          // enqueue are what bring the worker back.
          if (_stopped) return;
          final after = await _outbox.nextPending();
          if (after == null || after.uid == next.uid) return;
        }
      }
    } finally {
      _draining = false;
      done.complete();
      if (identical(_drainsByDb[db], done.future)) _drainsByDb[db] = null;
    }
  }

  /// The drain running on each database, across every worker in the process.
  static final Expando<Future<void>> _drainsByDb = Expando('drains');

  void stop() {
    _stopped = true;
    _wake?.complete();
  }

  /// Upload one recording. Returns whether to carry straight on to the next.
  Future<bool> _upload(LocalRecording recording) async {
    // Belt and braces on the one property worth three guards. A row like this
    // should not exist — the DAO refuses to write it and a database trigger
    // refuses to store it — so finding one means something is wrong, and the
    // safe response is to leave it alone rather than transmit it.
    if (recording.mode == RecordingMode.meeting &&
        recording.consentAt == null) {
      debugPrint(
        'upload: refusing to send meeting ${recording.uid} with no consent',
      );
      // Unsendable rather than failed: no amount of retrying will produce a
      // consent that was never given, and a retryable row would come straight
      // back to the head of the queue and stop everything behind it.
      await _outbox.markUnsendable(
        recording.uid,
        'not uploaded: this meeting has no record of consent',
      );
      return true;
    }

    final Uint8List audio;
    try {
      audio = await readFile(recording.filePath);
    } catch (e) {
      // The file is gone or unreadable. Retrying will not conjure it back, but
      // the row stays so the user can see what happened rather than a
      // recording quietly vanishing from the list.
      // Also permanent: retrying will not conjure the file back. The row
      // stays so the user can see what happened rather than watching a
      // recording quietly disappear from the list.
      await _outbox.markUnsendable(
        recording.uid,
        'the audio file could not be read',
      );
      return true;
    }

    final chunks = _split(audio);
    var startAt = recording.chunksAcked;

    if (startAt == 0) {
      // **Every first attempt starts here, so every first attempt used to die
      // here.** The resume probe caught `UnauthorizedFailure` alongside every
      // other `ApiFailure` and answered null, which this reported as "server
      // unreachable" before backing off. A phone whose device token was
      // missing or revoked therefore retried for ever, and every visible part
      // of the app blamed the network — while `onUnauthorized`, the
      // re-registration that would have fixed it in one round trip, was wired
      // only into the chunk send below and never ran.
      ResumePoint? resumed;
      for (var attempt = 0; attempt < 2 && resumed == null; attempt++) {
        try {
          resumed = await ingest.resumePoint(recording.uid);
        } on UnauthorizedFailure catch (e) {
          final recovered =
              attempt == 0 && (await onUnauthorized?.call() ?? false);
          if (!recovered) {
            await _outbox.markUnsendable(
              recording.uid,
              'this phone is no longer paired with the server: ${e.message}',
            );
            return true;
          }
        } on ApiFailure catch (e) {
          // The server's own words. "Server unreachable" for an untrusted
          // certificate or a 500 sends somebody to look at their Wi-Fi for a
          // fault that was never there.
          return await _backOff(recording, e.message);
        }
      }
      if (resumed == null) {
        return await _backOff(recording, const UnreachableFailure().message);
      }
      if (resumed.complete) {
        // Already assembled server-side — a previous attempt got there. Nothing
        // to send.
        await _outbox.markProcessing(recording.uid);
        return true;
      }
      if (resumed.canResumeWith(chunkBytes) &&
          resumed.nextSeq < chunks.length) {
        startAt = resumed.nextSeq;
      }
    }

    for (var seq = startAt; seq < chunks.length; seq++) {
      if (_stopped) return false;
      // **The row is re-read every chunk, and its absence ends the upload.**
      // The audio was read into memory before this loop, so without this a
      // recording deleted mid-upload went on being sent to the end — final
      // chunk included — and became a note the user had just been told would
      // never exist. `markChunkAcked` and `markProcessing` update nothing when
      // the row is gone, so the only visible result was the note.
      final current = await _outbox.byUid(recording.uid);
      if (_stopped) return false;
      if (current == null) {
        await _discardServerSide(recording.uid);
        return true;
      }
      if (current.state.isDeletion) return true;
      final isFinal = seq == chunks.length - 1;
      try {
        await ingest.sendChunk(
          uid: recording.uid,
          seq: seq,
          data: chunks[seq],
          isFinal: isFinal,
          mode: recording.mode,
          startedAt: recording.startedAt,
          deviceId: deviceId,
          durationS: recording.durationS,
        );
      } on UnauthorizedFailure catch (e) {
        // The server rejected this phone's token — revoked from the dashboard,
        // most likely. Waiting will not help; re-registering might.
        final recovered = await onUnauthorized?.call() ?? false;
        if (recovered) {
          seq--; // retry the same chunk with the new token
          continue;
        }
        await _outbox.markUnsendable(
          recording.uid,
          'this phone is no longer paired with the server: ${e.message}',
        );
        return true;
      } on ApiFailure catch (e) {
        return await _backOff(recording, e.message);
      }
      // Only now. The acknowledged count must never run ahead of what the
      // server actually took, or a resume would skip audio.
      await _outbox.markChunkAcked(recording.uid, seq);
    }

    await _outbox.markProcessing(recording.uid);
    return true;
  }

  /// Ask the server to drop what it has buffered for an abandoned upload.
  ///
  /// Best effort by design: the recording is already gone from this phone, so
  /// there is nobody left to tell and nothing to retry. Leaving the parts
  /// behind would only waste space on the server, which prunes them anyway.
  Future<void> _discardServerSide(String uid) async {
    try {
      await ingest.discardUpload(uid);
    } on ApiFailure {
      // See above.
    }
  }

  /// Record the failure, wait, and let a later trigger try again.
  ///
  /// Returns false so the drain stops rather than spinning through the rest of
  /// the queue: if this recording could not reach the server, the next one
  /// almost certainly cannot either.
  Future<bool> _backOff(LocalRecording recording, String reason) async {
    // Read before the increment: `markFailed` bumps attemptCount, so using the
    // value afterwards skipped the first step and made the first retry wait
    // 4 s instead of the 2 s the architecture describes.
    final attempt = recording.attemptCount;
    await _outbox.markFailed(recording.uid, reason);
    // Stopped while that request was on the wire: there was no wake for
    // `stop()` to complete, and a drain on a rebuilt service is waiting for
    // this one to end. Do not make it wait out the backoff too.
    if (_stopped) return false;

    final wake = Completer<void>();
    _wake = wake;
    try {
      await Future.any([_sleep(backoffFor(attempt)), wake.future]);
    } finally {
      _wake = null;
    }
    return false;
  }

  /// Split the file the way the server expects: fixed-size chunks, and the
  /// remainder last. An empty file still produces one chunk, so the server
  /// always gets a `final` to assemble on.
  List<Uint8List> _split(Uint8List audio) {
    if (audio.isEmpty) return [Uint8List(0)];
    return [
      for (var i = 0; i < audio.length; i += chunkBytes)
        Uint8List.sublistView(
          audio,
          i,
          i + chunkBytes > audio.length ? audio.length : i + chunkBytes,
        ),
    ];
  }

  /// Claim audio files left behind by a process that was killed mid-recording.
  ///
  /// Architecture §6 promises that losing the app during a recording leaves a
  /// complete file on disk **and a row in `queued`** — but the row is written
  /// when recording stops, which a killed process never reaches. Only the file
  /// half was ever true, so a recording interrupted that way was invisible:
  /// present on disk, absent from the outbox, never uploaded and never
  /// mentioned.
  ///
  /// A file with no row is claimed as a quick note. **Never as a meeting** —
  /// there is no record of consent for it, and inventing one is precisely what
  /// the whole consent design exists to prevent. If the recording really was a
  /// meeting, it is recovered as a quick note or not at all.
  Future<int> recoverOrphans({
    required List<String> audioFiles,
    required DateTime Function(String path) startedAt,
  }) async {
    var recovered = 0;
    for (final path in audioFiles) {
      final uid = _uidFromPath(path);
      if (uid == null) continue;
      if (await _outbox.byUid(uid) != null) continue;
      await _outbox.enqueue(
        LocalRecordingsCompanion.insert(
          uid: uid,
          mode: RecordingMode.quicknote,
          startedAt: startedAt(path),
          filePath: path,
        ),
      );
      recovered++;
    }
    return recovered;
  }

  static String? _uidFromPath(String path) {
    final name = path.split(RegExp(r'[/\\]')).last;
    final dot = name.lastIndexOf('.');
    final uid = dot == -1 ? name : name.substring(0, dot);
    return uid.isEmpty ? null : uid;
  }

  /// The server has the note. Now, and only now, the local audio can go.
  Future<void> confirmStored(String uid, int noteId) async {
    final row = await _outbox.byUid(uid);
    if (row == null || row.state.isDeletion) return;
    await _outbox.markDone(uid, noteId);
    await deleteFile(row.filePath);
  }

  static Future<Uint8List> _readFile(String path) => File(path).readAsBytes();

  static Future<void> _deleteFile(String path) async {
    final file = File(path);
    if (file.existsSync()) await file.delete();
  }

  static Future<void> _realSleep(Duration d) => Future<void>.delayed(d);
}
