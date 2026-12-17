import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketscribe/api/failures.dart';
import 'package:pocketscribe/api/notes_api.dart';
import 'package:pocketscribe/api/todos_api.dart';
import 'package:pocketscribe/db/database.dart';
import 'package:pocketscribe/features/todos/todos_controller.dart';

class _Api implements TodosApi {
  _Api(this.items);

  List<TodoItem> items;
  final List<int> deleted = [];
  final List<TodoFilter> filters = [];
  Completer<void>? listHold;
  Completer<void>? deleteHold;
  Object? deleteError;

  @override
  Future<List<TodoItem>> list({TodoFilter filter = TodoFilter.bySource}) async {
    filters.add(filter);
    final snapshot = [...items];
    final hold = listHold;
    if (hold != null) await hold.future;
    return [
      for (final item in snapshot)
        if (filter.isDoneList == item.isDone) item,
    ];
  }

  final List<Map<String, Object?>> creates = [];
  Completer<void>? createHold;
  Object? createError;
  List<TodoCategory> createdCategories = const [];

  @override
  Future<TodoItem> create({
    required String text,
    DateTime? dueDate,
    List<int>? categoryIds,
  }) async {
    creates.add({'text': text, 'due': dueDate, 'categories': categoryIds});
    final hold = createHold;
    if (hold != null) await hold.future;
    if (createError != null) throw createError!;
    final created = TodoItem(
      id: 50 + creates.length,
      text: text,
      owner: '',
      status: TodoStatus.open,
      dueDate: dueDate,
      dueFromTranscript: false,
      noteId: null,
      noteTitle: '',
      noteMode: RecordingKind.quicknote,
      categories: createdCategories,
    );
    items = [...items, created];
    return created;
  }

  @override
  Future<void> delete(int todoId) async {
    deleted.add(todoId);
    final hold = deleteHold;
    if (hold != null) await hold.future;
    if (deleteError != null) throw deleteError!;
    items = [
      for (final item in items)
        if (item.id != todoId) item,
    ];
  }

  @override
  Future<List<TodoCategory>> listCategories() async => const [];

  @override
  Future<TodoItem> setDone(TodoItem todo, {required bool done}) async => todo;

  @override
  Future<TodoItem> setDueDate(TodoItem todo, DateTime? due) async => todo;

  @override
  Future<TodoItem> setText(TodoItem todo, String text) async => todo;

  @override
  Future<TodoItem> setCategories(TodoItem todo, List<int> categoryIds) async =>
      todo;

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
}

TodoItem _todo(int id) {
  return TodoItem(
    id: id,
    text: 'Task $id',
    owner: '',
    status: TodoStatus.open,
    dueDate: null,
    dueFromTranscript: false,
    noteId: null,
    noteTitle: '',
    noteMode: RecordingKind.quicknote,
  );
}

Future<void> _cacheWritten() {
  return Future<void>.delayed(const Duration(milliseconds: 30));
}

void main() {
  test('BL-016-T03 deleteTodo removes the row immediately, deletes the cache only after confirmation, calls onMutated, and ignores a stale load', () async {
    final db = PsDatabase.memory();
    addTearDown(db.close);
    final api = _Api([_todo(1), _todo(2)]);
    final controller = TodosController(
      api: api,
      cache: db.libraryCacheDao,
      now: () => DateTime.utc(2026, 9, 4),
    );
    var mutations = 0;
    controller.onMutated = () => mutations++;
    addTearDown(controller.dispose);

    await controller.load();
    await _cacheWritten();
    expect(controller.value.items.map((item) => item.id), [1, 2]);
    expect((await db.libraryCacheDao.todos()).map((row) => row.id), [1, 2]);

    api.deleteHold = Completer<void>();
    final pending = controller.deleteTodo(_todo(1));
    expect(controller.value.items.map((item) => item.id), [2]);
    expect(api.deleted, [1]);
    expect(mutations, 0);
    expect((await db.libraryCacheDao.todos()).map((row) => row.id), [1, 2]);

    api.deleteHold!.complete();
    expect(await pending, isTrue);
    await _cacheWritten();
    expect(mutations, 1);
    expect(controller.value.items.map((item) => item.id), [2]);
    expect((await db.libraryCacheDao.todos()).map((row) => row.id), [2]);

    // A load that started before the delete, and one that starts while the
    // DELETE is still in flight, both have to leave the row hidden.
    final race = _Api([_todo(1), _todo(2)]);
    final racing = TodosController(api: race);
    addTearDown(racing.dispose);
    await racing.load();
    race.listHold = Completer<void>();
    final started = race.filters.length;
    final stale = racing.load();
    for (var i = 0; i < 50 && race.filters.length == started; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    expect(race.filters.length, greaterThan(started));
    expect(await racing.deleteTodo(_todo(1)), isTrue);
    race.listHold!.complete();
    await stale;
    expect(racing.value.items.map((item) => item.id), [2]);

    race.listHold = null;
    race.items = [_todo(1), _todo(2)];
    race.deleteHold = Completer<void>();
    final held = racing.deleteTodo(_todo(1));
    await racing.load();
    expect(racing.value.items.map((item) => item.id), [2]);
    race.deleteHold!.complete();
    await held;
  });

  test('BL-016-T04 a 404 is treated as already deleted, with no restore and no error', () async {
    final db = PsDatabase.memory();
    addTearDown(db.close);
    final api = _Api([_todo(1), _todo(2)])
      ..deleteError = const ServerFailure.withStatus(404, 'Not found');
    final controller = TodosController(
      api: api,
      cache: db.libraryCacheDao,
      now: () => DateTime.utc(2026, 9, 4),
    );
    addTearDown(controller.dispose);
    await controller.load();
    await _cacheWritten();

    expect(await controller.deleteTodo(_todo(1)), isTrue);

    expect(controller.value.items.map((item) => item.id), [2]);
    expect(controller.value.error, isNull);
    await _cacheWritten();
    expect((await db.libraryCacheDao.todos()).map((row) => row.id), [2]);
  });

  test('BL-016-T05 a 500 or a network failure restores the row, leaves the cache, and surfaces an error', () async {
    Future<void> fail(Object error, int id) async {
      final db = PsDatabase.memory();
      addTearDown(db.close);
      final api = _Api([_todo(1), _todo(2), _todo(3)])..deleteError = error;
      final controller = TodosController(
        api: api,
        cache: db.libraryCacheDao,
        now: () => DateTime.utc(2026, 9, 4),
      );
      addTearDown(controller.dispose);
      await controller.load();
      await _cacheWritten();

      expect(await controller.deleteTodo(_todo(id)), isFalse);

      expect(controller.value.items.map((item) => item.id), [1, 2, 3]);
      expect(controller.value.error, isA<TodoDeleteFailure>());
      expect(controller.value.error.toString(), 'Could not delete to-do');
      expect((await db.libraryCacheDao.todos()).map((row) => row.id), [
        1,
        2,
        3,
      ]);
    }

    await fail(const ServerFailure.withStatus(500, 'nope'), 2);
    await fail(const NetworkFailure(), 2);
  });

  test('BL-016-T09 stageDelete then undoDelete restores the row and sends no DELETE', () async {
    final api = _Api([_todo(1), _todo(2)]);
    final controller = TodosController(api: api);
    addTearDown(controller.dispose);
    await controller.load();

    final pending = controller.stageDelete(controller.value.items.first);
    expect(controller.value.items.map((item) => item.id), [2]);
    expect(api.deleted, isEmpty);

    controller.undoDelete(pending);

    expect(controller.value.items.map((item) => item.id), [1, 2]);
    expect(controller.value.items.first.text, 'Task 1');
    expect(api.deleted, isEmpty);
  });

  test('BL-016-T09 stageDelete then setFilter flushes DELETE and hides that id in the next load', () async {
    final api = _Api([_todo(1), _todo(2)]);
    final controller = TodosController(api: api);
    addTearDown(controller.dispose);
    await controller.load();
    api.deleteHold = Completer<void>();

    controller.stageDelete(_todo(1));
    controller.setFilter(TodoFilter.byDue);
    await _cacheWritten();

    expect(api.deleted, [1]);
    expect(api.filters, contains(TodoFilter.byDue));
    expect(
      controller.value.items.any((item) => item.id == 1),
      isFalse,
      reason: 'the server still has the row, and the load must hide it',
    );

    api.deleteHold!.complete();
    await _cacheWritten();
  });

  test('BL-016-T09 setFilter load still completes when flushed DELETE confirms before list returns', () async {
    final doneTask = _todo(3).copyWith(status: TodoStatus.done);
    final api = _Api([_todo(1), _todo(2), doneTask]);
    final controller = TodosController(api: api);
    addTearDown(controller.dispose);
    await controller.load();
    expect(controller.value.items.map((item) => item.id), [1, 2]);

    // Hold the Done list request while the flushed DELETE completes immediately.
    api.listHold = Completer<void>();
    controller.stageDelete(_todo(1));
    controller.setFilter(TodoFilter.done);
    await _cacheWritten();
    expect(api.deleted, [1]);

    api.listHold!.complete();
    await _cacheWritten();

    expect(controller.value.loading, isFalse);
    expect(controller.value.items.map((item) => item.id), [3]);
  });

  test('BL-016-T09 failed flushed DELETE after switching to Done does not inject an open row into Done', () async {
    final doneTask = _todo(3).copyWith(status: TodoStatus.done);
    final api = _Api([_todo(1), _todo(2), doneTask])
      ..deleteError = const NetworkFailure();
    final controller = TodosController(api: api);
    addTearDown(controller.dispose);
    await controller.load();

    api.deleteHold = Completer<void>();
    controller.stageDelete(_todo(1));
    controller.setFilter(TodoFilter.done);
    await _cacheWritten();
    expect(controller.value.items.map((item) => item.id), [3]);

    api.deleteHold!.complete();
    await _cacheWritten();

    expect(controller.value.items.map((item) => item.id), [3]);
    expect(controller.value.error, isA<TodoDeleteFailure>());
  });

  test('BL-016-T09 stageDelete then dispose flushes DELETE and swallows a post-dispose 401 or network failure without writing the cache', () async {
    Future<void> gone(Object error) async {
      final db = PsDatabase.memory();
      addTearDown(db.close);
      final api = _Api([_todo(1), _todo(2)])..deleteError = error;
      final controller = TodosController(
        api: api,
        cache: db.libraryCacheDao,
        now: () => DateTime.utc(2026, 9, 4),
      );
      await controller.load();
      await _cacheWritten();
      expect(await db.libraryCacheDao.todos(), hasLength(2));

      api.deleteHold = Completer<void>();
      controller.stageDelete(_todo(1));
      expect(api.deleted, isEmpty);
      controller.dispose();
      expect(api.deleted, [1]);

      api.deleteHold!.complete();
      await _cacheWritten();

      expect((await db.libraryCacheDao.todos()).map((row) => row.id), [1, 2]);
    }

    await gone(const UnauthorizedFailure('Session revoked'));
    await gone(const NetworkFailure());
  });

  test(
    'BL-017-T05 addTodo refuses blank text and appends a created open to-do',
    () async {
      final api = _Api([_todo(1)]);
      final controller = TodosController(api: api);
      addTearDown(controller.dispose);
      await controller.load();

      expect(await controller.addTodo(text: '   '), isNull);
      expect(api.creates, isEmpty);

      final due = DateTime(2026, 10, 2);
      final created = await controller.addTodo(
        text: '  Buy stamps  ',
        dueDate: due,
        categoryIds: const [3],
      );

      expect(created?.text, 'Buy stamps');
      expect(api.creates.single, {
        'text': 'Buy stamps',
        'due': due,
        'categories': [3],
      });
      expect(controller.value.items.map((item) => item.id), [1, created!.id]);
      expect(controller.value.filter, TodoFilter.bySource);
    },
  );

  test('BL-017-T05 creating from Done switches to By due date', () async {
    final api = _Api([_todo(1).copyWith(status: TodoStatus.done)]);
    final controller = TodosController(api: api);
    addTearDown(controller.dispose);
    controller.value = controller.value.copyWith(filter: TodoFilter.done);
    await controller.load();
    expect(controller.value.items, hasLength(1));

    final created = await controller.addTodo(text: 'New open task');

    expect(controller.value.filter, TodoFilter.byDue);
    expect(controller.value.items.map((item) => item.id), [created!.id]);
    expect(controller.value.items.single.isDone, isFalse);
  });

  test('BL-019-T02 addTodo inserts optimistically, reconciles the server id and auto-tags, and rolls back with TodoCreateFailure', () async {
    final db = PsDatabase.memory();
    addTearDown(db.close);
    final api = _Api([_todo(1)])
      ..createHold = Completer<void>()
      ..createdCategories = const [
        TodoCategory(id: 9, name: 'Work', colorKey: 'terracotta'),
      ];
    final controller = TodosController(
      api: api,
      cache: db.libraryCacheDao,
      now: () => DateTime.utc(2026, 9, 4),
    );
    var mutations = 0;
    controller.onMutated = () => mutations++;
    addTearDown(controller.dispose);
    await controller.load();
    await _cacheWritten();

    final pending = controller.addTodo(text: '  Buy milk  ');
    final temp = controller.value.items.last;
    expect(temp.text, 'Buy milk');
    expect(temp.id, lessThan(0));
    expect(controller.isPendingCreate(temp.id), isTrue);
    expect(api.creates, hasLength(1));
    expect(mutations, 0);

    api.listHold = Completer<void>();
    final refresh = controller.load();
    api.listHold!.complete();
    await refresh;
    await _cacheWritten();
    expect(controller.value.items.map((item) => item.id), contains(temp.id));
    expect(controller.isPendingCreate(temp.id), isTrue);

    api.createHold!.complete();
    final created = await pending;
    await _cacheWritten();

    expect(created?.id, greaterThan(0));
    expect(created?.categories.single.name, 'Work');
    expect(controller.value.items.map((item) => item.id), [1, created!.id]);
    expect(controller.isPendingCreate(created.id), isFalse);
    expect(controller.isPendingCreate(temp.id), isFalse);
    expect(mutations, 1);
    expect(
      (await db.libraryCacheDao.todos()).map((row) => row.id),
      contains(created.id),
    );
    expect(
      (await db.libraryCacheDao.todos()).map((row) => row.id),
      isNot(contains(temp.id)),
    );

    final failing = _Api([_todo(1)])
      ..createHold = Completer<void>()
      ..createError = const NetworkFailure();
    final failController = TodosController(api: failing);
    var failMutations = 0;
    failController.onMutated = () => failMutations++;
    addTearDown(failController.dispose);
    await failController.load();

    final failed = failController.addTodo(text: 'Nope');
    expect(failController.value.items.map((item) => item.text), [
      'Task 1',
      'Nope',
    ]);
    failing.createHold!.complete();
    expect(await failed, isNull);
    expect(failController.value.items.map((item) => item.text), ['Task 1']);
    expect(failController.value.error, isA<TodoCreateFailure>());
    expect(failMutations, 0);
  });
}
