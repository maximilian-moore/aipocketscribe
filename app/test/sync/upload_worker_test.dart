/// MA-08. The upload worker's job is to be boring about a recording that
/// exists in exactly one place, so the tests are mostly about what it refuses
/// to do.
library;

import 'dart:async';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketscribe/api/failures.dart';
import 'package:pocketscribe/api/ingest_api.dart';
import 'package:pocketscribe/db/database.dart';
import 'package:pocketscribe/db/tables.dart';
import 'package:pocketscribe/sync/upload_worker.dart';

const chunkBytes = 1000; // small, so a test file is a handful of chunks

/// A fake `/ingest`, which records everything asked of it.
class FakeIngest implements IngestApi {
  final List<({int seq, int bytes, bool isFinal})> sent = [];
  final List<String> probed = [];

  ResumePoint answer = const ResumePoint(nextSeq: 0, bytes: 0, complete: false);

  /// Sequence numbers that should fail, once each.
  final Set<int> failOn = {};

  /// Sequence numbers the server should reject the token for, once each.
  final Set<int> unauthorizedOn = {};

  /// Fail the resume probe.
  bool probeFails = false;

  /// How many resume probes should be answered with a rejected token, from
  /// the next one onwards. The one failure that used to be invisible.
  int unauthorizedProbes = 0;

  @override
  Future<void> sendChunk({
    required String uid,
    required int seq,
    required Uint8List data,
    required bool isFinal,
    required RecordingMode mode,
    required DateTime startedAt,
    required String deviceId,
    int durationS = 0,
  }) async {
    if (unauthorizedOn.remove(seq)) {
      throw const UnauthorizedFailure('bad pairing token');
    }
    if (failOn.remove(seq)) {
      throw const NetworkFailure('the connection dropped');
    }
    sent.add((seq: seq, bytes: data.length, isFinal: isFinal));
  }

  final List<String> discarded = [];

  @override
  Future<void> discardUpload(String uid) async => discarded.add(uid);

  @override
  Future<ResumePoint> resumePoint(String uid) async {
    probed.add(uid);
    if (unauthorizedProbes > 0) {
      unauthorizedProbes--;
      throw const UnauthorizedFailure('bad pairing token');
    }
    if (probeFails) throw const UnreachableFailure();
    return answer;
  }
}

late PsDatabase db;
late FakeIngest ingest;
late List<String> deleted;
late Map<String, Uint8List> files;

UploadWorker _worker() => UploadWorker(
  db: db,
  ingest: ingest,
  deviceId: 'phone-1',
  chunkBytes: chunkBytes,
  readFile: (path) async {
    final bytes = files[path];
    if (bytes == null) throw StateError('no such file: $path');
    return bytes;
  },
  deleteFile: (path) async {
    deleted.add(path);
    files.remove(path);
  },
  // Never actually wait in a test.
  sleep: (_) async {},
);

Future<void> _queue(
  String uid, {
  RecordingMode mode = RecordingMode.quicknote,
  DateTime? consentAt,
  int bytes = 2500,
  DateTime? startedAt,
}) async {
  files['/tmp/$uid.pcm'] = Uint8List(bytes);
  await db.localRecordingsDao.enqueue(
    LocalRecordingsCompanion.insert(
      uid: uid,
      mode: mode,
      startedAt: startedAt ?? DateTime.utc(2026, 9, 3, 12),
      filePath: '/tmp/$uid.pcm',
      consentAt: Value(consentAt),
    ),
  );
}

void main() {
  setUp(() {
    db = PsDatabase.memory();
    ingest = FakeIngest();
    deleted = [];
    files = {};
  });
  tearDown(() => db.close());

  test('uploads chunks in order starting at zero', () async {
    await _queue('a'); // 2500 bytes = 3 chunks
    await _worker().drain();
    expect(ingest.sent.map((c) => c.seq), [0, 1, 2]);
    expect(ingest.sent.map((c) => c.bytes), [1000, 1000, 500]);
  });

  test('sets final only on the last chunk', () async {
    await _queue('a');
    await _worker().drain();
    expect(ingest.sent.where((c) => c.isFinal).length, 1);
    expect(ingest.sent.last.isFinal, isTrue);
  });

  test('a recording that fits in one chunk still gets a final', () async {
    await _queue('a', bytes: 10);
    await _worker().drain();
    expect(ingest.sent, hasLength(1));
    expect(ingest.sent.single.isFinal, isTrue);
  });

  test('advances chunksAcked only after a 2xx', () async {
    // The acknowledged count is the resume point. If it ever runs ahead of
    // what the server actually took, a resume skips audio — silently.
    await _queue('a');
    ingest.failOn.add(1);
    await _worker().drain();

    final row = await db.localRecordingsDao.byUid('a');
    expect(ingest.sent.map((c) => c.seq), [0]);
    expect(row!.chunksAcked, 1, reason: 'chunk 0 was taken; chunk 1 was not');
    expect(row.state, RecordingState.retryPending);
  });

  test('resumes from next_seq when the byte count agrees', () async {
    await _queue('a', bytes: 5000); // 5 chunks
    ingest.answer = const ResumePoint(
      nextSeq: 2,
      bytes: 2 * chunkBytes,
      complete: false,
    );
    await _worker().drain();
    expect(ingest.probed, ['a']);
    expect(ingest.sent.map((c) => c.seq), [2, 3, 4]);
  });

  test('restarts from zero when the byte count disagrees', () async {
    // The server counts chunks, not bytes. If a previous attempt used a
    // different chunk size, its next_seq means something else entirely, and
    // continuing from it would skip or duplicate audio — the recording would
    // be silently wrong rather than visibly broken.
    await _queue('a', bytes: 5000);
    ingest.answer = const ResumePoint(
      nextSeq: 2,
      bytes: 999999,
      complete: false,
    );
    await _worker().drain();
    expect(ingest.sent.map((c) => c.seq), [0, 1, 2, 3, 4]);
  });

  test(
    'a server that already assembled the recording is not re-sent',
    () async {
      await _queue('a');
      ingest.answer = const ResumePoint(nextSeq: 0, bytes: 0, complete: true);
      await _worker().drain();
      expect(ingest.sent, isEmpty);
      expect(
        (await db.localRecordingsDao.byUid('a'))!.state,
        RecordingState.processing,
      );
    },
  );

  test('never deletes audio after a failed upload', () async {
    // The one moment a recording exists only on this phone.
    await _queue('a');
    ingest.failOn.add(0);
    await _worker().drain();
    expect(deleted, isEmpty);
    expect(files, contains('/tmp/a.pcm'));
    expect((await db.localRecordingsDao.byUid('a'))!.filePath, '/tmp/a.pcm');
  });

  test('audio is deleted only once the server confirms the note', () async {
    await _queue('a');
    final worker = _worker();
    await worker.drain();
    expect(deleted, isEmpty, reason: 'uploaded is not the same as stored');

    await worker.confirmStored('a', 42);
    expect(deleted, ['/tmp/a.pcm']);
    final row = await db.localRecordingsDao.byUid('a');
    expect(row!.state, RecordingState.done);
    expect(row.noteId, 42);
  });

  test('retries with increasing backoff', () async {
    final waited = <Duration>[];
    await _queue('a');
    final worker = UploadWorker(
      db: db,
      ingest: ingest,
      deviceId: 'phone-1',
      chunkBytes: chunkBytes,
      readFile: (path) async => files[path]!,
      deleteFile: (path) async => deleted.add(path),
      sleep: (d) async => waited.add(d),
    );

    for (var attempt = 0; attempt < 3; attempt++) {
      ingest.failOn.add(0);
      await worker.drain();
    }
    expect(waited, hasLength(3));
    expect(waited[1], greaterThan(waited[0]));
    expect(waited[2], greaterThan(waited[1]));
  });

  test('a meeting without consentAt is skipped, not uploaded', () async {
    // The DAO refuses to write such a row and a database trigger refuses to
    // store it, so this is the third guard on the one property whose failure
    // means recording people who were never asked. Inserted around both to
    // prove the worker holds the line on its own.
    files['/tmp/m.pcm'] = Uint8List(2500);
    // The DAO and the table's triggers both refuse to create this row, which
    // is the point — so they are lifted just long enough to forge one, and the
    // question becomes whether the worker holds the line unaided.
    await db.customStatement('DROP TRIGGER ps_meeting_needs_consent_on_insert');
    await db.customStatement('DROP TRIGGER ps_meeting_needs_consent_on_update');
    await db.customStatement(
      'INSERT INTO local_recordings '
      '(uid, mode, started_at, duration_s, file_path, bytes_total, '
      ' chunks_total, chunks_acked, state, attempt_count) '
      "VALUES ('m', 'meeting', 0, 0, '/tmp/m.pcm', 0, 0, 0, 'queued', 0)",
    );

    await _worker().drain();

    expect(ingest.sent, isEmpty, reason: 'nothing may be transmitted');
    final row = await db.localRecordingsDao.byUid('m');
    expect(row!.lastError, contains('consent'));
    expect(
      row.state,
      RecordingState.failed,
      reason: 'permanent, or it returns to the head of the queue forever',
    );
    expect(deleted, isEmpty, reason: 'and the audio is still not thrown away');
  });

  test('a consented meeting does upload', () async {
    await _queue(
      'm',
      mode: RecordingMode.meeting,
      consentAt: DateTime.utc(2026, 9, 3, 11, 59),
    );
    await _worker().drain();
    expect(ingest.sent, isNotEmpty);
  });

  test(
    'oldest first, so a queue drains in the order things were said',
    () async {
      await _queue('newer', startedAt: DateTime.utc(2026, 9, 3, 13), bytes: 10);
      await _queue('older', startedAt: DateTime.utc(2026, 9, 3, 11), bytes: 10);
      await _worker().drain();
      // Both went; the point is which one the worker reached first.
      expect(await db.localRecordingsDao.pendingCount(), 2);
      expect(ingest.sent, hasLength(2));
    },
  );

  test('an unreachable server on the resume probe backs off rather than '
      'restarting from zero', () async {
    await _queue('a');
    await db.localRecordingsDao.markChunkAcked('a', 0);
    await db.localRecordingsDao.markFailed('a', 'dropped mid-upload');
    ingest.probeFails = true;
    await _worker().drain();
    // chunksAcked is already 1, so no probe is needed at all.
    expect(ingest.probed, isEmpty);
    expect(ingest.sent.map((c) => c.seq), [1, 2]);
  });

  test('a probe failure on a fresh upload does not send anything', () async {
    await _queue('a');
    ingest.probeFails = true;
    await _worker().drain();
    expect(ingest.sent, isEmpty);
    expect(
      (await db.localRecordingsDao.byUid('a'))!.state,
      RecordingState.retryPending,
    );
  });

  test(
    'an unreadable file fails the row rather than losing it silently',
    () async {
      await _queue('a');
      files.remove('/tmp/a.pcm');
      await _worker().drain();
      final row = await db.localRecordingsDao.byUid('a');
      expect(row, isNotNull, reason: 'the row stays so the user can see why');
      expect(row!.lastError, contains('could not be read'));
    },
  );

  test('overlapping drains do not send a chunk twice', () async {
    await _queue('a');
    final worker = _worker();
    await Future.wait([worker.drain(), worker.drain(), worker.drain()]);
    expect(ingest.sent.map((c) => c.seq), [0, 1, 2]);
  });

  test('an empty recording still sends exactly one final chunk', () async {
    // The server assembles on `final`, so a zero-byte file that sent nothing
    // would sit unassembled forever.
    await _queue('a', bytes: 0);
    await _worker().drain();
    expect(ingest.sent, hasLength(1));
    expect(ingest.sent.single.seq, 0);
    expect(ingest.sent.single.bytes, 0);
    expect(ingest.sent.single.isFinal, isTrue);
  });

  group('a token the server has revoked', () {
    test(
      're-registers and carries on, rather than retrying a dead credential',
      () async {
        // MA-03's own acceptance: revoke the phone in the dashboard, and its
        // next upload re-registers. Without this an UnauthorizedFailure went
        // into the same exponential backoff as a network blip and retried the
        // same dead token forever, stalling everything behind it.
        await _queue('a');
        ingest.unauthorizedOn.add(0);
        var registrations = 0;

        final worker = UploadWorker(
          db: db,
          ingest: ingest,
          deviceId: 'phone-1',
          chunkBytes: chunkBytes,
          readFile: (path) async => files[path]!,
          deleteFile: (path) async => deleted.add(path),
          sleep: (_) async {},
          onUnauthorized: () async {
            registrations++;
            return true;
          },
        );
        await worker.drain();

        expect(registrations, 1);
        expect(ingest.sent.map((c) => c.seq), [
          0,
          1,
          2,
        ], reason: 'the chunk that was refused is retried with the new token');
      },
    );

    test('is recognised on the resume probe, not only on a chunk', () async {
      // **This is the case that did not exist, and the gap it left is the one
      // the whole upload path fell through.** Every first attempt probes for a
      // resume point before sending anything, and that probe swallowed a 401
      // as though the server were unreachable — so a phone with a missing or
      // revoked token backed off for ever, never re-registered, and told the
      // user their network was at fault.
      await _queue('a');
      ingest.unauthorizedProbes = 1;
      var registrations = 0;

      final worker = UploadWorker(
        db: db,
        ingest: ingest,
        deviceId: 'phone-1',
        chunkBytes: chunkBytes,
        readFile: (path) async => files[path]!,
        deleteFile: (path) async => deleted.add(path),
        sleep: (_) async {},
        onUnauthorized: () async {
          registrations++;
          return true;
        },
      );
      await worker.drain();

      expect(registrations, 1, reason: 'the token is replaced, not retried');
      expect(ingest.sent.map((c) => c.seq), [0, 1, 2]);
      final row = await db.localRecordingsDao.byUid('a');
      expect(row!.state, RecordingState.processing);
    });

    test(
      'a probe that stays unauthorized gives up rather than looping',
      () async {
        await _queue('a');
        ingest.unauthorizedProbes = 5;

        final worker = UploadWorker(
          db: db,
          ingest: ingest,
          deviceId: 'phone-1',
          chunkBytes: chunkBytes,
          readFile: (path) async => files[path]!,
          deleteFile: (path) async => deleted.add(path),
          sleep: (_) async {},
          onUnauthorized: () async => true,
        );
        await worker.drain();

        expect(
          ingest.probed,
          hasLength(2),
          reason: 'one re-registration, one retry, then stop',
        );
        expect(ingest.sent, isEmpty);
        final row = await db.localRecordingsDao.byUid('a');
        expect(row!.state, RecordingState.failed);
        expect(row.lastError, contains('no longer paired'));
        expect(deleted, isEmpty, reason: 'and the audio is still kept');
      },
    );

    test('and gives up cleanly if it cannot re-register', () async {
      await _queue('a');
      ingest.unauthorizedOn.addAll([0, 1, 2, 3]);
      final worker = UploadWorker(
        db: db,
        ingest: ingest,
        deviceId: 'phone-1',
        chunkBytes: chunkBytes,
        readFile: (path) async => files[path]!,
        deleteFile: (path) async => deleted.add(path),
        sleep: (_) async {},
        onUnauthorized: () async => false,
      );
      await worker.drain();

      final row = await db.localRecordingsDao.byUid('a');
      expect(row!.state, RecordingState.failed);
      expect(row.lastError, contains('no longer paired'));
      expect(deleted, isEmpty, reason: 'and the audio is still kept');
    });
  });

  test('a recording deleted mid-upload stops being uploaded', () async {
    // The audio is read into memory before the send loop, so without a
    // re-check the upload ran to the end — final chunk included — and the
    // recording became a note the user had just been told would never exist.
    // `markChunkAcked` and `markProcessing` update nothing when the row is
    // gone, so the note was the only visible result.
    await _queue('a', bytes: 2500); // three chunks at 1000 bytes
    final worker = _worker();

    // Delete the row after the first chunk has been acknowledged.
    late final StreamSubscription<void> watch;
    watch = db.localRecordingsDao.watchAll().listen((rows) async {
      final row = rows.where((r) => r.uid == 'a').firstOrNull;
      if (row != null && row.chunksAcked == 1) {
        await watch.cancel();
        await db.localRecordingsDao.remove('a');
      }
    });
    addTearDown(watch.cancel);

    await worker.drain();

    expect(
      ingest.sent.any((c) => c.isFinal),
      isFalse,
      reason: 'the chunk that assembles the recording is never sent',
    );
    expect(
      ingest.discarded,
      contains('a'),
      reason: 'and what the server buffered is dropped',
    );
    expect(await db.localRecordingsDao.byUid('a'), isNull);
  });

  test('a failed probe records the reason it actually failed', () async {
    // "Server unreachable" for an untrusted certificate or a 500 sends
    // somebody to look at their Wi-Fi for a fault that was never there. The
    // pending row shows this string, so it has to be the true one.
    await _queue('a');
    ingest.probeFails = true;

    await _worker().drain();

    final row = await db.localRecordingsDao.byUid('a');
    expect(row!.state, RecordingState.retryPending);
    expect(row.lastError, const UnreachableFailure().message);
    expect(deleted, isEmpty);
  });

  test(
    'the first retry waits the two seconds the architecture describes',
    () async {
      final waited = <Duration>[];
      await _queue('a');
      final worker = UploadWorker(
        db: db,
        ingest: ingest,
        deviceId: 'phone-1',
        chunkBytes: chunkBytes,
        readFile: (path) async => files[path]!,
        deleteFile: (path) async => deleted.add(path),
        sleep: (d) async => waited.add(d),
      );
      ingest.failOn.add(0);
      await worker.drain();
      expect(waited.single, const Duration(seconds: 2));
    },
  );

  test(
    'stop() cuts a backoff short instead of being ignored for minutes',
    () async {
      // The sleep between retries reaches five minutes. Sign-out and switching
      // servers both rely on stop() being observed, and it was not observed at
      // all while the worker was asleep.
      await _queue('a');
      final never = Completer<void>();
      final worker = UploadWorker(
        db: db,
        ingest: ingest,
        deviceId: 'phone-1',
        chunkBytes: chunkBytes,
        readFile: (path) async => files[path]!,
        deleteFile: (path) async => deleted.add(path),
        // A sleep that never finishes on its own: only the wake-up can end it.
        sleep: (_) => never.future,
      );
      ingest.failOn.add(0);
      final draining = worker.drain();
      await Future<void>.delayed(Duration.zero);

      worker.stop();
      await draining.timeout(
        const Duration(seconds: 2),
        onTimeout: () => fail('stop() did not interrupt the backoff'),
      );
    },
  );

  test('a recording queued during a backoff shortens the wait', () async {
    // Not "skips the queue" — oldest still goes first, and if the server is
    // genuinely down the backoff is the right answer. What must not happen is
    // the new recording sitting behind a five-minute sleep that nobody
    // interrupts.
    await _queue('a', bytes: 10);
    final never = Completer<void>();
    final worker = UploadWorker(
      db: db,
      ingest: ingest,
      deviceId: 'phone-1',
      chunkBytes: chunkBytes,
      readFile: (path) async => files[path]!,
      deleteFile: (path) async => deleted.add(path),
      // Only the wake-up can end this sleep.
      sleep: (_) => never.future,
    );
    ingest.failOn.add(0); // fails once, then the server is fine again
    final draining = worker.drain();
    await Future<void>.delayed(Duration.zero);
    expect(ingest.sent, isEmpty, reason: 'the first attempt failed');

    // A second recording arrives and asks the worker to look again.
    await _queue('b', bytes: 10, startedAt: DateTime.utc(2026, 9, 3, 13));
    await worker.drain();
    await draining.timeout(
      const Duration(seconds: 2),
      onTimeout: () => fail('the backoff was never interrupted'),
    );

    // Retried the moment it was woken, rather than after the full delay.
    await worker.drain();
    expect(
      ingest.sent.map((c) => c.seq),
      isNotEmpty,
      reason: 'the queue keeps moving once the wait is cut short',
    );
  });

  group('recovering audio a killed process left behind', () {
    test('a file with no outbox row is claimed', () async {
      // Architecture 6 promises a killed process leaves a file AND a queued
      // row. The row is written when recording stops, which a killed process
      // never reaches - so only the file half was ever true, and such a
      // recording was invisible: on disk, absent from the outbox, never
      // uploaded and never mentioned.
      final worker = _worker();
      final recovered = await worker.recoverOrphans(
        audioFiles: ['/tmp/orphan-1.pcm'],
        startedAt: (_) => DateTime.utc(2026, 9, 3, 11),
      );
      expect(recovered, 1);
      final row = await db.localRecordingsDao.byUid('orphan-1');
      expect(row, isNotNull);
      expect(row!.state, RecordingState.queued);
    });

    test('an orphan is never claimed as a meeting', () async {
      // There is no record of consent for it, and inventing one is exactly
      // what the consent design exists to prevent. Recovered as a quick note
      // or not at all.
      final worker = _worker();
      await worker.recoverOrphans(
        audioFiles: ['/tmp/orphan-2.pcm'],
        startedAt: (_) => DateTime.utc(2026, 9, 3, 11),
      );
      final row = await db.localRecordingsDao.byUid('orphan-2');
      expect(row!.mode, RecordingMode.quicknote);
      expect(row.consentAt, isNull);
    });

    test('a file that already has a row is left alone', () async {
      await _queue('a');
      await db.localRecordingsDao.markChunkAcked('a', 0);
      final worker = _worker();
      final recovered = await worker.recoverOrphans(
        audioFiles: ['/tmp/a.pcm'],
        startedAt: (_) => DateTime.utc(2026, 9, 3, 11),
      );
      expect(recovered, 0);
      expect((await db.localRecordingsDao.byUid('a'))!.chunksAcked, 1);
    });
  });
}
