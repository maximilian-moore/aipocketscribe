/// MA-20 — the other direction.
///
/// MA-08 covers phone → server. Without this the app quietly goes stale: a
/// note captured on the ESP32, or a title edited in the dashboard, would never
/// appear on the phone. Two properties are worth testing directly: *when* it
/// goes and looks, and what the offline copy does when it cannot.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketscribe/api/failures.dart';
import 'package:pocketscribe/api/notes_api.dart';
import 'package:pocketscribe/api/todos_api.dart';
import 'package:pocketscribe/db/database.dart';
import 'package:pocketscribe/db/tables.dart';
import 'package:pocketscribe/features/library/library_controller.dart';
import 'package:pocketscribe/features/todos/todos_controller.dart';
import 'package:pocketscribe/sync/library_cache.dart';
import 'package:pocketscribe/sync/library_sync.dart';

import '../support/fake_notes_api.dart';

class FakeNotesApi extends FakeNotesApiBase {
  List<NoteCard> reply = const [];
  Object? throws;
  int calls = 0;

  @override
  Future<List<NoteCard>> list({
    String? query,
    NoteFilter filter = NoteFilter.all,
    String? tag,
    bool hasOpenTodos = false,
    NoteSort sort = NoteSort.newest,
  }) async {
    calls++;
    if (throws != null) throw throws!;
    return reply;
  }
}

class FakeTodosApi implements TodosApi {
  List<TodoItem> reply = const [];
  Object? throws;
  int calls = 0;

  @override
  Future<List<TodoItem>> list({TodoFilter filter = TodoFilter.bySource}) async {
    calls++;
    if (throws != null) throw throws!;
    return [
      for (final t in reply)
        if (filter.isDoneList == t.isDone) t,
    ];
  }

  @override
  Future<TodoItem> create({
    required String text,
    DateTime? dueDate,
    List<int>? categoryIds,
  }) => throw UnimplementedError();

  @override
  Future<TodoItem> setDone(TodoItem todo, {required bool done}) async =>
      todo.copyWith(status: done ? TodoStatus.done : TodoStatus.open);

  @override
  Future<TodoItem> setDueDate(TodoItem todo, DateTime? due) async =>
      todo.copyWith(dueDate: due);

  @override
  Future<TodoItem> setText(TodoItem todo, String text) async =>
      todo.copyWith(text: text);

  @override
  Future<List<TodoCategory>> listCategories() async => const [];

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
  Future<TodoItem> setCategories(TodoItem todo, List<int> categoryIds) =>
      throw UnimplementedError();

  @override
  Future<int> backfillCategories() => throw UnimplementedError();

  @override
  Future<void> delete(int id) async {}
}

NoteCard _note(int id, {String title = 'A note', bool unread = false}) {
  return NoteCard(
    id: id,
    uid: 'uid-$id',
    title: title,
    category: 'work',
    tags: const ['budget'],
    mode: RecordingKind.meeting,
    date: DateTime.utc(2026, 9, 3, 12).add(Duration(minutes: id)),
    durationSeconds: 61,
    unread: unread,
    openTodoCount: 2,
    snippet: 'what was said',
    enrichStatus: 'ok',
  );
}

TodoItem _todo(int id, {bool done = false}) {
  return TodoItem(
    id: id,
    text: 'do the thing $id',
    owner: 'Max',
    status: done ? TodoStatus.done : TodoStatus.open,
    dueDate: DateTime(2026, 9, 5),
    dueFromTranscript: true,
    noteId: 7,
    noteTitle: 'Budget review',
    noteMode: RecordingKind.meeting,
  );
}

void main() {
  late PsDatabase db;
  late FakeNotesApi notes;
  late FakeTodosApi todos;

  setUp(() {
    db = PsDatabase.memory();
    notes = FakeNotesApi();
    todos = FakeTodosApi();
  });
  tearDown(() => db.close());

  LibraryController library() => LibraryController(
    api: notes,
    outbox: db.localRecordingsDao,
    cache: db.libraryCacheDao,
    debounce: Duration.zero,
  );

  TodosController todoList() =>
      TodosController(api: todos, cache: db.libraryCacheDao);

  group('triggers', () {
    test('foreground refresh is throttled to once per 30 seconds', () async {
      var clock = DateTime.utc(2026, 9, 3, 12);
      var refreshes = 0;
      final sync = LibrarySync(
        refreshNotes: () async => refreshes++,
        refreshTodos: () async {},
        now: () => clock,
      );
      addTearDown(sync.dispose);

      expect(await sync.onForeground(), isTrue);
      expect(refreshes, 1);

      clock = clock.add(const Duration(seconds: 29));
      expect(await sync.onForeground(), isFalse);
      expect(refreshes, 1);

      clock = clock.add(const Duration(seconds: 2));
      expect(await sync.onForeground(), isTrue);
      expect(refreshes, 2);
    });

    test('does not poll on a timer while idle', () async {
      // Idle polling is a battery cost for a product where new content arrives
      // every few hours at most. The absence of a timer is the feature.
      var refreshes = 0;
      final sync = LibrarySync(
        refreshNotes: () async => refreshes++,
        refreshTodos: () async {},
        mutationDebounce: const Duration(milliseconds: 10),
      );
      addTearDown(sync.dispose);

      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(refreshes, 0);
    });

    test('a burst of local edits costs one refresh', () async {
      var refreshes = 0;
      final sync = LibrarySync(
        refreshNotes: () async => refreshes++,
        refreshTodos: () async {},
        mutationDebounce: const Duration(milliseconds: 20),
      );
      addTearDown(sync.dispose);

      sync
        ..refreshAfterMutation()
        ..refreshAfterMutation()
        ..refreshAfterMutation();
      expect(refreshes, 0, reason: 'nothing goes out until the burst settles');

      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(refreshes, 1);
    });

    test('a disposed sync fires nothing that was still pending', () async {
      var refreshes = 0;
      final sync = LibrarySync(
        refreshNotes: () async => refreshes++,
        refreshTodos: () async {},
        mutationDebounce: const Duration(milliseconds: 20),
      )..refreshAfterMutation();

      sync.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(refreshes, 0);
    });
  });

  group('the offline copy', () {
    test('server values overwrite local cached values', () async {
      notes.reply = [_note(1, title: 'Old title')];
      final first = library();
      addTearDown(first.dispose);
      await first.refresh();

      notes.reply = [_note(1, title: 'New title')];
      await first.refresh();

      final cached = await db.libraryCacheDao.notes();
      expect(cached.single.title, 'New title');
    });

    test('a note deleted on the server is removed locally', () async {
      notes.reply = [_note(1), _note(2)];
      final controller = library();
      addTearDown(controller.dispose);
      await controller.refresh();
      expect(await db.libraryCacheDao.notes(), hasLength(2));

      notes.reply = [_note(2)];
      await controller.refresh();

      final cached = await db.libraryCacheDao.notes();
      expect(cached.map((n) => n.id), [2]);
    });

    test('a note created on another device appears after refresh', () async {
      notes.reply = [_note(1)];
      final controller = library();
      addTearDown(controller.dispose);
      await controller.refresh();

      // The ESP32 recorded one, or the dashboard made one.
      notes.reply = [_note(1), _note(2, title: 'From the device')];
      await controller.refresh();

      expect(controller.value.notes.map((n) => n.id), containsAll([1, 2]));
      expect(await db.libraryCacheDao.notes(), hasLength(2));
    });

    test('a failed refresh keeps the cached library readable', () async {
      // The one that matters: a refresh failure must never blank the library.
      notes.reply = [_note(1, title: 'Budget review')];
      final seeded = library();
      await seeded.refresh();
      seeded.dispose();

      // A new launch, with no route to the server.
      notes.throws = const UnreachableFailure();
      final offline = library();
      addTearDown(offline.dispose);
      await offline.loadCache();

      expect(offline.value.notes.single.title, 'Budget review');
      expect(offline.value.knownTags, ['budget']);

      await offline.refresh();
      expect(
        offline.value.notes.single.title,
        'Budget review',
        reason: 'a failed refresh must not blank what was already readable',
      );
      expect(offline.value.error, isA<UnreachableFailure>());
    });

    test('a filtered answer is never treated as a census', () async {
      // `?q=budget` is not a list of everything this account owns. Reconciling
      // against one would delete every note that did not match the search box.
      notes.reply = [_note(1), _note(2)];
      final controller = library();
      addTearDown(controller.dispose);
      await controller.refresh();
      expect(await db.libraryCacheDao.notes(), hasLength(2));

      notes.reply = [_note(2)];
      controller.search('budget');
      await controller.refresh();

      expect(await db.libraryCacheDao.notes(), hasLength(2));
    });

    test('a cached to-do keeps everything the screen draws', () async {
      todos.reply = [_todo(1)];
      final controller = todoList();
      addTearDown(controller.dispose);
      await controller.load();

      final row = (await db.libraryCacheDao.todos()).single;
      final back = rowToTodo(row);
      expect(back.text, 'do the thing 1');
      expect(back.owner, 'Max');
      expect(back.noteTitle, 'Budget review');
      expect(back.noteMode, RecordingKind.meeting);
      expect(back.dueDate, DateTime(2026, 9, 5));
      expect(back.dueFromTranscript, isTrue);
      expect(back.isDone, isFalse);
    });

    test('an open-only answer does not delete the finished ones', () async {
      todos.reply = [_todo(2, done: true)];
      final done = todoList();
      done.setFilter(TodoFilter.done);
      await done.load();
      done.dispose();
      expect(await db.libraryCacheDao.todos(), hasLength(1));

      // By source is complete for the open to-dos and silent about the rest.
      todos.reply = [_todo(1), _todo(2, done: true)];
      final open = todoList();
      addTearDown(open.dispose);
      await open.load();

      final cached = await db.libraryCacheDao.todos();
      expect(cached.map((t) => t.id), containsAll([1, 2]));
    });

    test('a to-do finished elsewhere leaves the open list', () async {
      todos.reply = [_todo(1), _todo(2)];
      final first = todoList();
      await first.load();
      first.dispose();
      expect(await db.libraryCacheDao.todos(), hasLength(2));

      // Ticked in the dashboard, so it is no longer in an `open` answer.
      todos.reply = [_todo(1), _todo(2, done: true)];
      final second = todoList();
      addTearDown(second.dispose);
      await second.load();

      // Dropped rather than kept as open. The answer says row 2 is not open
      // any more and does not say what it became, so the cache must not claim
      // to know — a row left marked open would show offline as a task that
      // still needs doing. The next unfiltered refresh brings it back as done.
      final cached = await db.libraryCacheDao.todos();
      expect(cached.map((t) => t.id), [1]);
      expect(second.value.items.map((t) => t.id), [1]);
    });

    test(
      'a cache read never overwrites an answer that already arrived',
      () async {
        notes.reply = [_note(9, title: 'Fresh')];
        final controller = library();
        addTearDown(controller.dispose);
        await controller.refresh();

        // A slow cache read landing after the network answer would put the old
        // list back on screen.
        await controller.loadCache();
        expect(controller.value.notes.single.title, 'Fresh');
      },
    );
  });
  group('changing server discards what belonged to the old one', () {
    test(
      'discardOutbox returns the audio paths so they can be deleted',
      () async {
        // The rows and the files are two halves of the same recording. Clearing
        // the rows alone would leave the audio on the phone with nothing
        // pointing at it - invisible, undeletable through the app, and counted
        // against the user's storage for ever.
        final db = PsDatabase.memory();
        addTearDown(db.close);

        for (final uid in ['a', 'b']) {
          await db.localRecordingsDao.enqueue(
            LocalRecordingsCompanion.insert(
              uid: uid,
              mode: RecordingMode.quicknote,
              startedAt: DateTime.utc(2026, 9, 4),
              filePath: '/tmp/$uid.pcm',
            ),
          );
        }

        final paths = await db.discardOutbox();

        expect(paths, containsAll(['/tmp/a.pcm', '/tmp/b.pcm']));
        expect(await db.localRecordingsDao.pendingCount(), 0);
      },
    );
  });

  group('the cache belongs to the server it came from', () {
    test('clearing it leaves the outbox alone', () async {
      // Two servers both have a note 1: the cache is keyed by the *server's*
      // row ids. Pointing the phone at a different server without clearing it
      // opens the next sign-in on the previous server's notes, keeps showing
      // them offline, and then merges the two libraries instead of replacing
      // one with the other.
      //
      // The outbox is a different matter. It holds audio that exists nowhere
      // else, and throwing that away is a decision for the person who recorded
      // it, not a side effect of changing an address.
      final db = PsDatabase.memory();
      addTearDown(db.close);

      await db
          .into(db.localNotes)
          .insert(
            noteToRow(
              NoteCard(
                id: 1,
                uid: 'server-a-note',
                title: 'From server A',
                category: '',
                tags: const [],
                mode: RecordingKind.quicknote,
                date: DateTime.utc(2026, 9, 4),
                durationSeconds: 10,
                unread: false,
                openTodoCount: 0,
                snippet: '',
                enrichStatus: 'ok',
              ),
              syncedAt: DateTime.utc(2026, 9, 4),
            ),
          );
      await db.localRecordingsDao.enqueue(
        LocalRecordingsCompanion.insert(
          uid: 'unsent',
          mode: RecordingMode.quicknote,
          startedAt: DateTime.utc(2026, 9, 4),
          filePath: '/tmp/unsent.pcm',
        ),
      );

      await db.clearLibraryCache();

      expect(await db.select(db.localNotes).get(), isEmpty);
      expect(
        await db.localRecordingsDao.pendingCount(),
        1,
        reason: 'unsent audio is not a cache entry',
      );
    });
  });
}
