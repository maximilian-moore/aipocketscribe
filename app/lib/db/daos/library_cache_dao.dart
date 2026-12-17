import 'package:drift/drift.dart';

import '../database.dart';
import '../tables.dart';

part 'library_cache_dao.g.dart';

/// The read cache of what the server already holds (MA-20).
///
/// **The server wins on every field, and rows it did not mention are gone.**
/// That second half is what makes a note deleted in the dashboard disappear
/// from the phone; without it the cache only ever grows, and a deleted note
/// would come back every time the app opened offline.
///
/// It is a cache and nothing else. The outbox is the store where a wrong row
/// costs audio; here the worst case is a stale list, which the next refresh
/// corrects. That asymmetry is why a reconcile may safely delete, and why the
/// v1 → v2 migration is allowed to simply drop these two tables and rebuild
/// them.
@DriftAccessor(
  tables: [LocalNotes, LocalTodos, LocalTodoCategories, LocalNoteDrafts],
)
class LibraryCacheDao extends DatabaseAccessor<PsDatabase>
    with _$LibraryCacheDaoMixin {
  LibraryCacheDao(super.db);

  /// Newest first, the order the library reads in.
  Future<List<LocalNote>> notes() {
    return (select(localNotes)..orderBy([
          (n) => OrderingTerm(expression: n.createdAt, mode: OrderingMode.desc),
        ]))
        .get();
  }

  Future<List<LocalTodo>> todos() {
    return (select(localTodos)..orderBy([
          (t) => OrderingTerm(expression: t.dueDate),
          (t) => OrderingTerm(expression: t.id),
        ]))
        .get();
  }

  /// Sort order is the order the filter pills use.
  Future<List<LocalTodoCategory>> categories() {
    return (select(localTodoCategories)..orderBy([
          (c) => OrderingTerm(expression: c.position),
          (c) => OrderingTerm(expression: c.id),
        ]))
        .get();
  }

  /// Make the cached notes equal to [rows], exactly.
  ///
  /// One transaction, so a failure part way through cannot leave the cache
  /// holding the deletions without the replacements — which would read as the
  /// account having lost half its notes.
  Future<void> replaceNotes(List<LocalNotesCompanion> rows) async {
    await transaction(() async {
      if (rows.isEmpty) {
        await delete(localNotes).go();
        await delete(localNoteDrafts).go();
      } else {
        final keep = [for (final row in rows) row.id.value];
        final existing = await (select(
          localNotes,
        )..where((n) => n.id.isIn(keep))).get();
        final byId = {for (final note in existing) note.id: note};
        await (delete(localNotes)..where((n) => n.id.isNotIn(keep))).go();
        // A note the server no longer lists takes its unsaved draft with it.
        await (delete(
          localNoteDrafts,
        )..where((d) => d.noteId.isNotIn(keep))).go();
        for (final row in rows) {
          await into(localNotes).insert(
            _keepDetail(row, byId[row.id.value]),
            mode: InsertMode.insertOrReplace,
          );
        }
      }
    });
  }

  /// The list payload has no transcript. A refresh must not blank the copy
  /// that was stored when the note was opened.
  LocalNotesCompanion _keepDetail(LocalNotesCompanion row, LocalNote? prev) {
    if (prev == null) return row;
    return row.copyWith(
      rawTranscript: row.rawTranscript.present
          ? row.rawTranscript
          : Value(prev.rawTranscript),
      cleanedText: row.cleanedText.present
          ? row.cleanedText
          : Value(prev.cleanedText),
      summary: row.summary.present ? row.summary : Value(prev.summary),
      topicsJson: row.topicsJson.present
          ? row.topicsJson
          : Value(prev.topicsJson),
      openJson: row.openJson.present ? row.openJson : Value(prev.openJson),
      noteRev: row.noteRev.present ? row.noteRev : Value(prev.noteRev),
      editedAt: row.editedAt.present ? row.editedAt : Value(prev.editedAt),
      canRestoreOriginalTranscript: row.canRestoreOriginalTranscript.present
          ? row.canRestoreOriginalTranscript
          : Value(prev.canRestoreOriginalTranscript),
      canRestoreOriginalSummary: row.canRestoreOriginalSummary.present
          ? row.canRestoreOriginalSummary
          : Value(prev.canRestoreOriginalSummary),
    );
  }

  Future<LocalNote?> noteById(int id) {
    return (select(
      localNotes,
    )..where((n) => n.id.equals(id))).getSingleOrNull();
  }

  Future<void> upsertNote(LocalNotesCompanion row) {
    return into(localNotes).insert(row, mode: InsertMode.insertOrReplace);
  }

  /// Removes a single note and any unsaved draft for it from the offline cache.
  Future<void> deleteNote(int id) async {
    await transaction(() async {
      await (delete(localNotes)..where((n) => n.id.equals(id))).go();
      await (delete(localNoteDrafts)..where((d) => d.noteId.equals(id))).go();
    });
  }

  Future<LocalNoteDraft?> draftFor(int noteId) {
    return (select(
      localNoteDrafts,
    )..where((d) => d.noteId.equals(noteId))).getSingleOrNull();
  }

  Future<void> saveDraft({
    required int noteId,
    required int baseRev,
    required String title,
    required String category,
    required String tagsJson,
    required String summary,
    required String cleanedText,
    required String rawTranscript,
  }) {
    return into(localNoteDrafts).insert(
      LocalNoteDraftsCompanion.insert(
        noteId: Value(noteId),
        baseRev: Value(baseRev),
        title: Value(title),
        category: Value(category),
        tagsJson: Value(tagsJson),
        summary: Value(summary),
        cleanedText: Value(cleanedText),
        rawTranscript: Value(rawTranscript),
        updatedAt: DateTime.now().toUtc(),
      ),
      mode: InsertMode.insertOrReplace,
    );
  }

  Future<void> deleteDraft(int noteId) {
    return (delete(
      localNoteDrafts,
    )..where((d) => d.noteId.equals(noteId))).go();
  }

  /// Make the cached to-dos equal to [rows], exactly.
  ///
  /// [withinStatus] narrows what may be deleted, and it is what lets the
  /// screen's own request double as the reconcile. `GET /api/todos?status=open`
  /// is a census of the *open* to-dos and of nothing else — reconciling the
  /// whole table against it would delete every finished one, and they would
  /// come back looking new the moment somebody switched the filter. Passing
  /// `'open'` here says: this answer is complete for these, and silent about
  /// the rest.
  Future<void> replaceTodos(
    List<LocalTodosCompanion> rows, {
    String? withinStatus,
  }) async {
    await transaction(() async {
      final keep = [for (final row in rows) row.id.value];
      final removals = delete(localTodos)
        ..where(
          (t) => withinStatus == null
              ? t.id.isNotIn(keep)
              : t.status.equals(withinStatus) & t.id.isNotIn(keep),
        );
      await removals.go();
      for (final row in rows) {
        await into(localTodos).insert(row, mode: InsertMode.insertOrReplace);
      }
    });
  }

  /// Drops one confirmed-deleted to-do. Categories are a separate table.
  Future<void> deleteTodo(int id) {
    return (delete(localTodos)..where((t) => t.id.equals(id))).go();
  }

  /// The category list is small and always complete, so it is replaced whole.
  Future<void> replaceCategories(
    List<LocalTodoCategoriesCompanion> rows,
  ) async {
    await transaction(() async {
      await delete(localTodoCategories).go();
      for (final row in rows) {
        await into(localTodoCategories)
            .insert(row, mode: InsertMode.insertOrReplace);
      }
    });
  }

  /// Sign-out. A signed-out phone retains nothing.
  Future<void> clear() async {
    await transaction(() async {
      await delete(localTodos).go();
      await delete(localTodoCategories).go();
      await delete(localNotes).go();
      await delete(localNoteDrafts).go();
    });
  }
}
