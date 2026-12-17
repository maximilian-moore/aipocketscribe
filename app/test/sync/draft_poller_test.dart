import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketscribe/api/failures.dart';
import 'package:pocketscribe/api/recordings_api.dart';
import 'package:pocketscribe/sync/draft_poller.dart';

/// A server a test drives one answer at a time.
class FakeRecordingsApi implements RecordingsApi {
  DraftTranscript draftReply = DraftTranscript.empty;
  RecordingProgress progressReply = RecordingProgress.fromJson(const {});
  Object? throws;
  int draftCalls = 0;
  int progressCalls = 0;

  /// Completed by the test, so a poll can be held open on purpose.
  Completer<void>? hold;

  @override
  Future<DraftTranscript> draft(String uid) async {
    draftCalls++;
    if (hold != null) await hold!.future;
    if (throws != null) throw throws!;
    return draftReply;
  }

  @override
  Future<RecordingProgress> progress(String uid) async {
    progressCalls++;
    if (hold != null) await hold!.future;
    if (throws != null) throw throws!;
    return progressReply;
  }
}

DraftTranscript _draft(String text, int throughS, {bool isFinal = false}) =>
    DraftTranscript(
      uid: 'uid-1',
      text: text,
      throughS: throughS,
      model: isFinal ? 'large-v3' : 'small',
      isFinal: isFinal,
    );

RecordingProgress _progress({
  String transcript = 'final',
  int? percent,
  String enrich = 'waiting',
  int? noteId,
}) => RecordingProgress.fromJson({
  'uid': 'uid-1',
  'upload': {'complete': true},
  'transcript': {'stage': transcript, 'percent': percent},
  'enrich': {'stage': enrich},
  'note_id': noteId,
});

/// Short enough that the whole file runs in under a second, long enough that a
/// tick is a distinguishable event.
const _interval = Duration(milliseconds: 20);

/// Lets real timers fire. The pollers are `Timer`-driven, so waiting is the
/// honest way to advance them.
Future<void> settle(Duration d) => Future<void>.delayed(d);

void main() {
  group('DraftPoller', () {
    test('the words on screen never go backwards', () async {
      // A server that briefly answers with less than it did before — a
      // restarted worker, a cache that lost its entry, two requests overtaking
      // each other — must not make text vanish from under someone reading it.
      // This rule was written and then went untested: removing it left the
      // whole suite green.
      final api = FakeRecordingsApi()..draftReply = _draft('the first', 10);
      final poller = DraftPoller(api: api, uid: 'uid-1', interval: _interval)
        ..start();
      addTearDown(poller.dispose);

      await settle(Duration.zero);
      expect(poller.value.text, 'the first');

      api.draftReply = _draft('', 4);
      await settle(_interval * 2);
      expect(
        poller.value.text,
        'the first',
        reason: 'a staler answer must not blank the transcript',
      );

      api.draftReply = _draft('the first and the second', 25);
      await settle(_interval * 2);
      expect(poller.value.text, 'the first and the second');
    });

    test('a final transcript replaces a longer draft', () async {
      // The one case that is allowed to look like going backwards. The final
      // pass is authoritative even where it covers less ground so far, because
      // it is the text that will be kept.
      final api = FakeRecordingsApi()..draftReply = _draft('rough words', 40);
      final poller = DraftPoller(api: api, uid: 'uid-1', interval: _interval)
        ..start();
      addTearDown(poller.dispose);
      await settle(Duration.zero);

      api.draftReply = _draft('Polished words.', 12, isFinal: true);
      await settle(_interval * 2);
      expect(poller.value.isFinal, isTrue);
      expect(poller.value.text, 'Polished words.');
    });

    test('a slow poll does not stack requests behind it', () async {
      // Three seconds is shorter than a bad connection's round trip. Letting
      // ticks queue up turns one slow answer into a pile-up that arrives all
      // at once and out of order.
      final api = FakeRecordingsApi()..hold = Completer<void>();
      final poller = DraftPoller(api: api, uid: 'uid-1', interval: _interval)
        ..start();
      addTearDown(poller.dispose);

      await settle(_interval * 10);
      expect(
        api.draftCalls,
        1,
        reason: 'the tick that is still in flight owns the slot',
      );

      api.hold!.complete();
      api.hold = null;
      await settle(_interval * 2);
      expect(api.draftCalls, greaterThan(1));
    });

    test('failures are counted and swallowed, and the text is kept', () async {
      // The audio is already on disk. A dropped connection means the text
      // stops growing, and that is all it is allowed to mean.
      final api = FakeRecordingsApi()..draftReply = _draft('some words', 10);
      final poller = DraftPoller(api: api, uid: 'uid-1', interval: _interval)
        ..start();
      addTearDown(poller.dispose);
      await settle(Duration.zero);

      api.throws = const UnreachableFailure();
      await settle(_interval * 5);
      expect(poller.consecutiveFailures, greaterThan(1));
      expect(poller.value.text, 'some words');

      api.throws = null;
      api.draftReply = _draft('some words and more', 20);
      await settle(_interval * 2);
      expect(poller.consecutiveFailures, 0);
      expect(poller.value.text, 'some words and more');
    });

    test('a disposed poller stops asking', () async {
      final api = FakeRecordingsApi();
      final poller = DraftPoller(api: api, uid: 'uid-1', interval: _interval)
        ..start();
      await settle(_interval * 2);
      final calls = api.draftCalls;
      poller.dispose();
      await settle(_interval * 10);
      expect(api.draftCalls, calls);
    });
  });

  group('ProgressPoller', () {
    test('stops once the note exists', () async {
      final api = FakeRecordingsApi()
        ..progressReply = _progress(
          transcript: 'done',
          enrich: 'done',
          noteId: 5,
        );
      final poller = ProgressPoller(api: api, uid: 'uid-1', interval: _interval)
        ..start();
      addTearDown(poller.dispose);

      await settle(_interval * 2);
      final calls = api.progressCalls;
      await settle(_interval * 15);
      expect(api.progressCalls, calls);
    });

    test('stops once the transcript has failed', () async {
      // There is no note coming and there never will be: enrich is reported
      // failed alongside it. Polling on is a timer running every three seconds
      // for an answer that cannot change, on a screen the user has left.
      final api = FakeRecordingsApi()
        ..progressReply = _progress(transcript: 'failed', enrich: 'failed');
      final poller = ProgressPoller(api: api, uid: 'uid-1', interval: _interval)
        ..start();
      addTearDown(poller.dispose);

      await settle(_interval * 2);
      final calls = api.progressCalls;
      await settle(_interval * 15);
      expect(api.progressCalls, calls);
      expect(poller.value!.transcript.isFailed, isTrue);
    });

    test('a failure that arrives late still stops the poller', () async {
      // The merge keeps whichever answer is further along, so the stop has to
      // read the merged value rather than the response that just landed.
      final api = FakeRecordingsApi()..progressReply = _progress();
      final poller = ProgressPoller(api: api, uid: 'uid-1', interval: _interval)
        ..start();
      addTearDown(poller.dispose);
      await settle(_interval * 2);

      api.progressReply = _progress(transcript: 'failed');
      await settle(_interval * 2);
      final calls = api.progressCalls;
      await settle(_interval * 15);
      expect(api.progressCalls, calls);
    });

    test('a stale answer never rewinds a stage', () async {
      final api = FakeRecordingsApi()
        ..progressReply = _progress(transcript: 'done', enrich: 'waiting');
      final poller = ProgressPoller(api: api, uid: 'uid-1', interval: _interval)
        ..start();
      addTearDown(poller.dispose);
      await settle(_interval * 2);

      api.progressReply = _progress(transcript: 'draft', enrich: 'waiting');
      await settle(_interval * 2);
      expect(poller.value!.transcript.stage, 'done');
    });

    test('a note id is remembered even if a later poll omits it', () async {
      final api = FakeRecordingsApi()
        ..progressReply = _progress(
          transcript: 'done',
          enrich: 'done',
          noteId: 9,
        );
      final poller = ProgressPoller(api: api, uid: 'uid-1', interval: _interval)
        ..start();
      addTearDown(poller.dispose);
      await settle(_interval * 2);
      expect(poller.value!.noteId, 9);
    });
  });
}
