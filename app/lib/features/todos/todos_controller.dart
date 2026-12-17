import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../api/failures.dart';
import '../../api/notes_api.dart';
import '../../api/todos_api.dart';
import '../../db/daos/library_cache_dao.dart';
import '../../sync/library_cache.dart';

/// Category filter value for to-dos that have no category.
const int unassignedCategoryId = -1;

/// One By-source section: a note, or the standalone `Manually added tasks` bucket.
class TodoSourceGroup {
  const TodoSourceGroup({
    required this.noteId,
    required this.title,
    required this.items,
  });

  final int? noteId;
  final String title;
  final List<TodoItem> items;
}

/// What the to-do list is showing.
class TodosState {
  const TodosState({
    this.items = const [],
    this.categories = const [],
    this.filter = TodoFilter.bySource,
    this.selectedCategoryId,
    this.loading = false,
    this.error,
    this.loaded = false,
  });

  final List<TodoItem> items;
  final List<TodoCategory> categories;
  final TodoFilter filter;

  /// `null` is every category. [unassignedCategoryId] is to-dos with none.
  final int? selectedCategoryId;
  final bool loading;
  final Object? error;

  /// Whether an answer has ever arrived. Separates "no to-dos" from "we have
  /// not asked yet", so the empty state does not flash during the first load.
  final bool loaded;

  /// [items] narrowed by [selectedCategoryId]. The status filter is already
  /// applied in [items], because that is what the server was asked for.
  List<TodoItem> get visible {
    final selected = selectedCategoryId;
    if (selected == null) return items;
    bool matches(TodoItem item) {
      // A create that has not reached the server yet must stay on screen,
      // whichever category chip is selected.
      if (item.id < 0) return true;
      if (selected == unassignedCategoryId) return item.categories.isEmpty;
      return item.categories.any((category) => category.id == selected);
    }

    return [
      for (final item in items)
        if (matches(item)) item,
    ];
  }

  List<TodoItem> overdue({DateTime? today}) => [
    for (final t in visible)
      if (t.isOverdue(today: today)) t,
  ];

  List<TodoItem> rest({DateTime? today}) => [
    for (final t in visible)
      if (!t.isOverdue(today: today)) t,
  ];

  /// [visible] grouped by `noteId ?? 0`, first-seen order, rows in server order.
  ///
  /// A null note id shares the `0` bucket and is titled `Manually added tasks`.
  /// A note group uses the first row's title, or `Untitled` when that is blank.
  List<TodoSourceGroup> get bySourceGroups {
    final buckets = <int, List<TodoItem>>{};
    final order = <int>[];
    final titles = <int, String>{};
    final noteIds = <int, int?>{};
    for (final item in visible) {
      final key = item.noteId ?? 0;
      final bucket = buckets[key];
      if (bucket == null) {
        buckets[key] = [item];
        order.add(key);
        noteIds[key] = item.noteId;
        titles[key] = item.noteId == null
            ? 'Manually added tasks'
            : (item.noteTitle.isNotEmpty ? item.noteTitle : 'Untitled');
      } else {
        bucket.add(item);
      }
    }
    return [
      for (final key in order)
        TodoSourceGroup(
          noteId: noteIds[key],
          title: titles[key]!,
          items: buckets[key]!,
        ),
    ];
  }

  static const _keepCategory = Object();

  TodosState copyWith({
    List<TodoItem>? items,
    List<TodoCategory>? categories,
    TodoFilter? filter,
    Object? selectedCategoryId = _keepCategory,
    bool? loading,
    Object? error,
    bool clearError = false,
    bool? loaded,
  }) {
    return TodosState(
      items: items ?? this.items,
      categories: categories ?? this.categories,
      filter: filter ?? this.filter,
      selectedCategoryId: identical(selectedCategoryId, _keepCategory)
          ? this.selectedCategoryId
          : selectedCategoryId as int?,
      loading: loading ?? this.loading,
      error: clearError ? null : (error ?? this.error),
      loaded: loaded ?? this.loaded,
    );
  }
}

/// A delete waiting out the undo window. No request has been sent yet.
class PendingTodoDelete {
  const PendingTodoDelete({required this.todo, required this.index});

  final TodoItem todo;
  final int index;
}

/// The server refused a delete. The screen says "Could not delete to-do".
class TodoDeleteFailure implements Exception {
  const TodoDeleteFailure(this.cause);

  final Object cause;

  @override
  String toString() => 'Could not delete to-do';
}

/// The server refused a create. The screen says "Could not add to-do".
class TodoCreateFailure implements Exception {
  const TodoCreateFailure(this.cause);

  final Object cause;

  @override
  String toString() => 'Could not add to-do';
}

/// Drives the to-do list (MA-15).
///
/// Writes are optimistic: ticking a box repaints immediately and the request
/// follows. A checkbox that waits for a round trip on a home server over a
/// phone connection feels broken, and the cost of being wrong is one row
/// reverting — which is exactly what happens on failure.
class TodosController extends ValueNotifier<TodosState> {
  TodosController({required this.api, this.cache, DateTime Function()? now})
    : _now = now ?? DateTime.now,
      super(const TodosState());

  final TodosApi api;

  /// The offline copy (MA-20). Optional so a test about ticking boxes does not
  /// need a database.
  final LibraryCacheDao? cache;

  final DateTime Function() _now;

  /// Told after any write that the server accepted, so the library can pick up
  /// what the server did in response — a ticked to-do changes the open count
  /// on the note it came from, and that badge is drawn on a different screen.
  void Function()? onMutated;

  bool _disposed = false;
  int _generation = 0;
  int _nextTempId = -1;

  /// Negative ids for creates that have not been confirmed. [load] keeps these
  /// rows when a refresh lands before the server answers.
  final Set<int> _creatingIds = <int>{};

  bool isPendingCreate(int id) => _creatingIds.contains(id);

  /// Staged (undo still possible), in-flight, and recently confirmed deletes.
  /// [load] hides all three for its generation so a refresh cannot paint a row
  /// the user removed, without aborting an overlapping filter switch or refresh.
  final Set<int> _pendingDeleteIds = <int>{};
  final Set<int> _deletingIds = <int>{};
  final Map<int, int> _confirmedDeleteGen = <int, int>{};
  final Map<int, PendingTodoDelete> _pending = <int, PendingTodoDelete>{};

  Future<void> load() async {
    final generation = ++_generation;
    value = value.copyWith(loading: true, clearError: true);
    // The cache first, so a list opened with no route to the server shows what
    // it had rather than nothing. It is skipped once anything has loaded, so
    // a later refresh cannot paint a stale copy over a fresh one.
    await loadCache();
    if (_disposed || generation != _generation) return;
    try {
      final items = await api.list(filter: value.filter);
      List<TodoCategory>? categories;
      try {
        categories = await api.listCategories();
      } catch (_) {
        // The to-dos still paint. The filter row keeps whatever it had.
      }
      if (_disposed || generation != _generation) return;
      final categoryList = categories ?? value.categories;
      final selected = _liveCategory(value.selectedCategoryId, categoryList);
      value = value.copyWith(
        items: _keepPending(_withoutDelete(items, generation: generation)),
        categories: categoryList,
        selectedCategoryId: selected,
        loading: false,
        loaded: true,
      );
      // The screen's own request doubles as the reconcile. An `open` answer is
      // complete for the open to-dos and silent about the rest, so that is
      // exactly how much of the cache it is allowed to replace. Category
      // filtering happens on screen, so this write is the whole status set
      // and does not drop to-dos that belong to another category.
      unawaited(
        _writeCache(
          _forCache(items, generation: generation),
          filter: value.filter,
        ),
      );
      _confirmedDeleteGen.removeWhere((_, gen) => gen <= generation);
      if (categories != null) unawaited(_writeCategories(categories));
    } catch (e) {
      if (_disposed || generation != _generation) return;
      // The rows already on screen stay. A dropped connection is a stale list,
      // not an empty one.
      value = value.copyWith(loading: false, error: e, loaded: true);
    }
  }

  /// Fill the list from the offline copy, without touching the network.
  Future<void> loadCache() async {
    final store = cache;
    if (store == null || value.loaded) return;
    try {
      final rows = await store.todos();
      final categoryRows = await store.categories();
      if (_disposed || value.loaded) return;
      if (rows.isEmpty && categoryRows.isEmpty) return;
      final categories = [for (final row in categoryRows) categoryFromRow(row)];
      final items = [
        for (final row in rows) rowToTodo(row, categories: categories),
      ];
      value = value.copyWith(
        items: [
          for (final item in items)
            if (value.filter.isDoneList == item.isDone) item,
        ],
        categories: categories,
        selectedCategoryId: _liveCategory(value.selectedCategoryId, categories),
      );
    } catch (_) {
      // Nothing to do about it, and the network answer is still coming.
    }
  }

  Future<void> _writeCache(
    List<TodoItem> items, {
    required TodoFilter filter,
  }) async {
    final store = cache;
    if (store == null) return;
    try {
      final syncedAt = _now();
      await store.replaceTodos(
        [for (final item in items) todoToRow(item, syncedAt: syncedAt)],
        withinStatus: filter.isDoneList
            ? TodoStatus.done.name
            : TodoStatus.open.name,
      );
    } catch (_) {
      // Costs the next offline launch and nothing the user can act on now.
    }
  }

  Future<void> _writeCategories(List<TodoCategory> categories) async {
    final store = cache;
    if (store == null) return;
    try {
      final syncedAt = _now();
      await store.replaceCategories([
        for (final category in categories)
          categoryToRow(category, syncedAt: syncedAt),
      ]);
    } catch (_) {}
  }

  /// A selected category that no longer exists goes back to All.
  int? _liveCategory(int? selected, List<TodoCategory> categories) {
    if (selected == null || selected == unassignedCategoryId) return selected;
    for (final category in categories) {
      if (category.id == selected) return selected;
    }
    return null;
  }

  void setFilter(TodoFilter filter) {
    if (filter == value.filter) return;
    // The undo window ends when the list changes underneath it. The previous
    // row must actually delete, not sit pending against a new answer.
    unawaited(flushPendingDeletes());
    value = value.copyWith(filter: filter);
    unawaited(load());
  }

  void setCategory(int? categoryId) {
    if (categoryId == value.selectedCategoryId) return;
    value = value.copyWith(selectedCategoryId: categoryId);
  }

  /// Creates a standalone to-do. Blank text is refused and returns null
  /// without a request. The row is inserted immediately with a negative id
  /// and replaced when the server answers. A failure removes that row and
  /// sets [TodoCreateFailure]. Creating from Done switches to By due date
  /// immediately, because the new row is open.
  Future<TodoItem?> addTodo({
    required String text,
    DateTime? dueDate,
    List<int>? categoryIds,
  }) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return null;
    final tempId = _nextTempId--;
    final temp = TodoItem(
      id: tempId,
      text: trimmed,
      owner: '',
      status: TodoStatus.open,
      dueDate: dueDate,
      dueFromTranscript: false,
      noteId: null,
      noteTitle: '',
      noteMode: RecordingKind.quicknote,
      categories: _categoriesFor(categoryIds),
    );
    _creatingIds.add(tempId);
    final switched = value.filter.isDoneList;
    _invalidateInFlight();
    if (switched) {
      value = value.copyWith(
        filter: TodoFilter.byDue,
        items: [temp],
        loaded: true,
        loading: false,
        clearError: true,
      );
    } else {
      value = value.copyWith(
        items: [...value.items, temp],
        loaded: true,
        loading: false,
        clearError: true,
      );
    }
    try {
      final created = await api.create(
        text: trimmed,
        dueDate: dueDate,
        categoryIds: categoryIds,
      );
      if (_disposed) return created;
      _creatingIds.remove(tempId);
      _invalidateInFlight();
      _swap(tempId, created);
      if (switched) {
        await _mergeCreatedIntoOpenCache(created);
        await load();
        if (!_disposed && !value.items.any((item) => item.id == created.id)) {
          value = value.copyWith(
            items: [created, ...value.items],
            loaded: true,
          );
        }
      } else {
        unawaited(
          _writeCache(_withoutPending(value.items), filter: value.filter),
        );
      }
      if (!_disposed) onMutated?.call();
      return created;
    } on Exception catch (error) {
      _creatingIds.remove(tempId);
      if (_disposed) return null;
      _invalidateInFlight();
      _remove(tempId);
      if (switched) await load();
      if (!_disposed) {
        value = value.copyWith(error: TodoCreateFailure(error));
      }
      return null;
    }
  }

  List<TodoCategory> _categoriesFor(List<int>? ids) {
    if (ids == null || ids.isEmpty) return const [];
    return [
      for (final id in ids)
        for (final category in value.categories)
          if (category.id == id) category,
    ];
  }

  void _swap(int id, TodoItem next) {
    if (_disposed) return;
    value = value.copyWith(
      items: [
        for (final item in value.items)
          if (item.id == id) next else item,
      ],
    );
  }

  /// Puts [created] into the open slice without dropping the other open rows
  /// the Done tab does not have in memory.
  Future<void> _mergeCreatedIntoOpenCache(TodoItem created) async {
    final store = cache;
    if (store == null) return;
    try {
      final rows = await store.todos();
      final kept = [
        for (final row in rows)
          if (row.status == TodoStatus.open.name && row.id != created.id)
            rowToTodo(row, categories: value.categories),
      ];
      await _writeCache([created, ...kept], filter: TodoFilter.byDue);
    } catch (_) {}
  }

  /// Tags a to-do. The row updates before the request returns, and goes back
  /// if the request fails. Returns whether the server accepted it.
  Future<bool> setCategories(TodoItem todo, List<int> ids) async {
    if (_creatingIds.contains(todo.id)) return false;
    final before = todo;
    final next = [
      for (final id in ids)
        for (final category in value.categories)
          if (category.id == id) category,
    ];
    _replace(todo.copyWith(categories: next));
    try {
      final saved = await api.setCategories(todo, ids);
      if (_disposed) return true;
      _replace(saved);
      onMutated?.call();
      return true;
    } catch (_) {
      if (_disposed) return false;
      _replace(before);
      return false;
    }
  }

  /// Ticks or un-ticks a to-do. Returns the row as it was, for UNDO.
  Future<TodoItem?> setDone(TodoItem todo, {required bool done}) async {
    if (_creatingIds.contains(todo.id)) return null;
    final before = todo;
    _replace(todo.copyWith(status: done ? TodoStatus.done : TodoStatus.open));
    try {
      final saved = await api.setDone(todo, done: done);
      if (_disposed) return before;
      _replace(saved);
      onMutated?.call();
      return before;
    } catch (e) {
      if (_disposed) return null;
      // Put it back. A tick that silently did not save is a task the user
      // believes is handled.
      _replace(before);
      value = value.copyWith(error: e);
      return null;
    }
  }

  /// Puts [before] back, both on screen and on the server.
  Future<void> undo(TodoItem before) async {
    final current = _find(before.id);
    if (current == null) return;
    _replace(before);
    try {
      await api.setDone(current, done: before.isDone);
      onMutated?.call();
    } catch (e) {
      if (_disposed) return;
      _replace(current);
      value = value.copyWith(error: e);
    }
  }

  Future<void> setDueDate(TodoItem todo, DateTime? due) async {
    if (_creatingIds.contains(todo.id)) return;
    final before = todo;
    _replace(todo.copyWith(dueDate: due));
    try {
      _replace(await api.setDueDate(todo, due));
      onMutated?.call();
    } catch (e) {
      if (_disposed) return;
      _replace(before);
      value = value.copyWith(error: e);
    }
  }

  /// Renames a to-do. A blank label is refused here as well as by the server:
  /// a row with no text is one nobody can act on or find again.
  Future<void> setText(TodoItem todo, String text) async {
    if (_creatingIds.contains(todo.id)) return;
    final trimmed = text.trim();
    if (trimmed.isEmpty || trimmed == todo.text) return;
    final before = todo;
    _replace(todo.copyWith(text: trimmed));
    try {
      _replace(await api.setText(todo, trimmed));
      onMutated?.call();
    } catch (e) {
      if (_disposed) return;
      _replace(before);
      value = value.copyWith(error: e);
    }
  }

  TodoItem? _find(int id) {
    for (final t in value.items) {
      if (t.id == id) return t;
    }
    return null;
  }

  /// Swaps one row in place.
  ///
  /// The list is not re-sorted and nothing is filtered out: a to-do that
  /// disappears the instant it is ticked takes the UNDO with it, and the user
  /// loses sight of what they just did.
  void _replace(TodoItem next) {
    value = value.copyWith(
      items: [
        for (final t in value.items)
          if (t.id == next.id) next else t,
      ],
    );
  }

  /// Removes [todo] immediately and tells the server. Returns whether the
  /// server confirmed it (including a 404, which means it was already gone).
  Future<bool> deleteTodo(TodoItem todo) async {
    if (_disposed ||
        _deletingIds.contains(todo.id) ||
        _creatingIds.contains(todo.id)) {
      return false;
    }
    final staged = _pending[todo.id];
    if (staged != null) return commitDelete(staged);
    final index = _indexOf(todo.id);
    _deletingIds.add(todo.id);
    _invalidateInFlight();
    _remove(todo.id);
    return _finishDelete(todo, index);
  }

  /// Hides [todo] and waits. Sends nothing until [commitDelete].
  PendingTodoDelete stageDelete(TodoItem todo) {
    if (_disposed || _creatingIds.contains(todo.id)) {
      return PendingTodoDelete(todo: todo, index: 0);
    }
    final earlier = [
      for (final pending in _pending.values)
        if (pending.todo.id != todo.id) pending,
    ];
    for (final pending in earlier) {
      unawaited(commitDelete(pending));
    }
    final existing = _pending[todo.id];
    if (existing != null) return existing;
    final index = _indexOf(todo.id);
    _pendingDeleteIds.add(todo.id);
    _invalidateInFlight();
    _remove(todo.id);
    final pending = PendingTodoDelete(todo: todo, index: index);
    _pending[todo.id] = pending;
    return pending;
  }

  /// Puts a staged row back. No request was sent, so none is cancelled.
  void undoDelete(PendingTodoDelete pending) {
    if (_disposed) return;
    if (!_pendingDeleteIds.remove(pending.todo.id)) return;
    _pending.remove(pending.todo.id);
    _restore(pending.todo, pending.index);
  }

  /// Sends the staged delete. A second call, or a call after [undoDelete],
  /// does nothing.
  Future<bool> commitDelete(PendingTodoDelete pending) {
    if (!_pendingDeleteIds.remove(pending.todo.id)) {
      return Future<bool>.value(false);
    }
    _pending.remove(pending.todo.id);
    _deletingIds.add(pending.todo.id);
    if (!_disposed) _invalidateInFlight();
    return _finishDelete(pending.todo, pending.index);
  }

  /// Commits every staged delete. Used when another delete starts, the filter
  /// changes, or the screen or this controller is going away.
  Future<void> flushPendingDeletes() async {
    final pending = [..._pending.values];
    if (pending.isEmpty) return;
    await Future.wait([for (final item in pending) commitDelete(item)]);
  }

  Future<bool> _finishDelete(TodoItem todo, int index) async {
    try {
      await api.delete(todo.id);
      return await _confirmed(todo.id);
    } on ServerFailure catch (e) {
      if (e.status == 404) return await _confirmed(todo.id);
      _failed(todo, index, e);
      return false;
    } catch (e) {
      _failed(todo, index, e);
      return false;
    }
  }

  Future<bool> _confirmed(int id) async {
    _deletingIds.remove(id);
    if (_disposed) return true;
    _confirmedDeleteGen[id] = _generation;
    await _deleteFromCache(id);
    if (_disposed) return true;
    onMutated?.call();
    return true;
  }

  void _failed(TodoItem todo, int index, Object error) {
    _deletingIds.remove(todo.id);
    if (_disposed) return;
    _restore(todo, index);
    value = value.copyWith(error: TodoDeleteFailure(error));
  }

  Future<void> _deleteFromCache(int id) async {
    if (_disposed) return;
    final store = cache;
    if (store == null) return;
    try {
      await store.deleteTodo(id);
    } catch (_) {
      // The server already agreed. A cache miss only lasts until the next load.
    }
  }

  void _invalidateInFlight() {
    // A list request that started before this change must not paint a removed
    // or not-yet-confirmed row when it lands. Clearing `loading` here matters
    // because that request will notice the generation and return without
    // finishing the spinner.
    _generation++;
    if (_disposed || !value.loading) return;
    value = value.copyWith(loading: false);
  }

  bool _isHiddenForLoad(int id, int generation) {
    if (_pendingDeleteIds.contains(id) || _deletingIds.contains(id)) {
      return true;
    }
    final confirmedGen = _confirmedDeleteGen[id];
    return confirmedGen != null && confirmedGen >= generation;
  }

  List<TodoItem> _withoutDelete(
    List<TodoItem> items, {
    required int generation,
  }) {
    if (_pendingDeleteIds.isEmpty &&
        _deletingIds.isEmpty &&
        _confirmedDeleteGen.isEmpty) {
      return items;
    }
    return [
      for (final item in items)
        if (!_isHiddenForLoad(item.id, generation)) item,
    ];
  }

  /// Server rows plus any create that is still waiting. A refresh that lands
  /// before [api.create] returns must not wipe the row the user just saw.
  List<TodoItem> _keepPending(List<TodoItem> items) {
    if (_creatingIds.isEmpty) return items;
    final pending = [
      for (final item in value.items)
        if (_creatingIds.contains(item.id)) item,
    ];
    if (pending.isEmpty) return items;
    return [
      ...items,
      for (final item in pending)
        if (!items.any((row) => row.id == item.id)) item,
    ];
  }

  List<TodoItem> _withoutPending(List<TodoItem> items) => [
    for (final item in items)
      if (!_creatingIds.contains(item.id)) item,
  ];

  /// Server rows that are mid-delete or confirmed during this load stay out of
  /// the cache write. A staged row is put back: [LibraryCacheDao.replaceTodos]
  /// deletes any id this list omits, and UNDO does not write the cache.
  List<TodoItem> _forCache(
    List<TodoItem> serverItems, {
    required int generation,
  }) {
    final kept = [
      for (final item in serverItems)
        if (!_isHiddenForLoad(item.id, generation)) item,
    ];
    if (_pending.isEmpty) return kept;
    return [
      ...kept,
      for (final pending in _pending.values)
        if (!kept.any((item) => item.id == pending.todo.id)) pending.todo,
    ];
  }

  int _indexOf(int id) {
    final index = value.items.indexWhere((item) => item.id == id);
    return index < 0 ? 0 : index;
  }

  void _remove(int id) {
    if (_disposed) return;
    value = value.copyWith(
      items: [
        for (final item in value.items)
          if (item.id != id) item,
      ],
      loading: false,
    );
  }

  void _restore(TodoItem todo, int index) {
    if (_disposed) return;
    // bySource and byDue are the open list. A finished row does not belong
    // there, and an open row does not belong on Done.
    if (value.filter.isDoneList != todo.isDone) return;
    if (value.items.any((item) => item.id == todo.id)) return;
    final items = [...value.items];
    items.insert(index.clamp(0, items.length), todo);
    value = value.copyWith(items: items);
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(flushPendingDeletes());
    super.dispose();
  }
}
