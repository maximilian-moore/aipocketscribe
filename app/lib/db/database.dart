import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'daos/library_cache_dao.dart';
import 'daos/recordings_dao.dart';
import 'tables.dart';

part 'database.g.dart';

/// The local database: the outbox, plus a read cache of the server's notes and
/// to-dos.
///
/// It lives in the app's private container. Sign-out clears account data and
/// retains local cleanup markers until the associated audio is gone.
@DriftDatabase(
  tables: [
    LocalRecordings,
    LocalNotes,
    LocalTodos,
    LocalTodoCategories,
    LocalNoteDrafts,
  ],
  daos: [LocalRecordingsDao, LibraryCacheDao],
)
class PsDatabase extends _$PsDatabase {
  PsDatabase(super.e);

  /// The real one, on disk.
  PsDatabase.open() : super(_openConnection());

  /// An in-memory database, for tests.
  PsDatabase.memory() : super(NativeDatabase.memory());

  @override
  int get schemaVersion => 6;

  /// Empties the cached copy of the server's library, leaving the outbox
  /// alone (MA-16, MA-20).
  ///
  /// Used when the phone is pointed at a different server. The cache is keyed
  /// by the **server's** row ids, and two servers both have a note 1 — so
  /// without this, switching servers leaves the previous one's notes on screen
  /// until a refresh succeeds, shows them indefinitely offline, and then
  /// merges the two libraries rather than replacing one with the other.
  ///
  /// The outbox is deliberately not touched: it holds audio that exists
  /// nowhere else, and throwing it away is a decision for the person who
  /// recorded it, not a side effect of changing an address.
  Future<void> clearLibraryCache() async {
    await transaction(() async {
      await delete(localTodos).go();
      await delete(localTodoCategories).go();
      await delete(localNotes).go();
      await delete(localNoteDrafts).go();
    });
  }

  /// Discards queued recordings and retires remote deletion retries (MA-16).
  ///
  /// Used when the phone is pointed at a different server, after the person
  /// has been told how many recordings that destroys. They were captured for
  /// the old server and cannot be sent to the new one — a uid means nothing
  /// across accounts, and a recording somebody made for one server arriving on
  /// another is worse than losing it.
  ///
  /// The audio files are deleted by the caller, which is the only place that
  /// knows where they live.
  Future<List<String>> discardOutbox() async {
    return transaction(() async {
      final rows = await select(localRecordings).get();
      await localRecordingsDao.leaveAccount();
      return [for (final row in rows) row.filePath];
    });
  }

  /// Clears account data for sign-out (MA-16).
  ///
  /// The tables are cleared rather than the file deleted: the connection is
  /// open and other objects hold a reference to it, and a deleted file under a
  /// live handle is a far stranger state to recover from than an empty one.
  ///
  /// One transaction, so a failure part way through does not leave notes
  /// cleared and the outbox — the record of what audio still exists — behind.
  Future<void> wipe() async {
    await transaction(() async {
      for (final table in allTables) {
        if (table != localRecordings) await delete(table).go();
      }
      await localRecordingsDao.leaveAccount();
    });
  }

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await m.createAll();
      for (final trigger in meetingConsentTriggers) {
        await customStatement(trigger);
      }
    },
    // v2 (MA-20) gave `local_todos` everything the to-do screen draws, so an
    // offline list is not a column of bare sentences with no note behind them.
    //
    // **The two cache tables are dropped and rebuilt rather than altered.**
    // One of the new columns makes `note_id` nullable, which SQLite cannot do
    // in place — but more to the point, nothing in either table is worth
    // preserving: they hold a copy of rows the server still has, and the next
    // refresh fills them again. `local_recordings` is the table where a lost
    // row costs audio, and it is deliberately not touched here.
    //
    // v3 (MA-24) adds the two capture diagnostics to `local_recordings`.
    // **Added in place, never by rebuilding the table.** Every other migration
    // here drops and recreates, which is safe for the cache tables and would
    // be catastrophic here: a row in `local_recordings` is the only record
    // that a piece of audio on this phone exists, and losing one strands the
    // file for ever. Both columns have defaults, so existing rows simply read
    // as "not known", which is the truth about a recording made before the
    // app measured any of it.
    //
    // v4 (BL-013) adds category ids on each cached to-do and a table of the
    // categories themselves. The to-do rows stay: they are a cache, but the
    // upgrade is an added column with a default, so there is nothing to
    // rebuild and nothing to lose. The new table starts empty and fills on
    // the next refresh.
    onUpgrade: (m, from, to) async {
      if (from < 2) {
        await m.deleteTable(localTodos.actualTableName);
        await m.deleteTable(localNotes.actualTableName);
        await m.createTable(localNotes);
        await m.createTable(localTodos);
      }
      if (from < 3) {
        await _addColumnIfMissing(
          m,
          localRecordings,
          localRecordings.captureSource,
        );
        await _addColumnIfMissing(
          m,
          localRecordings,
          localRecordings.peakLevel,
        );
      }
      if (from < 4) {
        await _addColumnIfMissing(m, localTodos, localTodos.categoryIdsJson);
        final present = await customSelect(
          "SELECT name FROM sqlite_master WHERE type = 'table' "
          "AND name = 'local_todo_categories'",
        ).get();
        if (present.isEmpty) {
          await m.createTable(localTodoCategories);
        }
      }
      // v5 (BL-002) keeps an offline edit and enough of an opened note to
      // read it with the radio off. Both are added in place: the cache rows
      // already on the phone are still the right notes.
      if (from < 5) {
        await _addColumnIfMissing(m, localNotes, localNotes.rawTranscript);
        await _addColumnIfMissing(m, localNotes, localNotes.cleanedText);
        await _addColumnIfMissing(m, localNotes, localNotes.summary);
        await _addColumnIfMissing(m, localNotes, localNotes.topicsJson);
        await _addColumnIfMissing(m, localNotes, localNotes.openJson);
        await _addColumnIfMissing(m, localNotes, localNotes.noteRev);
        await _addColumnIfMissing(m, localNotes, localNotes.editedAt);
        await _addColumnIfMissing(
          m,
          localNotes,
          localNotes.canRestoreOriginalTranscript,
        );
        await _addColumnIfMissing(
          m,
          localNotes,
          localNotes.canRestoreOriginalSummary,
        );
        final drafts = await customSelect(
          "SELECT name FROM sqlite_master WHERE type = 'table' "
          "AND name = 'local_note_drafts'",
        ).get();
        if (drafts.isEmpty) {
          await m.createTable(localNoteDrafts);
        }
      }
      if (from < 6) {
        await _addColumnIfMissing(
          m,
          localRecordings,
          localRecordings.deletionAccount,
        );
      }
    },
    beforeOpen: (details) async {
      // Also here, and idempotent: a database created before these existed
      // would otherwise never get them, and the whole point is that the rule
      // holds for every write regardless of which code path made it.
      for (final trigger in meetingConsentTriggers) {
        await customStatement(trigger);
      }
    },
  );

  /// `ALTER TABLE ... ADD COLUMN`, but only if it is not already there.
  ///
  /// Idempotent for the same reason the consent triggers are. A migration step
  /// that throws leaves the database at its old version and runs again on the
  /// next launch — so a step that half-succeeded once would fail for ever
  /// afterwards, on the column it had already added. `local_recordings` is the
  /// table where a row that cannot be read is audio nobody can reach, so it
  /// gets the careful version.
  Future<void> _addColumnIfMissing(
    Migrator m,
    TableInfo<Table, dynamic> table,
    GeneratedColumn<Object> column,
  ) async {
    final existing = await customSelect(
      "SELECT name FROM pragma_table_info('${table.actualTableName}')",
    ).get();
    final names = {for (final row in existing) row.read<String>('name')};
    if (names.contains(column.name)) return;
    await m.addColumn(table, column);
  }

  static QueryExecutor _openConnection() {
    return LazyDatabase(() async {
      final dir = await getApplicationDocumentsDirectory();
      return NativeDatabase.createInBackground(
        File(p.join(dir.path, 'pocketscribe.sqlite')),
      );
    });
  }
}
