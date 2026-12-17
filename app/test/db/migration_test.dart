import 'package:drift/drift.dart' show Migrator, Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketscribe/db/database.dart';
import 'package:pocketscribe/db/tables.dart';

void main() {
  test('the current schema opens clean', () async {
    // Cheap, and it catches the failure that otherwise only shows up on a real
    // device: a table definition that compiles but does not produce valid DDL.
    final db = PsDatabase.memory();
    addTearDown(db.close);

    expect(db.schemaVersion, 6);
    // Forces the schema to actually be created, rather than lazily deferred.
    expect(await db.localRecordingsDao.pendingCount(), 0);
    expect(await db.select(db.localNotes).get(), isEmpty);
    expect(await db.select(db.localTodos).get(), isEmpty);
  });

  test('v2 gives a cached to-do everything the screen draws', () async {
    // A cache that stored less than the to-do screen renders would come back
    // offline as a column of bare sentences with no conversation behind them.
    final db = PsDatabase.memory();
    addTearDown(db.close);
    final columns =
        (await db
                .customSelect(
                  "SELECT name FROM pragma_table_info('local_todos')",
                )
                .get())
            .map((row) => row.read<String>('name'))
            .toSet();

    expect(
      columns,
      containsAll(['owner', 'due_from_transcript', 'note_title', 'note_mode']),
    );
  });

  test(
    'the v1 upgrade rebuilds the cache and leaves the outbox alone',
    () async {
      // The two cache tables hold a copy of rows the server still has, so
      // dropping them costs a refresh. `local_recordings` is the table where a
      // lost row costs audio, and the upgrade must not touch it.
      final db = PsDatabase.memory();
      addTearDown(db.close);
      await db.localRecordingsDao.enqueue(
        LocalRecordingsCompanion.insert(
          uid: 'survivor',
          mode: RecordingMode.quicknote,
          startedAt: DateTime.utc(2026, 1, 1),
          filePath: '/tmp/survivor.pcm',
        ),
      );

      await db.migration.onUpgrade(Migrator(db), 1, db.schemaVersion);

      expect(await db.localRecordingsDao.byUid('survivor'), isNotNull);
      expect(await db.select(db.localNotes).get(), isEmpty);
      expect(await db.select(db.localTodos).get(), isEmpty);
    },
  );

  test('the v3 upgrade can run twice without failing', () async {
    // A migration step that throws leaves the database at its old version and
    // runs again on the next launch. If adding the MA-24 columns failed on a
    // column it had already added, that database would never open again — so
    // the step is idempotent, and this is what says so.
    final db = PsDatabase.memory();
    addTearDown(db.close);

    await db.migration.onUpgrade(Migrator(db), 2, 3);
    await db.migration.onUpgrade(Migrator(db), 2, 3);

    final columns =
        (await db
                .customSelect(
                  "SELECT name FROM pragma_table_info('local_recordings')",
                )
                .get())
            .map((row) => row.read<String>('name'))
            .toSet();
    expect(columns, containsAll(['capture_source', 'peak_level']));
  });

  test('a recording remembers what the microphone was doing', () async {
    // The figures are read after the fact, about a recording that has already
    // turned out to be empty — so they have to survive being written down.
    final db = PsDatabase.memory();
    addTearDown(db.close);
    await db.localRecordingsDao.enqueue(
      LocalRecordingsCompanion.insert(
        uid: 'diag',
        mode: RecordingMode.quicknote,
        startedAt: DateTime.utc(2026, 1, 1),
        filePath: '/tmp/diag.pcm',
        captureSource: const Value('voiceRecognition (after mic)'),
        peakLevel: const Value(0.42),
      ),
    );

    final row = await db.localRecordingsDao.byUid('diag');
    expect(row!.captureSource, 'voiceRecognition (after mic)');
    expect(row.peakLevel, closeTo(0.42, 0.0001));
  });

  test('every table the architecture names exists', () async {
    final db = PsDatabase.memory();
    addTearDown(db.close);
    final names = db.allTables.map((t) => t.actualTableName).toSet();
    expect(
      names,
      containsAll(['local_recordings', 'local_notes', 'local_todos']),
    );
  });

  test('recording state and mode round-trip by name, not by index', () async {
    // Persisted by name on purpose: reordering either enum must not silently
    // reinterpret rows already on disk.
    final db = PsDatabase.memory();
    addTearDown(db.close);
    await db.localRecordingsDao.enqueue(
      LocalRecordingsCompanion.insert(
        uid: 'a',
        mode: RecordingMode.quicknote,
        startedAt: DateTime.utc(2026, 1, 1),
        filePath: '/tmp/a.pcm',
      ),
    );
    final raw = await db
        .customSelect('SELECT mode, state FROM local_recordings')
        .getSingle();
    expect(raw.read<String>('mode'), 'quicknote');
    expect(raw.read<String>('state'), 'queued');
  });
}
