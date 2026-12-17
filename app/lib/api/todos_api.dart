import 'dio_client.dart';
import 'notes_api.dart';

/// Which to-do list the screen is asking for.
///
/// `bySource` and `byDue` are the open list (`status=open`) grouped two ways.
/// `done` is the finished list, grouped by due date like the web dashboard.
enum TodoFilter {
  bySource('bySource', 'By source'),
  byDue('byDue', 'By due date'),
  done('done', 'Done');

  const TodoFilter(this.wire, this.label);

  /// Segment key and test id. Not the query `status`: two tabs share `open`.
  final String wire;
  final String label;

  /// `GET /api/todos?status=`.
  String get status => this == TodoFilter.done ? 'done' : 'open';

  /// `GET /api/todos?group=`.
  String get group => this == TodoFilter.bySource ? 'source' : 'due';

  bool get isDoneList => this == TodoFilter.done;
}

/// One of the user's categories (at most three).
class TodoCategory {
  const TodoCategory({
    required this.id,
    required this.name,
    required this.colorKey,
    this.position = 0,
  });

  factory TodoCategory.fromJson(dynamic body) {
    final map = body is Map ? body : const {};
    return TodoCategory(
      id: (map['id'] as num?)?.toInt() ?? 0,
      name: map['name'] as String? ?? '',
      colorKey: map['color_key'] as String? ?? 'sage',
      position: (map['position'] as num?)?.toInt() ?? 0,
    );
  }

  static List<TodoCategory> listFromJson(dynamic body) => [
    for (final item in (body is List ? body : const []))
      TodoCategory.fromJson(item),
  ];

  final int id;
  final String name;
  final String colorKey;
  final int position;
}

/// Category reads and writes. Split from [TodosApi] so the account screen can
/// be given just this, and a test does not have to fake the to-do list.
abstract class TodoCategoryApi {
  Future<List<TodoCategory>> listCategories();
  Future<TodoCategory> createCategory(String name, {String colorKey = 'slate'});
  Future<TodoCategory> updateCategory(int id, {String? name, String? colorKey});
  Future<void> deleteCategory(int id);
  Future<int> backfillCategories();
}

/// `/api/todos` (MA-15).
class TodosApi implements TodoCategoryApi {
  TodosApi(this._client);

  final PsApiClient _client;

  Future<List<TodoItem>> list({TodoFilter filter = TodoFilter.bySource}) {
    return _client.send(
      (dio) => dio.get(
        '/api/todos',
        queryParameters: {'status': filter.status, 'group': filter.group},
      ),
      decode: TodoItem.listFromJson,
    );
  }

  /// `POST /api/todos`. A null or empty [categoryIds] is omitted so the
  /// backend can auto-tag. A non-empty list is sent as `category_ids`.
  Future<TodoItem> create({
    required String text,
    DateTime? dueDate,
    List<int>? categoryIds,
  }) {
    final body = <String, Object?>{'text': text};
    if (dueDate != null) body['due_date'] = _isoDate(dueDate);
    if (categoryIds != null && categoryIds.isNotEmpty) {
      body['category_ids'] = categoryIds;
    }
    return _client.send(
      (dio) => dio.post('/api/todos', data: body),
      decode: TodoItem.fromJson,
    );
  }

  /// Sets the done flag. Returns the row as the server now holds it.
  Future<TodoItem> setDone(TodoItem todo, {required bool done}) {
    return _patch(todo, {'done': done});
  }

  /// Sets or clears the due date. `null` clears it.
  ///
  /// The pipeline may have heard a deadline in the transcript; writing one here
  /// means it is the user's now, and the server drops the "heard it" label.
  Future<TodoItem> setDueDate(TodoItem todo, DateTime? due) {
    return _patch(todo, {'due_date': due == null ? null : _isoDate(due)});
  }

  Future<TodoItem> setText(TodoItem todo, String text) {
    return _patch(todo, {'text': text});
  }

  /// Replaces the to-do's categories. An empty list clears them.
  Future<TodoItem> setCategories(TodoItem todo, List<int> categoryIds) {
    return _patch(todo, {'category_ids': categoryIds});
  }

  /// `DELETE /api/todos/{id}`. A 404 is a [ServerFailure] the caller treats as
  /// already gone.
  Future<void> delete(int todoId) {
    return _client.send<void>(
      (dio) => dio.delete('/api/todos/$todoId'),
      decode: (_) {},
    );
  }

  @override
  Future<List<TodoCategory>> listCategories() {
    return _client.send(
      (dio) => dio.get('/api/todo-categories'),
      decode: TodoCategory.listFromJson,
    );
  }

  @override
  Future<TodoCategory> createCategory(
    String name, {
    String colorKey = 'slate',
  }) {
    return _client.send(
      (dio) => dio.post(
        '/api/todo-categories',
        data: {'name': name, 'color_key': colorKey},
      ),
      decode: TodoCategory.fromJson,
    );
  }

  @override
  Future<TodoCategory> updateCategory(
    int id, {
    String? name,
    String? colorKey,
  }) {
    final body = <String, Object?>{};
    if (name != null) body['name'] = name;
    if (colorKey != null) body['color_key'] = colorKey;
    return _client.send(
      (dio) => dio.patch('/api/todo-categories/$id', data: body),
      decode: TodoCategory.fromJson,
    );
  }

  @override
  Future<void> deleteCategory(int id) {
    return _client.send<void>(
      (dio) => dio.delete('/api/todo-categories/$id'),
      decode: (_) {},
    );
  }

  @override
  Future<int> backfillCategories() {
    return _client.send(
      (dio) => dio.post('/api/todos/backfill-categories'),
      decode: (raw) {
        final map = raw is Map ? raw : const {};
        return (map['tagged'] as num?)?.toInt() ?? 0;
      },
    );
  }

  /// PATCH returns only the fields it changed, so the answer is merged onto the
  /// row rather than replacing it — otherwise a rename would blank the note
  /// title and the row would lose its link back to where it came from.
  Future<TodoItem> _patch(TodoItem todo, Map<String, Object?> body) {
    return _client.send(
      (dio) => dio.patch('/api/todos/${todo.id}', data: body),
      decode: (raw) => todo.merged(raw),
    );
  }
}

String _isoDate(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

/// One to-do.
class TodoItem {
  const TodoItem({
    required this.id,
    required this.text,
    required this.owner,
    required this.status,
    required this.dueDate,
    required this.dueFromTranscript,
    required this.noteId,
    required this.noteTitle,
    required this.noteMode,
    this.categories = const [],
  });

  factory TodoItem.fromJson(dynamic body) {
    final map = body is Map ? body : const {};
    return TodoItem(
      id: (map['id'] as num?)?.toInt() ?? 0,
      text: map['text'] as String? ?? '',
      owner: map['owner'] as String? ?? '',
      // Anything that is not explicitly done is open. A to-do wrongly shown as
      // done is one nobody will do.
      status: map['status'] == 'done' ? TodoStatus.done : TodoStatus.open,
      dueDate: _parseDate(map['due_date']),
      dueFromTranscript: map['due_from_transcript'] as bool? ?? false,
      noteId: (map['note_id'] as num?)?.toInt(),
      noteTitle: map['note_title'] as String? ?? '',
      noteMode: map['note_mode'] == 'meeting'
          ? RecordingKind.meeting
          : RecordingKind.quicknote,
      categories: TodoCategory.listFromJson(map['categories']),
    );
  }

  static List<TodoItem> listFromJson(dynamic body) => [
    for (final item in (body is List ? body : const []))
      TodoItem.fromJson(item),
  ];

  final int id;
  final String text;
  final String owner;
  final TodoStatus status;

  /// A date the **user** set, or one the pipeline heard in the transcript and
  /// [dueFromTranscript] then marks as such. Never invented: a date nobody said
  /// and nobody typed must not appear on a row.
  final DateTime? dueDate;

  final bool dueFromTranscript;
  final int? noteId;
  final String noteTitle;
  final RecordingKind noteMode;
  final List<TodoCategory> categories;

  bool get isDone => status == TodoStatus.done;

  /// Overdue only while still open. A to-do finished after its date is done,
  /// not late, and colouring it red would be nagging about nothing.
  bool isOverdue({DateTime? today}) {
    final due = dueDate;
    if (due == null || isDone) return false;
    final now = today ?? DateTime.now();
    return due.isBefore(DateTime(now.year, now.month, now.day));
  }

  /// Applies a PATCH response on top of this row.
  ///
  /// The response carries only what the endpoint touches, so everything it
  /// omits — the note link, the owner — is kept rather than defaulted away.
  TodoItem merged(dynamic body) {
    final map = body is Map ? body : const {};
    return TodoItem(
      id: id,
      text: map['text'] as String? ?? text,
      owner: owner,
      status: map.containsKey('status')
          ? (map['status'] == 'done' ? TodoStatus.done : TodoStatus.open)
          : status,
      dueDate: map.containsKey('due_date')
          ? _parseDate(map['due_date'])
          : dueDate,
      dueFromTranscript:
          map['due_from_transcript'] as bool? ?? dueFromTranscript,
      noteId: noteId,
      noteTitle: noteTitle,
      noteMode: noteMode,
      categories: map.containsKey('categories')
          ? TodoCategory.listFromJson(map['categories'])
          : categories,
    );
  }

  TodoItem copyWith({
    String? text,
    TodoStatus? status,
    DateTime? dueDate,
    List<TodoCategory>? categories,
  }) {
    return TodoItem(
      id: id,
      text: text ?? this.text,
      owner: owner,
      status: status ?? this.status,
      dueDate: dueDate ?? this.dueDate,
      dueFromTranscript: dueFromTranscript,
      noteId: noteId,
      noteTitle: noteTitle,
      noteMode: noteMode,
      categories: categories ?? this.categories,
    );
  }
}

enum TodoStatus { open, done }

/// `YYYY-MM-DD` as the server stores it. Anything else is no date at all —
/// better than a row claiming a deadline that came from a parse accident.
DateTime? _parseDate(Object? raw) {
  if (raw is! String || raw.isEmpty) return null;
  final parts = raw.split('-');
  if (parts.length != 3) return null;
  final year = int.tryParse(parts[0]);
  final month = int.tryParse(parts[1]);
  final day = int.tryParse(parts[2]);
  if (year == null || month == null || day == null) return null;
  if (month < 1 || month > 12 || day < 1 || day > 31) return null;
  return DateTime(year, month, day);
}
