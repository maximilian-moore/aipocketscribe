// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'recordings_dao.dart';

// ignore_for_file: type=lint
mixin _$LocalRecordingsDaoMixin on DatabaseAccessor<PsDatabase> {
  $LocalRecordingsTable get localRecordings => attachedDatabase.localRecordings;
  LocalRecordingsDaoManager get managers => LocalRecordingsDaoManager(this);
}

class LocalRecordingsDaoManager {
  final _$LocalRecordingsDaoMixin _db;
  LocalRecordingsDaoManager(this._db);
  $$LocalRecordingsTableTableManager get localRecordings =>
      $$LocalRecordingsTableTableManager(
        _db.attachedDatabase,
        _db.localRecordings,
      );
}
