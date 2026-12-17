// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'library_cache_dao.dart';

// ignore_for_file: type=lint
mixin _$LibraryCacheDaoMixin on DatabaseAccessor<PsDatabase> {
  $LocalNotesTable get localNotes => attachedDatabase.localNotes;
  $LocalTodosTable get localTodos => attachedDatabase.localTodos;
  $LocalTodoCategoriesTable get localTodoCategories =>
      attachedDatabase.localTodoCategories;
  $LocalNoteDraftsTable get localNoteDrafts => attachedDatabase.localNoteDrafts;
  LibraryCacheDaoManager get managers => LibraryCacheDaoManager(this);
}

class LibraryCacheDaoManager {
  final _$LibraryCacheDaoMixin _db;
  LibraryCacheDaoManager(this._db);
  $$LocalNotesTableTableManager get localNotes =>
      $$LocalNotesTableTableManager(_db.attachedDatabase, _db.localNotes);
  $$LocalTodosTableTableManager get localTodos =>
      $$LocalTodosTableTableManager(_db.attachedDatabase, _db.localTodos);
  $$LocalTodoCategoriesTableTableManager get localTodoCategories =>
      $$LocalTodoCategoriesTableTableManager(
        _db.attachedDatabase,
        _db.localTodoCategories,
      );
  $$LocalNoteDraftsTableTableManager get localNoteDrafts =>
      $$LocalNoteDraftsTableTableManager(
        _db.attachedDatabase,
        _db.localNoteDrafts,
      );
}
