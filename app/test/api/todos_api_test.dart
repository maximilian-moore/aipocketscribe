import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';
import 'package:pocketscribe/api/credentials.dart';
import 'package:pocketscribe/api/dio_client.dart';
import 'package:pocketscribe/api/notes_api.dart';
import 'package:pocketscribe/api/todos_api.dart';

/// Parsing tests for `/api/todos` and `/api/notes/{id}`.
///
/// Written alongside the code this time. The pattern from MA-11 and MA-13 is
/// that model classes go untested and a default gets flipped silently — and
/// here the defaults decide whether a task shows as done and whether a date
/// nobody entered appears on a row.
void main() {
  group('TodoItem', () {
    test('parses the row api_todos sends', () {
      final todo = TodoItem.fromJson(const {
        'id': 3,
        'text': 'Send Sarah the report',
        'owner': 'Max',
        'status': 'open',
        'due_date': '2026-09-30',
        'due_from_transcript': true,
        'note_id': 7,
        'note_title': 'Quarterly planning',
        'note_mode': 'meeting',
      });

      expect(todo.id, 3);
      expect(todo.text, 'Send Sarah the report');
      expect(todo.isDone, isFalse);
      expect(todo.dueDate, DateTime(2026, 9, 30));
      expect(todo.dueFromTranscript, isTrue);
      expect(todo.noteId, 7);
      expect(todo.noteMode, RecordingKind.meeting);
    });

    test('anything that is not explicitly done is open', () {
      // A to-do wrongly shown as done is one nobody will do.
      for (final status in [null, '', 'open', 'Done', 'pending', 7]) {
        expect(
          TodoItem.fromJson({'status': status}).isDone,
          isFalse,
          reason: 'status=$status',
        );
      }
      expect(TodoItem.fromJson(const {'status': 'done'}).isDone, isTrue);
    });

    test('a malformed date is no date at all', () {
      // Better than a row claiming a deadline that came from a parse accident.
      for (final raw in [
        null,
        '',
        'tomorrow',
        '2026-13-01',
        '2026-09',
        '01/09/2026',
        7,
      ]) {
        expect(
          TodoItem.fromJson({'due_date': raw}).dueDate,
          isNull,
          reason: 'due_date=$raw',
        );
      }
    });

    test('overdue is about open work, not finished work', () {
      final today = DateTime(2026, 9, 4);
      final past = TodoItem.fromJson(const {'due_date': '2026-08-01'});
      final future = TodoItem.fromJson(const {'due_date': '2026-12-01'});
      final none = TodoItem.fromJson(const {});

      expect(past.isOverdue(today: today), isTrue);
      expect(future.isOverdue(today: today), isFalse);
      expect(none.isOverdue(today: today), isFalse);

      // Done after the deadline is done, not late.
      expect(
        past.copyWith(status: TodoStatus.done).isOverdue(today: today),
        isFalse,
      );
    });

    test('due today is not yet overdue', () {
      // A deadline is the end of that day, not the start of it.
      final todo = TodoItem.fromJson(const {'due_date': '2026-09-04'});
      expect(todo.isOverdue(today: DateTime(2026, 9, 4, 23, 59)), isFalse);
    });

    test('a PATCH response is merged, not substituted', () {
      // PATCH returns only what it changed. Replacing the row with it would
      // blank the note title and lose the link back to where it came from.
      final before = TodoItem.fromJson(const {
        'id': 3,
        'text': 'Old wording',
        'owner': 'Max',
        'status': 'open',
        'note_id': 7,
        'note_title': 'Quarterly planning',
      });

      final after = before.merged(const {
        'ok': true,
        'id': 3,
        'text': 'New wording',
        'status': 'done',
        'due_date': '2026-10-01',
        'due_from_transcript': false,
      });

      expect(after.text, 'New wording');
      expect(after.isDone, isTrue);
      expect(after.dueDate, DateTime(2026, 10, 1));
      expect(after.noteTitle, 'Quarterly planning');
      expect(after.owner, 'Max');
    });

    test('a body that is not a list parses to no rows', () {
      for (final body in [null, 'nope', 42, <String, dynamic>{}]) {
        expect(TodoItem.listFromJson(body), isEmpty, reason: '$body');
      }
    });
  });

  group('NoteDetail', () {
    test('parses topics with their decisions', () {
      final note = NoteDetail.fromJson(const {
        'id': 12,
        'mode': 'meeting',
        'topics': [
          {
            'headline': 'Budget',
            'discussion': 'We went through the numbers.',
            'decisions': ['Approve the Q4 spend', ''],
          },
        ],
        'open': ['Who signs', '  '],
        'enrich_status': 'ok',
      });

      expect(note.isMeeting, isTrue);
      expect(note.topics.single.headline, 'Budget');
      expect(note.topics.single.decisions, [
        'Approve the Q4 spend',
      ], reason: 'a blank decision is not a decision');
      expect(note.openItems, ['Who signs']);
    });

    test('enrichFailed is false only for a genuine ok', () {
      for (final status in ['no_engine', 'too_long', 'failed']) {
        expect(
          NoteDetail.fromJson({'enrich_status': status}).enrichFailed,
          isTrue,
          reason: status,
        );
      }
      expect(
        NoteDetail.fromJson(const {'enrich_status': 'ok'}).enrichFailed,
        isFalse,
      );
      // Absent means the server said nothing was wrong.
      expect(NoteDetail.fromJson(const {}).enrichFailed, isFalse);
    });

    test('anything that is not explicitly a meeting is a quick note', () {
      // Guessing "meeting" would put consent-gated sections on a recording
      // that never went through the consent gate.
      for (final mode in [null, '', 'quicknote', 'Meeting', 7]) {
        expect(
          NoteDetail.fromJson({'mode': mode}).isMeeting,
          isFalse,
          reason: 'mode=$mode',
        );
      }
    });

    test('a note with no title is still openable', () {
      expect(NoteDetail.fromJson(const {}).displayTitle, 'Untitled note');
    });

    test('open to-dos are counted, done ones are not', () {
      final note = NoteDetail.fromJson(const {
        'todos': [
          {'id': 1, 'status': 'open'},
          {'id': 2, 'status': 'done'},
          {'id': 3, 'status': 'open'},
        ],
      });
      expect(note.todos, hasLength(3));
      expect(note.openTodoCount, 2);
    });
  });

  test('BL-016-T01 TodosApi.delete sends DELETE /api/todos/{id} and completes on 200', () async {
    const origin = 'http://192.168.1.50:8000';
    final client = await PsApiClient.create(
      origin: origin,
      credentials: InMemoryCredentialStore(),
      cookies: CookieJar(),
    );
    final calls = <String>[];
    client.dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          calls.add('${options.method} ${options.path}');
          handler.next(options);
        },
      ),
    );
    final adapter = DioAdapter(
      dio: client.dio,
      matcher: const UrlRequestMatcher(),
    );
    adapter.onDelete(
      '/api/todos/7',
      (server) => server.reply(200, {'ok': true, 'id': 7}),
    );

    await TodosApi(client).delete(7);

    expect(calls, ['DELETE /api/todos/7']);
  });

  test(
    'BL-017-T02 TodosApi.list and create match the web to-do query',
    () async {
      const origin = 'http://192.168.1.50:8000';
      final client = await PsApiClient.create(
        origin: origin,
        credentials: InMemoryCredentialStore(),
        cookies: CookieJar(),
      );
      final requests = <RequestOptions>[];
      client.dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            requests.add(options);
            handler.next(options);
          },
        ),
      );
      final adapter = DioAdapter(
        dio: client.dio,
        matcher: const UrlRequestMatcher(),
      );
      const row = {
        'id': 9,
        'text': 'Buy stamps',
        'status': 'open',
        'note_id': null,
        'note_title': '',
      };
      for (final filter in TodoFilter.values) {
        adapter.onGet(
          '/api/todos',
          (server) => server.reply(200, [row]),
          queryParameters: {'status': filter.status, 'group': filter.group},
        );
      }
      adapter.onPost(
        '/api/todos',
        (server) => server.reply(200, row),
        data: Matchers.any,
      );

      final api = TodosApi(client);
      await api.list(filter: TodoFilter.bySource);
      await api.list(filter: TodoFilter.byDue);
      await api.list(filter: TodoFilter.done);
      expect(requests.map((options) => options.queryParameters).toList(), [
        {'status': 'open', 'group': 'source'},
        {'status': 'open', 'group': 'due'},
        {'status': 'done', 'group': 'due'},
      ]);

      requests.clear();
      await api.create(text: 'Buy stamps');
      await api.create(
        text: 'File the report',
        dueDate: DateTime(2026, 10, 2),
        categoryIds: const [],
      );
      await api.create(
        text: 'Email Nora',
        dueDate: DateTime(2026, 11, 3),
        categoryIds: const [4, 5],
      );

      Map<String, Object?> bodyOf(int index) =>
          Map<String, Object?>.from(requests[index].data as Map);
      expect(requests[0].method, 'POST');
      expect(requests[0].path, '/api/todos');
      expect(bodyOf(0).containsKey('category_ids'), isFalse);
      expect(bodyOf(0)['text'], 'Buy stamps');
      expect(bodyOf(1).containsKey('category_ids'), isFalse);
      expect(bodyOf(1)['due_date'], '2026-10-02');
      expect(bodyOf(2)['category_ids'], [4, 5]);
      expect(bodyOf(2)['due_date'], '2026-11-03');
      expect(bodyOf(2)['text'], 'Email Nora');
    },
  );
}
