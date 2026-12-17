import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketscribe/api/failures.dart';
import 'package:pocketscribe/api/notes_api.dart';

import '../../support/fake_notes_api.dart';

import 'package:pocketscribe/db/database.dart';
import 'package:pocketscribe/db/tables.dart';
import 'package:pocketscribe/features/library/library_controller.dart';

class FakeNotesApi extends FakeNotesApiBase {
  List<NoteCard> reply = const [];
  Object? throws;
  final List<Map<String, Object?>> calls = [];

  /// Completed by the test, to hold a response open and land two in flight.
  Completer<void>? hold;

  Completer<void>? deleteHold;
  Object? deleteThrows;
  final List<int> deletedIds = [];

  @override
  Future<void> delete(int id) async {
    deletedIds.add(id);
    final gate = deleteHold;
    if (gate != null) await gate.future;
    final failure = deleteThrows;
    if (failure != null) throw failure;
  }

  @override
  Future<List<NoteCard>> list({
    String? query,
    NoteFilter filter = NoteFilter.all,
    String? tag,
    bool hasOpenTodos = false,
    NoteSort sort = NoteSort.newest,
  }) async {
    calls.add({'query': query, 'filter': filter, 'tag': tag});
    // Captured before the await, not after. Reading `reply` on the far side
    // means a held-open call returns whatever the *next* call was set up to
    // return — which made the out-of-order test unable to fail.
    final answer = reply;
    final failure = throws;
    final gate = hold;
    if (gate != null) await gate.future;
    if (failure != null) throw failure;
    return answer;
  }
}

NoteCard _note({int id = 1, String title = 'A note'}) => NoteCard(
  id: id,
  uid: 'uid-$id',
  title: title,
  category: 'work',
  tags: const ['work'],
  mode: RecordingKind.quicknote,
  date: DateTime.utc(2026, 9, 3),
  durationSeconds: 30,
  unread: false,
  openTodoCount: 0,
  snippet: '',
  enrichStatus: 'ok',
);

void main() {
  late PsDatabase db;
  late FakeNotesApi api;
  late LibraryController controller;

  setUp(() {
    db = PsDatabase.memory();
    api = FakeNotesApi();
    controller = LibraryController(
      api: api,
      outbox: db.localRecordingsDao,
      debounce: const Duration(milliseconds: 20),
    );
  });

  tearDown(() async {
    controller.dispose();
    await db.close();
  });

  Future<void> queue(
    String uid, {
    RecordingState state = RecordingState.queued,
    DateTime? startedAt,
  }) async {
    await db.localRecordingsDao.enqueue(
      LocalRecordingsCompanion.insert(
        uid: uid,
        mode: RecordingMode.quicknote,
        startedAt: startedAt ?? DateTime.utc(2026, 9, 3, 12),
        filePath: '/tmp/$uid.pcm',
      ),
    );
    if (state != RecordingState.queued) {
      await (db.update(db.localRecordings)..where((r) => r.uid.equals(uid)))
          .write(LocalRecordingsCompanion(state: Value(state)));
    }
  }

  test('a slow answer never overwrites a newer one', () async {
    // Two searches in flight can land in either order, and the slower one is
    // not the answer to what is currently typed. Without a generation guard
    // the screen shows results for a query the user has already replaced.
    api.reply = [_note(title: 'stale')];
    api.hold = Completer<void>();
    final slow = controller.refresh();

    api.reply = [_note(title: 'fresh')];
    final blocked = api.hold!;
    api.hold = null;
    await controller.refresh();

    blocked.complete();
    await slow;

    expect(controller.value.notes.single.title, 'fresh');
  });

  test('typing settles into a single request', () async {
    final before = api.calls.length;
    controller.search('q');
    controller.search('qu');
    controller.search('quar');
    expect(api.calls.length, before);

    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(api.calls.length, before + 1);
    expect(api.calls.last['query'], 'quar');
  });

  test('a failed refresh keeps the list and records the error', () async {
    api.reply = [_note(title: 'kept')];
    await controller.refresh();

    api.throws = const UnreachableFailure();
    await controller.refresh();

    expect(controller.value.notes.single.title, 'kept');
    expect(controller.value.error, isA<UnreachableFailure>());
    expect(controller.value.loading, isFalse);
  });

  test('a later success clears the error', () async {
    api.throws = const UnreachableFailure();
    await controller.refresh();
    expect(controller.value.error, isNotNull);

    api.throws = null;
    api.reply = [_note()];
    await controller.refresh();
    expect(controller.value.error, isNull);
  });

  test('the outbox drives the pending rows, newest first', () async {
    controller.start();
    await queue('older', startedAt: DateTime.utc(2026, 9, 3, 10));
    await queue('newer', startedAt: DateTime.utc(2026, 9, 3, 11));
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(controller.value.pending.map((r) => r.uid), ['newer', 'older']);
  });

  test('a confirmed recording drops out of pending', () async {
    // Its note is in the list now. Showing both would double the recording.
    controller.start();
    await queue('uid-1');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(controller.value.pending, hasLength(1));

    await db.localRecordingsDao.markDone('uid-1', 42);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(controller.value.pending, isEmpty);
  });

  test('a failed recording stays visible', () async {
    // The audio is still on the phone. A recording that silently disappears
    // from the library is indistinguishable from one that was lost.
    controller.start();
    await queue('uid-1', state: RecordingState.failed);
    await Future<void>.delayed(const Duration(milliseconds: 20));

    expect(controller.value.pending.single.uid, 'uid-1');
  });

  test('the empty state waits for a real answer', () async {
    // An empty state that flashes up during the first load and is replaced
    // reads as data that was there and then vanished.
    expect(controller.value.loaded, isFalse);
    await controller.refresh();
    expect(controller.value.loaded, isTrue);
  });

  test('filtered says whether a filter is why the list is empty', () async {
    expect(controller.value.filtered, isFalse);

    controller.setFilter(NoteFilter.meeting);
    expect(controller.value.filtered, isTrue);
    controller.setFilter(NoteFilter.all);
    expect(controller.value.filtered, isFalse);

    controller.toggleOpenTodos();
    expect(controller.value.filtered, isTrue);
    controller.toggleOpenTodos();

    controller.search('  ');
    expect(
      controller.value.filtered,
      isFalse,
      reason: 'whitespace is not a search',
    );
    controller.search('report');
    expect(controller.value.filtered, isTrue);
  });

  test('tapping the active tag clears it', () async {
    // The pill row has no clear affordance, so the pill itself is the only
    // way back out of a tag filter.
    controller.setTag('work');
    expect(controller.value.tag, 'work');
    controller.setTag('work');
    expect(controller.value.tag, isNull);
  });

  test('re-selecting the current segment does not re-query', () async {
    await controller.refresh();
    final before = api.calls.length;
    controller.setFilter(NoteFilter.all);
    await Future<void>.delayed(const Duration(milliseconds: 5));
    expect(api.calls.length, before);
  });

  test('disposing stops a pending debounce from firing', () async {
    controller.search('quarter');
    final before = api.calls.length;
    controller.dispose();
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(api.calls.length, before);

    // The tearDown disposes again; make that a no-op rather than a crash.
    controller = LibraryController(api: api, outbox: db.localRecordingsDao);
  });

  group('BUG-005 optimistic note delete', () {
    test('removes note immediately before server responds and keeps it gone on 200', () async {
      controller.dispose();
      controller = LibraryController(
        api: api,
        outbox: db.localRecordingsDao,
        cache: db.libraryCacheDao,
      );
      api.reply = [_note(id: 1, title: 'First'), _note(id: 2, title: 'Second')];
      await controller.refresh();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(controller.value.notes.map((n) => n.id), [1, 2]);

      api.deleteHold = Completer<void>();
      final pending = controller.deleteNote(1);

      // Immediately gone from UI state before the server answers.
      expect(controller.value.notes.map((n) => n.id), [2]);

      // A concurrent refresh while DELETE is in flight cannot resurrect it.
      await controller.refresh();
      expect(controller.value.notes.map((n) => n.id), [2]);

      api.deleteHold!.complete();
      final result = await pending;
      expect(result, isA<DeleteNoteSucceeded>());
      expect(api.deletedIds, [1]);
      expect(controller.value.notes.map((n) => n.id), [2]);
      expect(await db.libraryCacheDao.noteById(1), isNull);
    });

    test('a refresh started before delete and finishing after delete does not resurrect the note', () async {
      controller.dispose();
      controller = LibraryController(
        api: api,
        outbox: db.localRecordingsDao,
        cache: db.libraryCacheDao,
      );
      api.reply = [_note(id: 1, title: 'First'), _note(id: 2, title: 'Second')];
      await controller.refresh();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // Start a refresh that will return the pre-delete list.
      api.hold = Completer<void>();
      final staleRefresh = controller.refresh();

      // Delete completes while that refresh is still in flight.
      final result = await controller.deleteNote(1);
      expect(result, isA<DeleteNoteSucceeded>());
      expect(controller.value.notes.map((n) => n.id), [2]);

      // Now the stale pre-delete refresh lands; it must be discarded.
      api.hold!.complete();
      await staleRefresh;
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(controller.value.notes.map((n) => n.id), [2]);
      expect(await db.libraryCacheDao.noteById(1), isNull);
    });

    test('disposing (sign-out) while delete is in flight does not restore into a wiped cache', () async {
      controller.dispose();
      controller = LibraryController(
        api: api,
        outbox: db.localRecordingsDao,
        cache: db.libraryCacheDao,
      );
      api.reply = [_note(id: 1, title: 'Private note')];
      await controller.refresh();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      api.deleteHold = Completer<void>();
      api.deleteThrows = const UnauthorizedFailure('Session revoked');
      final pending = controller.deleteNote(1);

      // Real sign-out order: wipe the database BEFORE controller disposal.
      await db.libraryCacheDao.clear();

      api.deleteHold!.complete();
      await pending;

      expect(await db.libraryCacheDao.notes(), isEmpty);
    });

    test('duplicate concurrent delete for same note returns skipped', () async {
      api.reply = [_note(id: 1, title: 'First')];
      await controller.refresh();

      api.deleteHold = Completer<void>();
      final first = controller.deleteNote(1);
      final second = await controller.deleteNote(1);
      expect(second, isA<DeleteNoteSkipped>());

      api.deleteHold!.complete();
      expect(await first, isA<DeleteNoteSucceeded>());
      expect(api.deletedIds, [1]);
    });

    test('treats server 404 on delete as already deleted', () async {
      api.reply = [_note(id: 1, title: 'First'), _note(id: 2, title: 'Second')];
      await controller.refresh();

      api.deleteThrows = const ServerFailure.withStatus(404, 'Not found');
      final result = await controller.deleteNote(1);

      expect(result, isA<DeleteNoteSucceeded>());
      expect(controller.value.notes.map((n) => n.id), [2]);
    });

    test(
      'restores note at original position with error on real server failure',
      () async {
        controller.dispose();
        controller = LibraryController(
          api: api,
          outbox: db.localRecordingsDao,
          cache: db.libraryCacheDao,
        );
        api.reply = [
          _note(id: 1, title: 'First'),
          _note(id: 2, title: 'Second'),
          _note(id: 3, title: 'Third'),
        ];
        await controller.refresh();
        await Future<void>.delayed(const Duration(milliseconds: 20));

        api.deleteThrows = const ServerFailure.withStatus(
          500,
          'Server exploded',
        );
        final result = await controller.deleteNote(2);

        expect(
          result,
          isA<DeleteNoteFailed>().having(
            (r) => r.message,
            'message',
            'Server exploded',
          ),
        );
        expect(controller.value.notes.map((n) => n.id), [1, 2, 3]);
        expect(await db.libraryCacheDao.noteById(2), isNotNull);
      },
    );

    test('restores note on network failure with clear message', () async {
      api.reply = [_note(id: 1, title: 'First')];
      await controller.refresh();

      api.deleteThrows = const UnreachableFailure();
      final result = await controller.deleteNote(1);

      expect(
        result,
        isA<DeleteNoteFailed>().having((r) => r.message, 'message', isNotEmpty),
      );
      expect(controller.value.notes.map((n) => n.id), [1]);
    });
  });
}
