import 'package:flutter_test/flutter_test.dart';
import 'package:pocketscribe/api/notes_api.dart';
import 'package:pocketscribe/api/todos_api.dart';
import 'package:pocketscribe/db/database.dart';
import 'package:pocketscribe/sync/library_cache.dart';

TodoItem _todo(int id, {List<TodoCategory> categories = const []}) {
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
    categories: categories,
  );
}

void main() {
  test(
    'BL-016-T02 LibraryCacheDao.deleteTodo removes only that cached to-do',
    () async {
      final db = PsDatabase.memory();
      addTearDown(db.close);
      final dao = db.libraryCacheDao;
      final syncedAt = DateTime.utc(2026, 9, 4);
      const work = TodoCategory(id: 2, name: 'Work', colorKey: 'terracotta');
      await dao.replaceCategories([categoryToRow(work, syncedAt: syncedAt)]);
      await dao.replaceTodos([
        todoToRow(_todo(1), syncedAt: syncedAt),
        todoToRow(_todo(2, categories: const [work]), syncedAt: syncedAt),
      ]);

      await dao.deleteTodo(1);

      final left = await dao.todos();
      expect(left.map((row) => row.id), [2]);
      expect((await dao.categories()).map((row) => row.id), [2]);
      expect(left.single.categoryIdsJson, '[2]');
    },
  );
}
