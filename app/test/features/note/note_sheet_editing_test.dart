import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketscribe/api/failures.dart';
import 'package:pocketscribe/api/notes_api.dart';
import 'package:pocketscribe/db/database.dart';
import 'package:pocketscribe/db/tables.dart';
import 'package:pocketscribe/features/note/note_sheet.dart';
import 'package:pocketscribe/sync/library_cache.dart';
import 'package:pocketscribe/theme/theme.dart';
// sqlite3 is already in the graph through drift; the migration test opens a
// v4 file before Drift sees it.
// ignore: depend_on_referenced_packages
import 'package:sqlite3/sqlite3.dart';

import '../../support/fake_notes_api.dart';

class _Api extends FakeNotesApiBase {
  final updates = <Map<String, Object?>>[];
  final restores = <Map<String, Object?>>[];
  Object? updateThrows;
  Object? Function(int call)? updateThrowAt;
  NoteDetail? updateReply;
  NoteDetail? restoreReply;
  int updateCalls = 0;

  @override
  Future<NoteDetail> update(
    int id, {
    String? title,
    String? category,
    List<String>? tags,
    String? cleanedText,
    String? rawTranscript,
    String? summary,
    int? expectedRev,
  }) async {
    updates.add({
      'title': title,
      'summary': summary,
      'cleanedText': cleanedText,
      'rawTranscript': rawTranscript,
      'expectedRev': expectedRev,
    });
    final call = updateCalls++;
    final thrown =
        updateThrowAt?.call(call) ?? (call == 0 ? updateThrows : null);
    if (thrown != null) throw thrown;
    return updateReply!;
  }

  @override
  Future<NoteDetail> restoreOriginal(
    int id, {
    required String target,
    int? expectedRev,
  }) async {
    restores.add({'target': target, 'expectedRev': expectedRev});
    return restoreReply!;
  }
}

NoteDetail _note({
  RecordingKind mode = RecordingKind.meeting,
  String title = 'Quarterly planning',
  String summary = 'we agreed the budget',
  String cleaned = 'a tidied quick note',
  String transcript = 'the raw words as spoken',
  int noteRev = 4,
  bool restoreTranscript = false,
  bool restoreSummary = false,
}) {
  return NoteDetail(
    id: 12,
    uid: 'uid-12',
    title: title,
    category: 'work',
    tags: const ['work'],
    cleanedText: cleaned,
    rawTranscript: transcript,
    summary: summary,
    topics: const [],
    openItems: const [],
    enrichStatus: 'ok',
    mode: mode,
    language: 'en',
    durationSeconds: 60,
    date: DateTime.utc(2026, 9, 3, 14, 20),
    hasAudio: false,
    edited: false,
    noteRev: noteRev,
    canRestoreOriginalTranscript: restoreTranscript,
    canRestoreOriginalSummary: restoreSummary,
    todos: const [],
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Api api;

  Future<void> open(
    WidgetTester tester,
    NoteDetail note, {
    PsDatabase? db,
  }) async {
    api = _Api();
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(
      MaterialApp(
        theme: buildPsTheme(),
        home: Scaffold(
          body: NoteSheet(note: note, api: api, cache: db?.libraryCacheDao),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(Duration.zero);
  }

  testWidgets(
    'BL-002-T09 edit tabs save changed fields and restore asks first',
    (tester) async {
      final note = _note(restoreSummary: true, restoreTranscript: true);
      await open(tester, note);
      await tester.tap(find.byKey(const Key('note.edit')));
      await tester.pump();

      expect(find.byKey(const Key('note.editTab.details')), findsOneWidget);
      expect(find.byKey(const Key('note.titleField')), findsOneWidget);

      await tester.tap(find.byKey(const Key('note.editTab.summary')));
      await tester.pump();
      await tester.enterText(
        find.byKey(const Key('note.summaryField')),
        'Qubit plan',
      );

      await tester.tap(find.byKey(const Key('note.editTab.transcript')));
      await tester.pump();
      await tester.enterText(
        find.byKey(const Key('note.transcriptField')),
        'spoken Qubit',
      );
      expect(find.textContaining('characters'), findsOneWidget);

      api.updateReply = _note(
        summary: 'Qubit plan',
        transcript: 'spoken Qubit',
        restoreSummary: true,
        restoreTranscript: true,
      );
      await tester.tap(find.byKey(const Key('note.save')));
      await tester.pump();
      await tester.pump();

      expect(api.updates.single['summary'], 'Qubit plan');
      expect(api.updates.single['rawTranscript'], 'spoken Qubit');
      expect(api.updates.single['title'], isNull);
      expect(api.updates.single['expectedRev'], 4);

      await tester.tap(find.byKey(const Key('note.segment.summary')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('note.restore.summary')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('note.confirm.cancel')));
      await tester.pumpAndSettle();
      expect(api.restores, isEmpty);

      api.restoreReply = _note(summary: 'we agreed the budget');
      await tester.tap(find.byKey(const Key('note.restore.summary')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('note.confirm.ok')));
      await tester.pumpAndSettle();
      expect(api.restores.single['target'], 'summary');
      expect(api.restores.single['expectedRev'], 4);

      await settle(tester);
    },
  );

  testWidgets('BL-002-T09 a quick note can edit the cleaned text', (
    tester,
  ) async {
    await open(tester, _note(mode: RecordingKind.quicknote));
    await tester.tap(find.byKey(const Key('note.edit')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('note.editTab.summary')));
    await tester.pump();
    expect(find.byKey(const Key('note.cleanedField')), findsOneWidget);
    await tester.enterText(
      find.byKey(const Key('note.cleanedField')),
      'tidied Qubit',
    );
    api.updateReply = _note(
      mode: RecordingKind.quicknote,
      cleaned: 'tidied Qubit',
    );
    await tester.tap(find.byKey(const Key('note.save')));
    await tester.pump();
    await tester.pump();
    expect(api.updates.single['cleanedText'], 'tidied Qubit');
    expect(api.updates.single['expectedRev'], 4);
    await settle(tester);
  });

  testWidgets(
    'BL-002-T10 dirty close asks, and re-run names what it replaces',
    (tester) async {
      await open(tester, _note());
      await tester.tap(find.byKey(const Key('note.edit')));
      await tester.pump();
      await tester.enterText(
        find.byKey(const Key('note.titleField')),
        'A better title',
      );
      await tester.tap(find.byKey(const Key('note.cancelEdit')));
      await tester.pumpAndSettle();

      expect(find.text('Discard unsaved changes?'), findsOneWidget);
      await tester.tap(find.byKey(const Key('note.discard.keep')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('note.titleField')), findsOneWidget);
      expect(find.text('A better title'), findsOneWidget);

      await tester.tap(find.byKey(const Key('note.cancelEdit')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('note.discard.ok')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('note.titleField')), findsNothing);
      expect(find.text('Quarterly planning'), findsOneWidget);

      await tester.tap(find.byKey(const Key('note.rerun')));
      await tester.pumpAndSettle();
      expect(find.textContaining('transcript edits are kept'), findsOneWidget);
      expect(
        find.textContaining('note to-dos will be replaced'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('note.confirm.cancel')));
      await tester.pumpAndSettle();
      await settle(tester);
    },
  );

  testWidgets('BL-002-T11 a conflict can overwrite, reload, or copy the text', (
    tester,
  ) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    final db = PsDatabase.memory();
    addTearDown(db.close);
    final current = _note(title: 'From the other phone', noteRev: 7);
    await open(tester, _note(), db: db);
    await tester.tap(find.byKey(const Key('note.edit')));
    await tester.pump();
    await tester.enterText(
      find.byKey(const Key('note.titleField')),
      'My title',
    );

    api.updateThrowAt = (call) {
      if (call == 0) {
        return ConflictFailure(current.toJson());
      }
      if (call == 1) {
        return ConflictFailure(
          _note(title: 'Newer still', noteRev: 9).toJson(),
        );
      }
      return null;
    };
    await tester.tap(find.byKey(const Key('note.save')));
    await tester.pumpAndSettle();
    expect(find.text('Updated on another device'), findsOneWidget);

    await tester.tap(find.byKey(const Key('note.conflict.keep')));
    await tester.pumpAndSettle();
    expect(api.updates[1]['expectedRev'], 7);
    expect(find.text('Updated on another device'), findsOneWidget);
    expect(find.text('My title'), findsWidgets);
    final draft = await db.libraryCacheDao.draftFor(12);
    expect(draft?.baseRev, 7);

    await tester.tap(find.byKey(const Key('note.conflict.copy')));
    await tester.pumpAndSettle();
    expect(find.text('Copied to clipboard'), findsOneWidget);
    expect(copied, contains('Title'));
    expect(copied, contains('My title'));
    expect(find.text('My title'), findsWidgets);

    await settle(tester);
  });

  testWidgets('BL-002-T11 load latest replaces the form with the server note', (
    tester,
  ) async {
    await open(tester, _note());
    await tester.tap(find.byKey(const Key('note.edit')));
    await tester.pump();
    await tester.enterText(
      find.byKey(const Key('note.titleField')),
      'My title',
    );
    api.updateThrows = ConflictFailure(
      _note(title: 'Server title', noteRev: 8).toJson(),
    );
    await tester.tap(find.byKey(const Key('note.save')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('note.conflict.load')));
    await tester.pumpAndSettle();
    expect(find.text('Server title'), findsOneWidget);
    expect(find.byKey(const Key('note.titleField')), findsNothing);
    await settle(tester);
  });

  test('BL-002-T12 v4 to v5 adds drafts and detail columns', () async {
    final raw = sqlite3.openInMemory();
    raw.execute('''
      CREATE TABLE local_recordings (
        uid TEXT NOT NULL PRIMARY KEY,
        mode TEXT NOT NULL,
        consent_at INTEGER
      )
    ''');
    raw.execute('''
      CREATE TABLE local_notes (
        id INTEGER NOT NULL PRIMARY KEY,
        uid TEXT NOT NULL,
        title TEXT NOT NULL DEFAULT '',
        category TEXT NOT NULL DEFAULT '',
        mode TEXT NOT NULL,
        tags TEXT NOT NULL DEFAULT '',
        body TEXT NOT NULL DEFAULT '',
        created_at INTEGER NOT NULL,
        duration_s INTEGER NOT NULL DEFAULT 0,
        unread INTEGER NOT NULL DEFAULT 1,
        enrich_status TEXT NOT NULL DEFAULT 'ok',
        open_todo_count INTEGER NOT NULL DEFAULT 0,
        synced_at INTEGER NOT NULL
      )
    ''');
    raw.execute('PRAGMA user_version = 4');
    final db = PsDatabase(NativeDatabase.opened(raw));
    addTearDown(db.close);
    await db.customSelect('SELECT 1').get();

    final columns =
        (await db
                .customSelect(
                  "SELECT name FROM pragma_table_info('local_notes')",
                )
                .get())
            .map((row) => row.read<String>('name'))
            .toSet();
    expect(
      columns,
      containsAll([
        'raw_transcript',
        'cleaned_text',
        'summary',
        'topics_json',
        'open_json',
        'note_rev',
        'edited_at',
        'can_restore_original_transcript',
        'can_restore_original_summary',
      ]),
    );
    final tables =
        (await db
                .customSelect(
                  "SELECT name FROM sqlite_master WHERE type = 'table'",
                )
                .get())
            .map((row) => row.read<String>('name'));
    expect(tables, contains('local_note_drafts'));
  });

  test('BL-002-T12 replaceNotes keeps detail text and drops drafts of deleted notes', () async {
    final db = PsDatabase.memory();
    addTearDown(db.close);
    final now = DateTime.utc(2026, 9, 3);
    await db.libraryCacheDao.upsertNote(
      LocalNotesCompanion.insert(
        id: const Value(1),
        uid: 'keep',
        mode: RecordingMode.quicknote,
        createdAt: now,
        syncedAt: now,
        rawTranscript: const Value('kept transcript'),
        summary: const Value('kept summary'),
      ),
    );
    await db.libraryCacheDao.upsertNote(
      LocalNotesCompanion.insert(
        id: const Value(2),
        uid: 'gone',
        mode: RecordingMode.quicknote,
        createdAt: now,
        syncedAt: now,
        rawTranscript: const Value('doomed'),
      ),
    );
    await db.libraryCacheDao.saveDraft(
      noteId: 1,
      baseRev: 3,
      title: 'draft',
      category: '',
      tagsJson: '[]',
      summary: '',
      cleanedText: '',
      rawTranscript: 'draft words',
    );
    await db.libraryCacheDao.saveDraft(
      noteId: 2,
      baseRev: 1,
      title: 'bye',
      category: '',
      tagsJson: '[]',
      summary: '',
      cleanedText: '',
      rawTranscript: 'bye',
    );

    await db.libraryCacheDao.replaceNotes([
      noteToRow(
        NoteCard(
          id: 1,
          uid: 'keep',
          title: 'Renamed',
          category: '',
          tags: const [],
          mode: RecordingKind.quicknote,
          date: now,
          durationSeconds: 0,
          unread: false,
          openTodoCount: 0,
          snippet: 'card',
          enrichStatus: 'ok',
        ),
        syncedAt: now,
      ),
    ]);

    final kept = await db.libraryCacheDao.noteById(1);
    expect(kept!.title, 'Renamed');
    expect(kept.rawTranscript, 'kept transcript');
    expect(kept.summary, 'kept summary');
    expect(await db.libraryCacheDao.noteById(2), isNull);
    expect(
      (await db.libraryCacheDao.draftFor(1))!.rawTranscript,
      'draft words',
    );
    expect(await db.libraryCacheDao.draftFor(2), isNull);

    await db.clearLibraryCache();
    expect(await db.libraryCacheDao.draftFor(1), isNull);
  });

  testWidgets(
    'BL-002-T12 an offline save keeps a draft that can be retried or discarded',
    (tester) async {
      final db = PsDatabase.memory();
      addTearDown(db.close);
      await open(tester, _note(), db: db);
      await tester.tap(find.byKey(const Key('note.edit')));
      await tester.pump();
      await tester.enterText(
        find.byKey(const Key('note.titleField')),
        'Offline title',
      );
      api.updateThrows = const UnreachableFailure();
      await tester.tap(find.byKey(const Key('note.save')));
      await tester.pumpAndSettle();

      expect(find.text('Offline — draft saved on this device'), findsOneWidget);
      expect((await db.libraryCacheDao.draftFor(12))!.title, 'Offline title');

      await tester.tap(find.byKey(const Key('note.discardDraft')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('note.confirm.cancel')));
      await tester.pumpAndSettle();
      expect(await db.libraryCacheDao.draftFor(12), isNotNull);

      await tester.tap(find.byKey(const Key('note.discardDraft')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('note.confirm.ok')));
      await tester.pumpAndSettle();
      expect(await db.libraryCacheDao.draftFor(12), isNull);
      expect(find.text('Offline — draft saved on this device'), findsNothing);
      await settle(tester);
    },
  );

  testWidgets(
    'BL-002-T12 typing online debounces a local draft without showing the offline banner',
    (tester) async {
      final db = PsDatabase.memory();
      addTearDown(db.close);
      await open(tester, _note(), db: db);
      await tester.tap(find.byKey(const Key('note.edit')));
      await tester.pump();
      await tester.enterText(
        find.byKey(const Key('note.titleField')),
        'Online edit',
      );
      await tester.pump(const Duration(milliseconds: 600));

      expect((await db.libraryCacheDao.draftFor(12))!.title, 'Online edit');
      expect(find.text('Offline — draft saved on this device'), findsNothing);
      await settle(tester);
    },
  );
}

extension on NoteDetail {
  Map<String, dynamic> toJson() => {
    'id': id,
    'uid': uid,
    'title': title,
    'category': category,
    'tags': tags,
    'cleaned_text': cleanedText,
    'raw_transcript': rawTranscript,
    'summary': summary,
    'topics': const [],
    'open': const [],
    'enrich_status': enrichStatus,
    'mode': mode == RecordingKind.meeting ? 'meeting' : 'quicknote',
    'language': language,
    'duration_s': durationSeconds,
    'has_audio': hasAudio,
    'edited': edited,
    'note_rev': noteRev,
    'todos': const [],
  };
}
