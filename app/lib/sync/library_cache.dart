import 'dart:convert';

import 'package:drift/drift.dart' show Value;

import '../api/notes_api.dart';
import '../api/todos_api.dart';
import '../db/daos/library_cache_dao.dart';
import '../db/database.dart';
import '../db/tables.dart';

/// Between the server's rows and the cached copy of them (MA-20).
///
/// Kept out of both the API layer and the database layer, and pure, so the
/// round trip can be tested for what it loses without a server or a
/// filesystem. It has to lose nothing the screens draw: a cache that came back
/// missing a field would show a *different* library offline rather than the
/// same one, which is worse than showing none.
LocalNotesCompanion noteToRow(NoteCard note, {required DateTime syncedAt}) {
  return LocalNotesCompanion.insert(
    id: Value(note.id),
    uid: note.uid,
    title: Value(note.title),
    category: Value(note.category),
    mode: note.mode == RecordingKind.meeting
        ? RecordingMode.meeting
        : RecordingMode.quicknote,
    tags: Value(note.tags.join(',')),
    body: Value(note.snippet),
    // Epoch zero stands for "the server sent a date this app could not read".
    // It sorts such a note to the bottom rather than to the top, and reads
    // back as the null it was — never as 1970 on a card.
    createdAt: note.date ?? DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
    durationS: Value(note.durationSeconds),
    unread: Value(note.unread),
    enrichStatus: Value(note.enrichStatus),
    openTodoCount: Value(note.openTodoCount),
    syncedAt: syncedAt,
  );
}

NoteCard rowToNote(LocalNote row) {
  return NoteCard(
    id: row.id,
    uid: row.uid,
    title: row.title,
    category: row.category,
    tags: [
      for (final tag in row.tags.split(','))
        if (tag.isNotEmpty) tag,
    ],
    mode: row.mode == RecordingMode.meeting
        ? RecordingKind.meeting
        : RecordingKind.quicknote,
    date: row.createdAt.millisecondsSinceEpoch == 0 ? null : row.createdAt,
    durationSeconds: row.durationS,
    unread: row.unread,
    openTodoCount: row.openTodoCount,
    snippet: row.body,
    enrichStatus: row.enrichStatus,
  );
}

LocalTodosCompanion todoToRow(TodoItem todo, {required DateTime syncedAt}) {
  return LocalTodosCompanion.insert(
    id: Value(todo.id),
    noteId: Value(todo.noteId),
    label: todo.text,
    status: Value(todo.status.name),
    owner: Value(todo.owner),
    dueDate: Value(todo.dueDate == null ? null : isoDate(todo.dueDate!)),
    dueFromTranscript: Value(todo.dueFromTranscript),
    noteTitle: Value(todo.noteTitle),
    noteMode: Value(
      todo.noteMode == RecordingKind.meeting
          ? RecordingMode.meeting
          : RecordingMode.quicknote,
    ),
    categoryIdsJson: Value(
      jsonEncode([for (final category in todo.categories) category.id]),
    ),
    syncedAt: syncedAt,
  );
}

LocalTodoCategoriesCompanion categoryToRow(
  TodoCategory category, {
  required DateTime syncedAt,
}) {
  return LocalTodoCategoriesCompanion.insert(
    id: Value(category.id),
    name: category.name,
    colorKey: category.colorKey,
    position: Value(category.position),
    syncedAt: syncedAt,
  );
}

TodoItem rowToTodo(LocalTodo row, {List<TodoCategory> categories = const []}) {
  final byId = {for (final category in categories) category.id: category};
  final matched = [
    for (final id in decodeCategoryIds(row.categoryIdsJson))
      if (byId[id] != null) byId[id]!,
  ];
  return TodoItem(
    id: row.id,
    text: row.label,
    owner: row.owner,
    // Anything not explicitly done is open — the same rule the API parser
    // uses, for the same reason: a to-do wrongly shown as done is one nobody
    // will do.
    status: row.status == 'done' ? TodoStatus.done : TodoStatus.open,
    dueDate: parseIsoDate(row.dueDate),
    dueFromTranscript: row.dueFromTranscript,
    noteId: row.noteId,
    noteTitle: row.noteTitle,
    noteMode: row.noteMode == RecordingMode.meeting
        ? RecordingKind.meeting
        : RecordingKind.quicknote,
    categories: matched,
  );
}

TodoCategory categoryFromRow(LocalTodoCategory row) {
  return TodoCategory(
    id: row.id,
    name: row.name,
    colorKey: row.colorKey,
    position: row.position,
  );
}

/// Category ids as stored on [LocalTodos.categoryIdsJson]. A broken value is
/// no tags, which is what the row shows until the next refresh.
List<int> decodeCategoryIds(String raw) {
  try {
    final data = jsonDecode(raw);
    if (data is! List) return const [];
    return [
      for (final item in data)
        if (item is num) item.toInt(),
    ];
  } catch (_) {
    return const [];
  }
}

Future<void> cacheOpenedNote(LibraryCacheDao dao, NoteDetail note) async {
  final existing = await dao.noteById(note.id);
  await dao.upsertNote(
    LocalNotesCompanion.insert(
      id: Value(note.id),
      uid: note.uid,
      title: Value(note.title),
      category: Value(note.category),
      mode: note.mode == RecordingKind.meeting
          ? RecordingMode.meeting
          : RecordingMode.quicknote,
      tags: Value(note.tags.join(',')),
      body: Value(
        (existing != null && existing.body.isNotEmpty)
            ? existing.body
            : (note.summary.isNotEmpty ? note.summary : note.cleanedText),
      ),
      createdAt:
          note.date ??
          existing?.createdAt ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      durationS: Value(note.durationSeconds),
      unread: Value(existing?.unread ?? false),
      enrichStatus: Value(note.enrichStatus),
      openTodoCount: Value(note.openTodoCount),
      syncedAt: DateTime.now().toUtc(),
      rawTranscript: Value(note.rawTranscript),
      cleanedText: Value(note.cleanedText),
      summary: Value(note.summary),
      topicsJson: Value(
        jsonEncode([
          for (final topic in note.topics)
            {
              'headline': topic.headline,
              'discussion': topic.discussion,
              'decisions': topic.decisions,
            },
        ]),
      ),
      openJson: Value(jsonEncode(note.openItems)),
      noteRev: Value(note.noteRev),
      editedAt: Value(note.editedAt),
      canRestoreOriginalTranscript: Value(note.canRestoreOriginalTranscript),
      canRestoreOriginalSummary: Value(note.canRestoreOriginalSummary),
    ),
  );
}

Future<NoteDetail?> readCachedNote(LibraryCacheDao dao, int id) async {
  final row = await dao.noteById(id);
  if (row == null) return null;
  final categories = [
    for (final category in await dao.categories()) categoryFromRow(category),
  ];
  return NoteDetail(
    id: row.id,
    uid: row.uid,
    title: row.title,
    category: row.category,
    tags: [
      for (final tag in row.tags.split(','))
        if (tag.isNotEmpty) tag,
    ],
    cleanedText: row.cleanedText,
    rawTranscript: row.rawTranscript,
    summary: row.summary,
    topics: [
      for (final topic in _decodeTopics(row.topicsJson))
        NoteTopic(
          headline: topic['headline'] as String? ?? '',
          discussion: topic['discussion'] as String? ?? '',
          decisions: [
            for (final decision in (topic['decisions'] as List? ?? const []))
              if (decision is String) decision,
          ],
        ),
    ],
    openItems: _decodeOpen(row.openJson),
    enrichStatus: row.enrichStatus,
    mode: row.mode == RecordingMode.meeting
        ? RecordingKind.meeting
        : RecordingKind.quicknote,
    language: '',
    durationSeconds: row.durationS,
    date: row.createdAt.millisecondsSinceEpoch == 0 ? null : row.createdAt,
    hasAudio: false,
    edited: row.editedAt != null,
    noteRev: row.noteRev,
    editedAt: row.editedAt,
    canRestoreOriginalTranscript: row.canRestoreOriginalTranscript,
    canRestoreOriginalSummary: row.canRestoreOriginalSummary,
    todos: [
      for (final todo in await dao.todos())
        if (todo.noteId == id) rowToTodo(todo, categories: categories),
    ],
  );
}

List<Map<String, dynamic>> _decodeTopics(String raw) {
  try {
    final data = jsonDecode(raw);
    if (data is! List) return const [];
    return [
      for (final item in data)
        if (item is Map)
          {
            'headline': item['headline'] as String? ?? '',
            'discussion': item['discussion'] as String? ?? '',
            'decisions': [
              for (final decision in (item['decisions'] as List? ?? const []))
                if (decision is String) decision,
            ],
          },
    ];
  } catch (_) {
    return const [];
  }
}

List<String> _decodeOpen(String raw) {
  try {
    final data = jsonDecode(raw);
    if (data is! List) return const [];
    return [
      for (final item in data)
        if (item is String && item.trim().isNotEmpty) item,
    ];
  } catch (_) {
    return const [];
  }
}

/// `YYYY-MM-DD`, the only date format the server's to-do rows use.
String isoDate(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

/// The inverse. Anything that is not a well-formed date is no date at all —
/// better than a row claiming a deadline that came from a parse accident.
DateTime? parseIsoDate(String? raw) {
  if (raw == null || raw.isEmpty) return null;
  final parts = raw.split('-');
  if (parts.length != 3) return null;
  final year = int.tryParse(parts[0]);
  final month = int.tryParse(parts[1]);
  final day = int.tryParse(parts[2]);
  if (year == null || month == null || day == null) return null;
  if (month < 1 || month > 12 || day < 1 || day > 31) return null;
  return DateTime(year, month, day);
}
