/// The local schema (architecture §4).
///
/// Two different jobs live here and they are not symmetrical:
///
/// * [LocalRecordings] is the **outbox**, and the single source of truth for
///   anything not yet on the server. A row exists before any network call, and
///   survives the app being killed. Losing one loses audio.
/// * [LocalNotes] and [LocalTodos] are a **read cache** of what the server
///   already holds, so the library is readable offline. On conflict the server
///   wins. [LocalNoteDrafts] keeps an unsaved edit on this phone until a save
///   reaches the server — it is not a merge queue.
library;

import 'package:drift/drift.dart';

/// How far a recording has got. Persisted by name, not by index: a reordering
/// of this enum must not silently reinterpret rows already on disk.
enum RecordingState {
  /// Written to disk, waiting for the upload worker.
  queued,

  /// Chunks are going up now.
  uploading,

  /// A chunk failed. Waiting out the backoff before trying again.
  retryPending,

  /// Fully uploaded; the server is transcribing and enriching.
  processing,

  /// The note exists on the server. The local audio can go.
  done,

  /// Gave up, or the user discarded it. Audio is kept until they say
  /// otherwise — see `UploadWorker`, which never deletes audio on failure.
  failed,

  /// Local deletion was requested. A server cancellation is still pending.
  deleting,

  /// Hidden until the phone can remove all remaining copies of the audio.
  deleted;

  bool get isDeletion => this == deleting || this == deleted;
}

/// What the user was doing when they recorded. Mirrors the backend's `Mode`.
enum RecordingMode { quicknote, meeting }

/// The outbox.
///
/// `uid` is the primary key and is generated on the phone, matching
/// `Recording.uid` on the server. It is only unique within an account, which is
/// exactly why the server never looks one up without the owning account
/// alongside it.
class LocalRecordings extends Table {
  TextColumn get uid => text()();
  TextColumn get mode => textEnum<RecordingMode>()();
  DateTimeColumn get startedAt => dateTime()();
  IntColumn get durationS => integer().withDefault(const Constant(0))();

  /// The local PCM file. The durable copy: it is complete on disk before the
  /// first byte is uploaded, so a network failure can never cost audio.
  TextColumn get filePath => text()();
  IntColumn get bytesTotal => integer().withDefault(const Constant(0))();
  IntColumn get chunksTotal => integer().withDefault(const Constant(0))();

  /// The resume point — how many chunks the server has acknowledged. Advanced
  /// only after a 2xx, so it is crash-safe by construction.
  IntColumn get chunksAcked => integer().withDefault(const Constant(0))();

  TextColumn get state => textEnum<RecordingState>().withDefault(
    Constant(RecordingState.queued.name),
  )();

  /// When the user agreed to record a meeting. Non-null is a **precondition**
  /// for a meeting row existing at all — see `LocalRecordingsDao.enqueue`.
  DateTimeColumn get consentAt => dateTime().nullable()();

  TextColumn get lastError => text().nullable()();
  IntColumn get attemptCount => integer().withDefault(const Constant(0))();

  /// Which audio source actually opened — `mic`, `voiceRecognition`, or one of
  /// those noting which failure it followed. Empty when the capture predates
  /// MA-24 or never opened at all.
  ///
  /// Kept with the recording rather than only shown live, because the question
  /// it answers ("was the microphone working when this was made?") is normally
  /// asked afterwards, about a recording that has already turned out to be
  /// empty.
  TextColumn get captureSource => text().withDefault(const Constant(''))();

  /// The loudest input level seen while recording, 0..1. Zero means every
  /// sample was digital silence — which is a different failure from no audio
  /// at all, and has a different cause.
  RealColumn get peakLevel => real().withDefault(const Constant(0))();

  /// The origin and account allowed to retry an outstanding cancellation.
  TextColumn get deletionAccount => text().nullable()();

  /// Set once the server confirms the note exists.
  IntColumn get noteId => integer().nullable()();

  @override
  Set<Column> get primaryKey => {uid};
}

/// **Consent is enforced by the database, not only by the DAO.**
///
/// `LocalRecordingsDao.enqueue` checks too, and gives a readable error — but a
/// Dart-level check is only as good as every caller going through it, and
/// anything holding the database can call `into(localRecordings).insert(...)`
/// directly. The design brief calls consent a hard gate that cannot be turned
/// off (§5.6), so it is also a property of the data: a meeting row without a
/// `consent_at` cannot be written by any code path at all.
///
/// Triggers rather than a `CHECK` table constraint because Drift's generator
/// does not currently emit `customConstraints` into the table DDL — a `CHECK`
/// written there compiles, looks right, and enforces nothing, which is worse
/// than not having it. These run on both INSERT and UPDATE: without the second
/// one, a consented meeting could have its `consent_at` cleared afterwards.
const meetingConsentTriggers = <String>[
  '''
CREATE TRIGGER IF NOT EXISTS ps_meeting_needs_consent_on_insert
BEFORE INSERT ON local_recordings
FOR EACH ROW WHEN NEW.mode = 'meeting' AND NEW.consent_at IS NULL
BEGIN
  SELECT RAISE(ABORT, 'a meeting cannot be stored without consent');
END''',
  '''
CREATE TRIGGER IF NOT EXISTS ps_meeting_needs_consent_on_update
BEFORE UPDATE ON local_recordings
FOR EACH ROW WHEN NEW.mode = 'meeting' AND NEW.consent_at IS NULL
BEGIN
  SELECT RAISE(ABORT, 'a meeting cannot be stored without consent');
END''',
];

/// Server-side notes, cached for offline reading. Keyed by the server's id.
class LocalNotes extends Table {
  IntColumn get id => integer()();
  TextColumn get uid => text()();
  TextColumn get title => text().withDefault(const Constant(''))();
  TextColumn get category => text().withDefault(const Constant(''))();
  TextColumn get mode => textEnum<RecordingMode>()();

  /// Comma-separated, the same shape the API returns.
  TextColumn get tags => text().withDefault(const Constant(''))();
  TextColumn get body => text().withDefault(const Constant(''))();
  DateTimeColumn get createdAt => dateTime()();
  IntColumn get durationS => integer().withDefault(const Constant(0))();

  /// Unread state is server-side (`POST /api/notes/{id}/read`). Cached here
  /// only so the list can render offline; the server is what decides.
  BoolColumn get unread => boolean().withDefault(const Constant(true))();

  /// "ok" | "no_engine" | "failed" | "too_long". A meeting that could not be
  /// summarised must say which, never show a silently degraded summary.
  TextColumn get enrichStatus => text().withDefault(const Constant('ok'))();
  IntColumn get openTodoCount => integer().withDefault(const Constant(0))();
  DateTimeColumn get syncedAt => dateTime()();

  /// Detail fields, filled when the note is opened. A list refresh must not
  /// wipe them: the library payload does not carry the transcript.
  TextColumn get rawTranscript => text().withDefault(const Constant(''))();
  TextColumn get cleanedText => text().withDefault(const Constant(''))();
  TextColumn get summary => text().withDefault(const Constant(''))();
  TextColumn get topicsJson => text().withDefault(const Constant(''))();
  TextColumn get openJson => text().withDefault(const Constant(''))();
  IntColumn get noteRev => integer().withDefault(const Constant(0))();
  DateTimeColumn get editedAt => dateTime().nullable()();
  BoolColumn get canRestoreOriginalTranscript =>
      boolean().withDefault(const Constant(false))();
  BoolColumn get canRestoreOriginalSummary =>
      boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {id};
}

/// An edit that has not reached the server yet. One row per note.
///
/// Saving still needs a connection. This only keeps the text if the phone
/// goes offline, or the app is backgrounded, before that save succeeds.
class LocalNoteDrafts extends Table {
  IntColumn get noteId => integer()();
  IntColumn get baseRev => integer().withDefault(const Constant(0))();
  TextColumn get title => text().withDefault(const Constant(''))();
  TextColumn get category => text().withDefault(const Constant(''))();
  TextColumn get tagsJson => text().withDefault(const Constant('[]'))();
  TextColumn get summary => text().withDefault(const Constant(''))();
  TextColumn get cleanedText => text().withDefault(const Constant(''))();
  TextColumn get rawTranscript => text().withDefault(const Constant(''))();
  DateTimeColumn get updatedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {noteId};
}

/// Server-side to-dos, cached for offline reading.
///
/// **Every field the to-do screen draws is here**, which is why this carries
/// the note's title and mode rather than only its id. A cache that stored less
/// than the screen renders would come back offline as a list of bare sentences
/// with no way to tell which conversation each came from — technically a
/// cache, and not one worth having.
class LocalTodos extends Table {
  IntColumn get id => integer()();

  /// Nullable, because the server's is: a to-do can outlive the note it came
  /// from.
  IntColumn get noteId => integer().nullable()();

  /// The to-do itself. Named `label` rather than `text` because a getter called
  /// `text` would shadow Drift's own `text()` column builder — the class then
  /// silently produces no schema at all rather than failing to compile.
  TextColumn get label => text()();
  TextColumn get status => text().withDefault(const Constant('open'))();
  TextColumn get owner => text().withDefault(const Constant(''))();

  /// ISO `YYYY-MM-DD`. Either the user's own, or one the pipeline heard in the
  /// transcript — which [dueFromTranscript] then marks as such, because the
  /// difference is the whole reason spoken deadlines are not silently adopted.
  TextColumn get dueDate => text().nullable()();
  BoolColumn get dueFromTranscript =>
      boolean().withDefault(const Constant(false))();

  TextColumn get noteTitle => text().withDefault(const Constant(''))();
  TextColumn get noteMode => textEnum<RecordingMode>().withDefault(
    Constant(RecordingMode.quicknote.name),
  )();

  /// JSON array of category ids, `[]` when the to-do has none. Ids the cache
  /// no longer has a category row for are dropped when the list is read back.
  TextColumn get categoryIdsJson => text().withDefault(const Constant('[]'))();

  DateTimeColumn get syncedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}

/// The user's categories, cached so the filter row still draws offline.
///
/// Replaced wholesale whenever `GET /api/todo-categories` succeeds. A deleted
/// category disappears on the next refresh; until then a to-do may mention an
/// id this table no longer has, and that id is ignored rather than shown.
class LocalTodoCategories extends Table {
  IntColumn get id => integer()();
  TextColumn get name => text()();
  TextColumn get colorKey => text()();
  IntColumn get position => integer().withDefault(const Constant(0))();
  DateTimeColumn get syncedAt => dateTime()();

  @override
  Set<Column> get primaryKey => {id};
}
