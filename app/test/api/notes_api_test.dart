import 'package:flutter_test/flutter_test.dart';
import 'package:pocketscribe/api/notes_api.dart';

/// Parsing tests for `GET /api/notes`.
///
/// Written first this time. The lesson from MA-11's review is that a model
/// class with no tests lets the next edit flip a default silently — and here
/// the defaults decide whether a note is a meeting and whether it is unread,
/// both of which are visible claims about somebody's data.
void main() {
  group('NoteCard', () {
    test('parses the row api_notes actually sends', () {
      final card = NoteCard.fromJson(const {
        'id': 12,
        'uid': 'uid-12',
        'title': 'Quarterly report',
        'category': 'work',
        'tags': ['work', 'finance'],
        'mode': 'meeting',
        'date': '2026-09-03T12:00:00+00:00',
        'duration_seconds': 2284,
        'has_summary': true,
        'enrich_status': 'ok',
        'unread': true,
        'open_todo_count': 3,
        'snippet': 'a snippet',
      });

      expect(card.id, 12);
      expect(card.title, 'Quarterly report');
      expect(card.tags, ['work', 'finance']);
      expect(card.mode, RecordingKind.meeting);
      expect(card.date, isNotNull);
      expect(card.durationSeconds, 2284);
      expect(card.unread, isTrue);
      expect(card.openTodoCount, 3);
    });

    test('anything that is not explicitly a meeting is a quick note', () {
      // Guessing "meeting" from a malformed row would put a consent-gated
      // label on a recording that never went through the consent gate.
      for (final mode in [null, '', 'quicknote', 'Meeting', 'unknown', 7]) {
        expect(
          NoteCard.fromJson({'mode': mode}).mode,
          RecordingKind.quicknote,
          reason: 'mode=$mode',
        );
      }
      expect(
        NoteCard.fromJson(const {'mode': 'meeting'}).mode,
        RecordingKind.meeting,
      );
    });

    test('an absent unread flag reads as read', () {
      // The safe direction: a dot that will not go away makes the count
      // permanently wrong, which is worse than a missing one.
      expect(NoteCard.fromJson(const {}).unread, isFalse);
      expect(NoteCard.fromJson(const {'unread': null}).unread, isFalse);
      expect(NoteCard.fromJson(const {'unread': true}).unread, isTrue);
    });

    test('an untitled note is still openable', () {
      // Happens for real: a meeting with no LLM configured has no title.
      expect(NoteCard.fromJson(const {}).displayTitle, 'Untitled note');
      expect(
        NoteCard.fromJson(const {'title': '  '}).displayTitle,
        'Untitled note',
      );
      expect(NoteCard.fromJson(const {'title': 'Real'}).displayTitle, 'Real');
    });

    test('an unparseable date leaves the card renderable', () {
      // A card that throws is a note the user cannot see or open. A card with
      // no timestamp is a note they can still read.
      expect(NoteCard.fromJson(const {'date': 'not a date'}).date, isNull);
      expect(NoteCard.fromJson(const {}).date, isNull);
    });

    test('junk in the tags list is dropped, not thrown on', () {
      final card = NoteCard.fromJson(const {
        'tags': ['work', '', null, 7, 'finance'],
      });
      expect(card.tags, ['work', 'finance']);
    });

    test('a body that is not a list parses to no cards', () {
      for (final body in [null, 'nope', 42, <String, dynamic>{}]) {
        expect(NoteCard.listFromJson(body), isEmpty, reason: '$body');
      }
    });

    test('numbers survive arriving as doubles', () {
      final card = NoteCard.fromJson(const {
        'id': 12.0,
        'duration_seconds': 95.0,
        'open_todo_count': 2.0,
      });
      expect(card.id, 12);
      expect(card.durationSeconds, 95);
      expect(card.openTodoCount, 2);
    });
  });

  group('the wire values match the backend', () {
    test('NoteFilter maps onto api_notes mode', () {
      // `mode` is compared as a literal string in backend/app/main.py. A
      // rename here that is not made there silently returns everything.
      expect(NoteFilter.all.wire, 'all');
      expect(NoteFilter.note.wire, 'note');
      expect(NoteFilter.meeting.wire, 'meeting');
    });

    test('NoteSort maps onto api_notes sort', () {
      expect(NoteSort.newest.wire, 'newest');
      expect(NoteSort.unreadFirst.wire, 'unread_first');
    });
  });
}
