import 'package:flutter_test/flutter_test.dart';
import 'package:pocketscribe/api/recordings_api.dart';

/// Parsing tests for MA-09 and MA-10.
///
/// These exist because the whole two-tier transcript design rests on one
/// boolean, and until this file was written that boolean could have been
/// defaulted the wrong way round without a single test noticing: flipping
/// `final`'s fallback from `false` to `true` left the entire suite green. A
/// rule nothing checks is a rule the next edit gets to break for free.
void main() {
  group('DraftTranscript', () {
    test('an absent `final` field means draft, never final', () {
      // The dangerous direction. A response missing the field — an older
      // server, a truncated body, a proxy that dropped it — must degrade to
      // "provisional", because the cost of the other default is a user quoting
      // a fast model's guess as though it were the transcript.
      final parsed = DraftTranscript.fromJson(const {
        'uid': 'uid-1',
        'text': 'so the quarterly report goes to sarah',
        'through_s': 15,
        'model': 'small',
      });
      expect(parsed.isFinal, isFalse);
      expect(parsed.text, 'so the quarterly report goes to sarah');
      expect(parsed.throughS, 15);
      expect(parsed.model, 'small');
    });

    test('a null `final` field means draft too', () {
      final parsed = DraftTranscript.fromJson(const {
        'uid': 'uid-1',
        'final': null,
      });
      expect(parsed.isFinal, isFalse);
    });

    test('`final: true` is honoured', () {
      final parsed = DraftTranscript.fromJson(const {
        'uid': 'uid-1',
        'text': 'So the quarterly report goes to Sarah.',
        'through_s': 20,
        'model': 'large-v3',
        'final': true,
      });
      expect(parsed.isFinal, isTrue);
    });

    test('a body that is not a map parses to an empty draft', () {
      // The first poll of a recording legitimately answers with nothing, and a
      // screen mid-capture is the worst possible place to throw.
      for (final body in [null, 'nope', 42, <int>[]]) {
        final parsed = DraftTranscript.fromJson(body);
        expect(parsed.isFinal, isFalse, reason: '$body');
        expect(parsed.hasText, isFalse, reason: '$body');
        expect(parsed.throughS, 0, reason: '$body');
      }
    });

    test('hasText ignores whitespace', () {
      expect(
        DraftTranscript.fromJson(const {'text': '   \n'}).hasText,
        isFalse,
      );
      expect(DraftTranscript.fromJson(const {'text': ' hi '}).hasText, isTrue);
    });

    test('through_s survives being sent as a double', () {
      // FastAPI serialises an int as an int, but a JSON number is a double to
      // Dart the moment anything upstream touches it.
      expect(DraftTranscript.fromJson(const {'through_s': 15.0}).throughS, 15);
    });
  });

  group('RecordingProgress', () {
    test('parses the shape the server sends while chunks are arriving', () {
      // Straight from `api_recording_progress`, the no-row-yet branch.
      final parsed = RecordingProgress.fromJson(const {
        'uid': 'uid-1',
        'upload': {
          'received_chunks': 3,
          'total_chunks': null,
          'complete': false,
        },
        'transcript': {'stage': 'draft', 'percent': null},
        'enrich': {'stage': 'waiting'},
        'note_id': null,
      });
      expect(parsed.upload.complete, isFalse);
      expect(parsed.upload.receivedChunks, 3);
      expect(parsed.upload.totalChunks, isNull);
      expect(parsed.transcript.stage, 'draft');
      expect(parsed.transcript.hasPercent, isFalse);
      expect(parsed.enrich.isWaiting, isTrue);
      expect(parsed.noteId, isNull);
    });

    test('parses the shape the server sends once the note exists', () {
      final parsed = RecordingProgress.fromJson(const {
        'uid': 'uid-1',
        'upload': {
          'received_chunks': null,
          'total_chunks': null,
          'complete': true,
        },
        'transcript': {'stage': 'done', 'percent': 100},
        'enrich': {'stage': 'done'},
        'note_id': 412,
      });
      expect(parsed.upload.complete, isTrue);
      expect(parsed.transcript.isDone, isTrue);
      expect(parsed.transcript.percent, 100);
      expect(parsed.enrich.isDone, isTrue);
      expect(parsed.noteId, 412);
    });

    test('a null percent is a real answer, not a missing one', () {
      // The server reports a stage without a percentage rather than inventing
      // one. Defaulting it to 0 here would put a bar on screen that the
      // backend deliberately refused to draw.
      final stage = StageProgress.fromJson(const {'stage': 'final'});
      expect(stage.percent, isNull);
      expect(stage.hasPercent, isFalse);
    });

    test('the four terminal stages the backend can send are recognised', () {
      // `_ENRICH_STAGE` and `_TRANSCRIPT_STAGE` in backend/app/main.py.
      expect(StageProgress.fromJson(const {'stage': 'done'}).isDone, isTrue);
      expect(
        StageProgress.fromJson(const {'stage': 'failed'}).isFailed,
        isTrue,
      );
      expect(
        StageProgress.fromJson(const {'stage': 'unavailable'}).isUnavailable,
        isTrue,
      );
      expect(
        StageProgress.fromJson(const {'stage': 'waiting'}).isWaiting,
        isTrue,
      );
    });

    test('a missing stage reads as waiting, not as done', () {
      // The safe direction again: an unparseable body must not tick a row.
      final parsed = RecordingProgress.fromJson(const {'uid': 'uid-1'});
      expect(parsed.transcript.isWaiting, isTrue);
      expect(parsed.enrich.isWaiting, isTrue);
      expect(parsed.transcript.isDone, isFalse);
      expect(parsed.upload.complete, isFalse);
      expect(parsed.noteId, isNull);
    });
  });
}
