import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketscribe/db/database.dart';
import 'package:pocketscribe/db/tables.dart';

late PsDatabase db;

LocalRecordingsCompanion _rec({
  required String uid,
  RecordingMode mode = RecordingMode.quicknote,
  DateTime? startedAt,
  DateTime? consentAt,
  RecordingState state = RecordingState.queued,
}) => LocalRecordingsCompanion.insert(
  uid: uid,
  mode: mode,
  startedAt: startedAt ?? DateTime.utc(2026, 1, 1),
  filePath: '/tmp/$uid.pcm',
  consentAt: Value(consentAt),
  state: Value(state),
);

void main() {
  setUp(() => db = PsDatabase.memory());
  tearDown(() => db.close());

  group('consent', () {
    test('enqueue rejects a meeting without consent', () async {
      // The design brief calls consent a hard gate, not a notice (§5.6). The
      // dialog is one guard; this is the other, so that a bug in a screen — or
      // a code path nobody has written yet — cannot put an unconsented meeting
      // where the upload worker would find it.
      expect(
        () => db.localRecordingsDao.enqueue(
          _rec(uid: 'm1', mode: RecordingMode.meeting),
        ),
        throwsA(isA<StateError>()),
      );
      expect(await db.localRecordingsDao.byUid('m1'), isNull);
    });

    test('enqueue accepts a quicknote without consent', () async {
      // A quick note lasts exactly as long as a thumb is on the button, so it
      // cannot become a recording of a room that was never asked.
      await db.localRecordingsDao.enqueue(_rec(uid: 'q1'));
      expect(await db.localRecordingsDao.byUid('q1'), isNotNull);
    });

    test('enqueue accepts a meeting with consent', () async {
      await db.localRecordingsDao.enqueue(
        _rec(
          uid: 'm2',
          mode: RecordingMode.meeting,
          consentAt: DateTime.utc(2026, 1, 1, 10),
        ),
      );
      final row = await db.localRecordingsDao.byUid('m2');
      expect(row!.consentAt, isNotNull);
    });
  });

  group('nextPending', () {
    test('nextPending returns oldest first', () async {
      await db.localRecordingsDao.enqueue(
        _rec(uid: 'newer', startedAt: DateTime.utc(2026, 1, 2)),
      );
      await db.localRecordingsDao.enqueue(
        _rec(uid: 'older', startedAt: DateTime.utc(2026, 1, 1)),
      );
      final next = await db.localRecordingsDao.nextPending();
      expect(next!.uid, 'older');
    });

    test('nextPending ignores done rows', () async {
      await db.localRecordingsDao.enqueue(
        _rec(uid: 'a', startedAt: DateTime.utc(2026, 1, 1)),
      );
      await db.localRecordingsDao.markDone('a', 42);
      expect(await db.localRecordingsDao.nextPending(), isNull);
    });

    test('nextPending picks up a retryPending row', () async {
      // A failed upload has to come back round, or a lost network would mean a
      // permanently stranded recording.
      await db.localRecordingsDao.enqueue(_rec(uid: 'a'));
      await db.localRecordingsDao.markFailed('a', 'no network');
      final next = await db.localRecordingsDao.nextPending();
      expect(next!.uid, 'a');
      expect(next.state, RecordingState.retryPending);
    });

    test('nextPending ignores a row already uploading', () async {
      await db.localRecordingsDao.enqueue(_rec(uid: 'a'));
      await db.localRecordingsDao.markChunkAcked('a', 0);
      expect(await db.localRecordingsDao.nextPending(), isNull);
    });
  });

  group('markChunkAcked', () {
    test('markChunkAcked is monotonic and idempotent', () async {
      // The resume point must never move backwards. A redelivered ack, or one
      // arriving late after a retry, would otherwise re-send audio the server
      // already holds — and it appends, so the recording would gain a stutter.
      await db.localRecordingsDao.enqueue(_rec(uid: 'a'));
      await db.localRecordingsDao.markChunkAcked('a', 0);
      await db.localRecordingsDao.markChunkAcked('a', 1);
      await db.localRecordingsDao.markChunkAcked('a', 2);
      expect((await db.localRecordingsDao.byUid('a'))!.chunksAcked, 3);

      await db.localRecordingsDao.markChunkAcked('a', 2);
      await db.localRecordingsDao.markChunkAcked('a', 0);
      expect(
        (await db.localRecordingsDao.byUid('a'))!.chunksAcked,
        3,
        reason: 'a repeated or late ack must not rewind the resume point',
      );
    });

    test('an ack clears the previous error', () async {
      await db.localRecordingsDao.enqueue(_rec(uid: 'a'));
      await db.localRecordingsDao.markFailed('a', 'connection reset');
      await db.localRecordingsDao.markChunkAcked('a', 0);
      final row = await db.localRecordingsDao.byUid('a');
      expect(row!.lastError, isNull);
      expect(row.state, RecordingState.uploading);
    });
  });

  group('failure', () {
    test('markFailed never discards the audio', () async {
      // The one moment a recording exists only on this phone. Nothing here
      // touches the file.
      await db.localRecordingsDao.enqueue(_rec(uid: 'a'));
      await db.localRecordingsDao.markFailed('a', 'timeout');
      final row = await db.localRecordingsDao.byUid('a');
      expect(row!.filePath, '/tmp/a.pcm');
      expect(row.state, RecordingState.retryPending);
    });

    test('markFailed counts attempts, for the backoff', () async {
      await db.localRecordingsDao.enqueue(_rec(uid: 'a'));
      await db.localRecordingsDao.markFailed('a', 'timeout');
      await db.localRecordingsDao.markFailed('a', 'timeout');
      expect((await db.localRecordingsDao.byUid('a'))!.attemptCount, 2);
    });
  });

  group('pendingCount', () {
    test('counts everything not yet confirmed on the server', () async {
      await db.localRecordingsDao.enqueue(_rec(uid: 'a'));
      await db.localRecordingsDao.enqueue(_rec(uid: 'b'));
      await db.localRecordingsDao.enqueue(_rec(uid: 'c'));
      await db.localRecordingsDao.markFailed('b', 'x');
      await db.localRecordingsDao.markProcessing('c');
      expect(await db.localRecordingsDao.pendingCount(), 3);

      await db.localRecordingsDao.markDone('c', 7);
      expect(await db.localRecordingsDao.pendingCount(), 2);
    });

    test('is zero on a clean install, so no count is shown', () async {
      expect(await db.localRecordingsDao.pendingCount(), 0);
    });
  });

  test('clear leaves nothing behind', () async {
    // Sign-out: a signed-out phone retains nothing.
    await db.localRecordingsDao.enqueue(_rec(uid: 'a'));
    await db.localRecordingsDao.clear();
    expect(await db.localRecordingsDao.pendingCount(), 0);
    expect(await db.localRecordingsDao.byUid('a'), isNull);
  });

  group('consent is enforced below the DAO as well', () {
    test(
      'a direct insert of an unconsented meeting is refused by SQL',
      () async {
        // The DAO check is only as good as every caller going through it, and
        // anything holding the database can insert directly. Consent is a hard
        // gate (design brief §5.6), so it is a constraint on the data.
        await expectLater(
          db
              .into(db.localRecordings)
              .insert(
                LocalRecordingsCompanion.insert(
                  uid: 'sneaky',
                  mode: RecordingMode.meeting,
                  startedAt: DateTime.utc(2026, 1, 1),
                  filePath: '/tmp/sneaky.pcm',
                ),
              ),
          throwsA(anything),
        );
        expect(await db.localRecordingsDao.byUid('sneaky'), isNull);
      },
    );

    test('a direct insert of a consented meeting is allowed', () async {
      await db
          .into(db.localRecordings)
          .insert(
            LocalRecordingsCompanion.insert(
              uid: 'fine',
              mode: RecordingMode.meeting,
              startedAt: DateTime.utc(2026, 1, 1),
              filePath: '/tmp/fine.pcm',
              consentAt: Value(DateTime.utc(2026, 1, 1, 10)),
            ),
          );
      expect(await db.localRecordingsDao.byUid('fine'), isNotNull);
    });

    test('clearing consentAt on an existing meeting is refused', () async {
      await db.localRecordingsDao.enqueue(
        _rec(
          uid: 'm',
          mode: RecordingMode.meeting,
          consentAt: DateTime.utc(2026, 1, 1, 10),
        ),
      );
      await expectLater(
        (db.update(db.localRecordings)..where((r) => r.uid.equals('m'))).write(
          const LocalRecordingsCompanion(consentAt: Value(null)),
        ),
        throwsA(anything),
      );
      expect((await db.localRecordingsDao.byUid('m'))!.consentAt, isNotNull);
    });

    test(
      'enqueue without a mode says so, rather than throwing a TypeError',
      () async {
        // The capture controller builds these companions, and a bare
        // LocalRecordingsCompanion defaults every field to absent.
        await expectLater(
          db.localRecordingsDao.enqueue(
            LocalRecordingsCompanion(
              uid: const Value('nomode'),
              startedAt: Value(DateTime.utc(2026, 1, 1)),
              filePath: const Value('/tmp/x.pcm'),
            ),
          ),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              contains('mode'),
            ),
          ),
        );
      },
    );
  });

  test('markChunkAcked keeps the larger of two overlapping acks', () async {
    // One SQL statement using MAX, rather than read-then-write, so the
    // monotonicity is the database's guarantee and not an assumption about
    // there being exactly one caller.
    await db.localRecordingsDao.enqueue(_rec(uid: 'a'));
    await Future.wait([
      db.localRecordingsDao.markChunkAcked('a', 5),
      db.localRecordingsDao.markChunkAcked('a', 2),
      db.localRecordingsDao.markChunkAcked('a', 0),
    ]);
    expect((await db.localRecordingsDao.byUid('a'))!.chunksAcked, 6);
  });

  test('an ack for a uid that is gone is a no-op, not an error', () async {
    await db.localRecordingsDao.markChunkAcked('never-existed', 3);
    expect(await db.localRecordingsDao.byUid('never-existed'), isNull);
  });

  group('BL-006 stale uploads', () {
    test('BL-006-T04 resetStaleUploading moves uploading rows to retryPending '
        'and keeps their progress', () async {
      final dao = db.localRecordingsDao;
      expect(await dao.resetStaleUploading(), 0, reason: 'nothing to reset');

      for (final (uid, state) in [
        ('up1', RecordingState.queued),
        ('up2', RecordingState.queued),
        ('q', RecordingState.queued),
        ('p', RecordingState.processing),
        ('f', RecordingState.failed),
        ('d', RecordingState.done),
      ]) {
        await dao.enqueue(_rec(uid: uid, state: state));
      }
      // Two rows left mid-upload, with progress and a past error.
      await dao.markFailed('up1', 'earlier blip');
      await dao.markChunkAcked('up1', 2);
      await (db.update(db.localRecordings)..where((r) => r.uid.equals('up1')))
          .write(const LocalRecordingsCompanion(lastError: Value('kept')));
      await dao.markChunkAcked('up2', 0);
      final before = await dao.byUid('up1');

      expect(await dao.resetStaleUploading(), 2);

      final up1 = await dao.byUid('up1');
      expect(up1!.state, RecordingState.retryPending);
      expect(up1.chunksAcked, before!.chunksAcked);
      expect(up1.chunksAcked, 3);
      expect(up1.filePath, before.filePath);
      expect(up1.attemptCount, before.attemptCount);
      expect(up1.attemptCount, 1);
      expect(up1.lastError, 'kept');
      expect((await dao.byUid('up2'))!.state, RecordingState.retryPending);

      expect((await dao.byUid('q'))!.state, RecordingState.queued);
      expect((await dao.byUid('p'))!.state, RecordingState.processing);
      expect((await dao.byUid('f'))!.state, RecordingState.failed);
      expect((await dao.byUid('d'))!.state, RecordingState.done);

      expect(await dao.resetStaleUploading(), 0, reason: 'idempotent');
    });

    test(
      'watchByUid follows one row and emits null once it is removed',
      () async {
        final dao = db.localRecordingsDao;
        await dao.enqueue(_rec(uid: 'w'));
        final seen = <RecordingState?>[];
        final sub = dao.watchByUid('w').listen((r) => seen.add(r?.state));
        addTearDown(sub.cancel);
        await pumpEventQueue();
        await dao.markProcessing('w');
        await pumpEventQueue();
        await dao.remove('w');
        await pumpEventQueue();
        expect(seen, [RecordingState.queued, RecordingState.processing, null]);
      },
    );
  });
}
