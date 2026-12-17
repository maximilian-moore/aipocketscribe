import 'package:drift/drift.dart';

import '../database.dart';
import '../tables.dart';

part 'recordings_dao.g.dart';

/// The outbox's only door.
///
/// One rule has to hold no matter what the UI does: **a meeting may not exist
/// in the outbox without consent.** It is enforced twice, on purpose:
///
/// * here in [enqueue], which is where a readable error can be produced;
/// * and as a `CHECK` constraint on the table itself (see
///   [LocalRecordings.customConstraints]), because a Dart check is only as good
///   as every caller going through the DAO — and anything holding the database
///   can insert directly.
///
/// The dialog is a third layer. The design brief calls consent a hard gate that
/// cannot be turned off (§5.6); belt and braces is the right amount of
/// paranoia for the one property whose failure is recording people who were
/// never asked.
@DriftAccessor(tables: [LocalRecordings])
class LocalRecordingsDao extends DatabaseAccessor<PsDatabase>
    with _$LocalRecordingsDaoMixin {
  LocalRecordingsDao(super.db);

  /// States the upload worker will pick up, oldest first.
  static const _drainable = [
    RecordingState.queued,
    RecordingState.retryPending,
  ];

  static const _deletions = [RecordingState.deleting, RecordingState.deleted];

  Future<void> markDeleting(String uid, {String? account}) async {
    await (update(localRecordings)
          ..where((r) => r.uid.equals(uid) & r.state.isNotInValues(_deletions)))
        .write(
          LocalRecordingsCompanion(
            state: Value(
              account == null
                  ? RecordingState.deleted
                  : RecordingState.deleting,
            ),
            deletionAccount: Value(account),
            lastError: const Value(null),
          ),
        );
  }

  Future<void> markServerCancelled(String uid) async {
    await (update(localRecordings)..where(
          (r) =>
              r.uid.equals(uid) & r.state.equalsValue(RecordingState.deleting),
        ))
        .write(
          const LocalRecordingsCompanion(
            state: Value(RecordingState.deleted),
            deletionAccount: Value(null),
          ),
        );
  }

  Future<List<LocalRecording>> awaitingDeletion() => (select(
    localRecordings,
  )..where((r) => r.state.isInValues(_deletions))).get();

  Future<int> pendingCancellationCount(String? account) async {
    if (account == null) return 0;
    final count = localRecordings.uid.count();
    return (selectOnly(localRecordings)
          ..addColumns([count])
          ..where(localRecordings.deletionAccount.equals(account)))
        .map((r) => r.read(count) ?? 0)
        .getSingle();
  }

  Future<void> removeCleanedDeletion(String uid) async {
    await (delete(localRecordings)..where(
          (r) =>
              r.uid.equals(uid) & r.state.equalsValue(RecordingState.deleted),
        ))
        .go();
  }

  /// Keep failed local cleanups across sign-out, but retire remote retries.
  Future<void> leaveAccount() async {
    await (update(
      localRecordings,
    )..where((r) => r.state.equalsValue(RecordingState.deleting))).write(
      const LocalRecordingsCompanion(
        state: Value(RecordingState.deleted),
        deletionAccount: Value(null),
      ),
    );
    await (delete(
      localRecordings,
    )..where((r) => r.state.isNotInValues(_deletions))).go();
  }

  Expression<bool> _activeUid($LocalRecordingsTable r, String uid) =>
      r.uid.equals(uid) & r.state.isNotInValues(_deletions);

  /// Put a finished capture in the outbox.
  ///
  /// Throws [StateError] for a meeting with no `consentAt`. The design brief
  /// calls consent a hard gate rather than a notice (§5.6): the modal is shown
  /// every time, cannot be disabled, and cancelling it leaves nothing behind.
  /// This is where that becomes a property of the data rather than a promise
  /// about the UI.
  Future<void> enqueue(LocalRecordingsCompanion recording) async {
    // `Value.value` casts, so reading an absent one throws a bare TypeError
    // about Null rather than saying what is wrong. The capture controller
    // builds these companions, so it is worth being explicit.
    if (!recording.mode.present) {
      throw StateError('a recording cannot be queued without a mode');
    }
    final mode = recording.mode.value;
    final consentAt = recording.consentAt.present
        ? recording.consentAt.value
        : null;
    if (mode == RecordingMode.meeting && consentAt == null) {
      throw StateError(
        'a meeting cannot be queued without consent: '
        'consentAt is null for uid ${recording.uid.value}',
      );
    }
    await into(localRecordings).insert(recording, mode: InsertMode.replace);
  }

  /// The next recording to upload: oldest first, so a queue drains in the order
  /// things were said.
  Future<LocalRecording?> nextPending() {
    return (select(localRecordings)
          ..where((r) => r.state.isInValues(_drainable))
          ..orderBy([(r) => OrderingTerm(expression: r.startedAt)])
          ..limit(1))
        .getSingleOrNull();
  }

  Future<LocalRecording?> byUid(String uid) {
    return (select(
      localRecordings,
    )..where((r) => r.uid.equals(uid))).getSingleOrNull();
  }

  /// Watch one row, so an open sheet follows the row as it changes. Emits
  /// null once the row is removed.
  Stream<LocalRecording?> watchByUid(String uid) {
    return (select(
      localRecordings,
    )..where((r) => r.uid.equals(uid))).watchSingleOrNull();
  }

  /// Put rows left in [RecordingState.uploading] back to
  /// [RecordingState.retryPending] and return how many moved.
  ///
  /// Only the upload worker sets `uploading`, and only while it owns the
  /// drain. A row still in that state when a new drain starts was left by a
  /// process that was killed mid-upload, and without this it would never be
  /// picked up again. `chunksAcked`, `filePath`, `attemptCount` and
  /// `lastError` are left alone so the upload resumes where it stopped.
  Future<int> resetStaleUploading() {
    return (update(
      localRecordings,
    )..where((r) => r.state.equalsValue(RecordingState.uploading))).write(
      const LocalRecordingsCompanion(state: Value(RecordingState.retryPending)),
    );
  }

  /// Record that the server has taken chunk [seq].
  ///
  /// Monotonic and idempotent: a redelivered acknowledgement, or one that
  /// arrives out of order after a retry, must never move the resume point
  /// backwards — that would re-send audio the server already has and, worse,
  /// `/ingest` appends, so the recording would gain a stutter.
  ///
  /// One statement rather than a read-then-write, so the monotonicity is the
  /// database's guarantee and not an assumption about there being exactly one
  /// caller. `MAX` in SQL means two overlapping acks cannot lose the larger.
  Future<void> markChunkAcked(String uid, int seq) async {
    await customUpdate(
      'UPDATE local_recordings '
      'SET chunks_acked = MAX(chunks_acked, ?), state = ?, last_error = NULL '
      'WHERE uid = ? AND state NOT IN (?, ?)',
      variables: [
        Variable.withInt(seq + 1),
        Variable.withString(RecordingState.uploading.name),
        Variable.withString(uid),
        Variable.withString(RecordingState.deleting.name),
        Variable.withString(RecordingState.deleted.name),
      ],
      updates: {localRecordings},
    );
  }

  /// An attempt failed. The audio is kept — always.
  ///
  /// A failed upload is the one moment a recording exists only on the phone, so
  /// nothing here deletes the file. `attemptCount` drives the backoff.
  Future<void> markFailed(String uid, String error) async {
    final row = await byUid(uid);
    if (row == null) return;
    await (update(localRecordings)..where((r) => _activeUid(r, uid))).write(
      LocalRecordingsCompanion(
        state: const Value(RecordingState.retryPending),
        lastError: Value(error),
        attemptCount: Value(row.attemptCount + 1),
      ),
    );
  }

  /// Give up on this recording, without deleting anything.
  ///
  /// Distinct from [markFailed], which schedules a retry. Some failures do not
  /// get better by trying again — a missing audio file, or a meeting with no
  /// record of consent — and leaving those in a retryable state puts them back
  /// at the head of the queue immediately, so the worker spins on one bad row
  /// and everything behind it stops moving.
  ///
  /// The audio is still not touched. The row stays visible so the user can see
  /// what happened rather than watching a recording quietly disappear.
  Future<void> markUnsendable(String uid, String reason) async {
    await (update(localRecordings)..where((r) => _activeUid(r, uid))).write(
      LocalRecordingsCompanion(
        state: const Value(RecordingState.failed),
        lastError: Value(reason),
      ),
    );
  }

  /// The whole file is up; the server is working on it.
  Future<void> markProcessing(String uid) async {
    await (update(localRecordings)..where((r) => _activeUid(r, uid))).write(
      const LocalRecordingsCompanion(
        state: Value(RecordingState.processing),
        lastError: Value(null),
      ),
    );
  }

  /// The note exists on the server. This is the only point at which the local
  /// audio is safe to delete.
  Future<void> markDone(String uid, int noteId) async {
    await (update(localRecordings)..where((r) => _activeUid(r, uid))).write(
      LocalRecordingsCompanion(
        state: const Value(RecordingState.done),
        noteId: Value(noteId),
        lastError: const Value(null),
      ),
    );
  }

  /// How many recordings are waiting — what the app bar's quiet "2 queued"
  /// count reads. Anything not yet confirmed on the server counts.
  Future<int> pendingCount() async {
    final pending = [
      ..._drainable,
      RecordingState.uploading,
      RecordingState.processing,
    ];
    final count = localRecordings.uid.count();
    final query = selectOnly(localRecordings)
      ..addColumns([count])
      ..where(localRecordings.state.isInValues(pending));
    return await query.map((r) => r.read(count)).getSingle() ?? 0;
  }

  /// Watch that same count, so the app bar updates itself.
  Stream<int> watchPendingCount() {
    final pending = [
      ..._drainable,
      RecordingState.uploading,
      RecordingState.processing,
    ];
    final count = localRecordings.uid.count();
    final query = selectOnly(localRecordings)
      ..addColumns([count])
      ..where(localRecordings.state.isInValues(pending));
    return query.map((r) => r.read(count) ?? 0).watchSingle();
  }

  /// Everything in the outbox, newest first — the library renders these inline
  /// among the server's notes rather than behind a banner.
  Stream<List<LocalRecording>> watchAll() {
    return (select(localRecordings)..orderBy([
          (r) => OrderingTerm(expression: r.startedAt, mode: OrderingMode.desc),
        ]))
        .watch();
  }

  /// Rows fully uploaded and waiting for the server to say the note exists.
  ///
  /// This is the queue for the last step of the round trip. Until something
  /// asks the server about these, `markDone` is never reached, the local audio
  /// is never released, and the library shows the recording as pending for
  /// ever — which is precisely what it did before anything drove the outbox.
  Future<List<LocalRecording>> awaitingConfirmation() {
    return (select(localRecordings)
          ..where((r) => r.state.equalsValue(RecordingState.processing))
          ..orderBy([(r) => OrderingTerm(expression: r.startedAt)]))
        .get();
  }

  /// Forget one recording. The caller deletes the file; this drops the row.
  Future<void> remove(String uid) async {
    await (delete(localRecordings)..where((r) => r.uid.equals(uid))).go();
  }

  /// Sign-out. A signed-out phone retains nothing.
  Future<void> clear() => delete(localRecordings).go();
}
