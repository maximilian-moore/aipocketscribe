import 'package:drift/drift.dart' show Variable;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketscribe/api/todos_api.dart';
import 'package:pocketscribe/db/database.dart';
import 'package:pocketscribe/features/todos/todos_controller.dart';
import 'package:pocketscribe/features/todos/todos_screen.dart';
import 'package:pocketscribe/sync/library_cache.dart';
import 'package:pocketscribe/theme/theme.dart';
// sqlite3 is drift's driver. The test opens a v3 file before Drift migrates it.
// ignore: depend_on_referenced_packages
import 'package:sqlite3/sqlite3.dart';

/// A v3 cache: the tables the app had before categories, with `user_version`
/// still at 3 so opening it runs the 3 → 4 migration.
Database _v3() {
  final raw = sqlite3.openInMemory();
  raw.execute('PRAGMA user_version = 3');
  raw.execute('''
CREATE TABLE local_recordings (
  uid TEXT NOT NULL PRIMARY KEY,
  mode TEXT NOT NULL,
  started_at INTEGER NOT NULL,
  duration_s INTEGER NOT NULL DEFAULT 0,
  file_path TEXT NOT NULL,
  bytes_total INTEGER NOT NULL DEFAULT 0,
  chunks_total INTEGER NOT NULL DEFAULT 0,
  chunks_acked INTEGER NOT NULL DEFAULT 0,
  state TEXT NOT NULL DEFAULT 'queued',
  consent_at INTEGER,
  last_error TEXT,
  attempt_count INTEGER NOT NULL DEFAULT 0,
  capture_source TEXT NOT NULL DEFAULT '',
  peak_level REAL NOT NULL DEFAULT 0.0,
  note_id INTEGER
)''');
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
)''');
  raw.execute('''
CREATE TABLE local_todos (
  id INTEGER NOT NULL PRIMARY KEY,
  note_id INTEGER,
  label TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'open',
  owner TEXT NOT NULL DEFAULT '',
  due_date TEXT,
  due_from_transcript INTEGER NOT NULL DEFAULT 0,
  note_title TEXT NOT NULL DEFAULT '',
  note_mode TEXT NOT NULL DEFAULT 'quicknote',
  synced_at INTEGER NOT NULL
)''');
  raw.execute(
    "INSERT INTO local_recordings (uid, mode, started_at, file_path) "
    "VALUES ('survivor', 'quicknote', 0, '/tmp/survivor.pcm')",
  );
  raw.execute(
    "INSERT INTO local_notes (id, uid, title, mode, created_at, synced_at) "
    "VALUES (4, 'note-4', 'Old note', 'quicknote', 0, 0)",
  );
  raw.execute(
    "INSERT INTO local_todos (id, note_id, label, note_title, synced_at) "
    "VALUES (8, 4, 'pay the invoice', 'Old note', 0)",
  );
  return raw;
}

class _OfflineApi implements TodosApi {
  @override
  Future<List<TodoItem>> list({TodoFilter filter = TodoFilter.bySource}) async {
    throw Exception('offline');
  }

  @override
  Future<List<TodoCategory>> listCategories() async =>
      throw Exception('offline');

  @override
  Future<TodoItem> setDone(TodoItem todo, {required bool done}) =>
      throw UnimplementedError();

  @override
  Future<TodoItem> setDueDate(TodoItem todo, DateTime? due) =>
      throw UnimplementedError();

  @override
  Future<TodoItem> setText(TodoItem todo, String text) =>
      throw UnimplementedError();

  @override
  Future<TodoItem> setCategories(TodoItem todo, List<int> categoryIds) =>
      throw UnimplementedError();

  @override
  Future<TodoCategory> createCategory(
    String name, {
    String colorKey = 'slate',
  }) => throw UnimplementedError();

  @override
  Future<TodoCategory> updateCategory(
    int id, {
    String? name,
    String? colorKey,
  }) => throw UnimplementedError();

  @override
  Future<void> deleteCategory(int id) => throw UnimplementedError();

  @override
  Future<int> backfillCategories() => throw UnimplementedError();

  @override
  Future<void> delete(int id) async {}

  @override
  Future<TodoItem> create({
    required String text,
    DateTime? dueDate,
    List<int>? categoryIds,
  }) => throw UnimplementedError();
}

void main() {
  testWidgets(
    'BL-013-T12 a v3 cache keeps its rows and hydrates tags offline',
    (tester) async {
      final db = PsDatabase(NativeDatabase.opened(_v3()));
      addTearDown(db.close);

      final version = await db.customSelect('PRAGMA user_version').getSingle();
      expect(version.read<int>('user_version'), 6);

      final recording = await db.localRecordingsDao.byUid('survivor');
      expect(recording, isNotNull);
      expect(await db.select(db.localNotes).get(), hasLength(1));
      final todo = (await db.select(db.localTodos).get()).single;
      expect(todo.label, 'pay the invoice');
      expect(todo.categoryIdsJson, '[]');

      final syncedAt = DateTime.utc(2026, 4, 1);
      await db.libraryCacheDao.replaceCategories([
        categoryToRow(
          const TodoCategory(
            id: 2,
            name: 'Work',
            colorKey: 'terracotta',
            position: 1,
          ),
          syncedAt: syncedAt,
        ),
      ]);
      await db.customUpdate(
        'UPDATE local_todos SET category_ids_json = ? WHERE id = ?',
        variables: [Variable('[2, 99]'), Variable(8)],
        updates: {db.localTodos},
      );

      final controller = TodosController(
        api: _OfflineApi(),
        cache: db.libraryCacheDao,
      );
      addTearDown(controller.dispose);
      await controller.load();

      expect(controller.value.categories.map((c) => c.name), ['Work']);
      expect(controller.value.items.single.text, 'pay the invoice');
      expect(controller.value.items.single.categories.map((c) => c.name), [
        'Work',
      ]);
      expect(controller.value.error, isNotNull);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildPsTheme(),
          home: TodosScreen(controller: controller),
        ),
      );
      await tester.pump();
      expect(find.byKey(const Key('todos.categoryFilter.2')), findsOneWidget);
      expect(
        find.byKey(const Key('todos.categoryFilter.unassigned')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('todos.tag.8.2')), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
      await tester.pump(Duration.zero);
    },
  );
}
