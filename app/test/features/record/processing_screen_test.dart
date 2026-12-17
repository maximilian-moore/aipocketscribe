import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketscribe/api/failures.dart';
import 'package:pocketscribe/api/recordings_api.dart';
import 'package:pocketscribe/features/record/processing_screen.dart';
import 'package:pocketscribe/theme/theme.dart';

/// A server whose answer a test can change between polls.
class FakeRecordingsApi implements RecordingsApi {
  RecordingProgress reply = RecordingProgress.fromJson(const {
    'uid': 'uid-1',
    'upload': {'complete': false},
    'transcript': {'stage': 'draft'},
    'enrich': {'stage': 'waiting'},
  });
  Object? throws;
  int calls = 0;

  @override
  Future<DraftTranscript> draft(String uid) async => throw UnimplementedError();

  @override
  Future<RecordingProgress> progress(String uid) async {
    calls++;
    if (throws != null) throw throws!;
    return reply;
  }
}

RecordingProgress _progress({
  bool uploaded = true,
  String transcript = 'final',
  int? percent,
  String enrich = 'waiting',
  int? noteId,
}) => RecordingProgress.fromJson({
  'uid': 'uid-1',
  'upload': {'complete': uploaded},
  'transcript': {'stage': transcript, 'percent': percent},
  'enrich': {'stage': enrich},
  'note_id': noteId,
});

void main() {
  Future<FakeRecordingsApi> boot(
    WidgetTester tester, {
    int bytes = 73 * 1024 * 1024,
    Duration duration = const Duration(minutes: 38, seconds: 4),
    void Function(int)? onOpenNote,
  }) async {
    final api = FakeRecordingsApi();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildPsTheme(),
        home: ProcessingScreen(
          api: api,
          uid: 'uid-1',
          recordedBytes: bytes,
          duration: duration,
          onOpenNote: onOpenNote,
        ),
      ),
    );
    await tester.pump();
    return api;
  }

  testWidgets('renders all four stages', (tester) async {
    await boot(tester);
    for (final key in [
      'processing.saved',
      'processing.uploaded',
      'processing.transcript',
      'processing.enrich',
    ]) {
      expect(find.byKey(Key(key)), findsOneWidget, reason: key);
    }
    expect(find.text('Saved on this device'), findsOneWidget);
    expect(find.text('Uploaded'), findsOneWidget);
    expect(find.text('Final transcript'), findsOneWidget);
    expect(find.text('Summary, topics, to-dos'), findsOneWidget);
  });

  testWidgets(
    'BL-015-T01 ProcessingScreen says this device, never this phone',
    (tester) async {
      await boot(tester);
      expect(find.text('Saved on this device'), findsOneWidget);
      expect(find.text('sent from this device'), findsOneWidget);
      expect(find.textContaining('this phone'), findsNothing);
    },
  );

  testWidgets('size label is computed from bytes, not hardcoded', (
    tester,
  ) async {
    // The design canvas labels a 38:04 recording "61 MB". At PCM16 / 16 kHz /
    // mono it is 16000 x 2 x 2284 bytes, which is 73 MB. Copying the mock-up's
    // number would put a wrong fact on screen that nobody would ever question.
    await boot(tester, bytes: 16000 * 2 * 2284);
    expect(find.textContaining('73 MB'), findsOneWidget);
    expect(find.textContaining('61 MB'), findsNothing);

    await tester.pumpWidget(const SizedBox());
    await boot(tester, bytes: 16000 * 2 * 160);
    expect(find.textContaining('5.1 MB'), findsOneWidget);
  });

  testWidgets('the saved row says the recording is already safe', (
    tester,
  ) async {
    // True the moment recording stops: the file is written as the audio
    // arrives (MA-ADR-08), so this row is done before the screen appears.
    await boot(tester);
    expect(find.textContaining('safe if you lose signal'), findsOneWidget);
    expect(find.textContaining('38:04'), findsOneWidget);
  });

  testWidgets('shows the stage without a bar when percent is null', (
    tester,
  ) async {
    // A fabricated bar that creeps to 99% and sits there turns "this takes a
    // few minutes" into "this is broken".
    final api = await boot(tester);
    api.reply = _progress(transcript: 'final');
    await tester.pump(const Duration(seconds: 4));
    await tester.pump();

    expect(find.byKey(const Key('processing.bar')), findsNothing);
    expect(
      find.textContaining('large-v3 runs slower than real time'),
      findsOneWidget,
    );
  });

  testWidgets('shows a bar when the server actually reports a percentage', (
    tester,
  ) async {
    final api = await boot(tester);
    api.reply = _progress(transcript: 'final', percent: 64);
    await tester.pump(const Duration(seconds: 4));
    await tester.pump();

    final bar = tester.widget<LinearProgressIndicator>(
      find.byKey(const Key('processing.bar')),
    );
    expect(bar.value, closeTo(0.64, 0.001));
  });

  testWidgets('stages never move backwards when a poll arrives out of order', (
    tester,
  ) async {
    // Two polls can overtake each other. A screen that steps back a stage
    // reads as something having gone wrong when nothing has.
    final api = await boot(tester);
    api.reply = _progress(transcript: 'done', enrich: 'done', noteId: 7);
    await tester.pump(const Duration(seconds: 4));
    await tester.pump();
    expect(find.text('done'), findsWidgets);

    // A late, staler answer arrives.
    api.reply = _progress(transcript: 'draft', enrich: 'waiting');
    await tester.pump(const Duration(seconds: 4));
    await tester.pump();

    expect(
      find.textContaining('a rough draft is being made'),
      findsNothing,
      reason: 'the transcript stage must not go back to draft',
    );
  });

  testWidgets('a percentage never retreats either', (tester) async {
    final api = await boot(tester);
    api.reply = _progress(transcript: 'final', percent: 70);
    await tester.pump(const Duration(seconds: 4));
    await tester.pump();

    api.reply = _progress(transcript: 'final', percent: 30);
    await tester.pump(const Duration(seconds: 4));
    await tester.pump();

    final bar = tester.widget<LinearProgressIndicator>(
      find.byKey(const Key('processing.bar')),
    );
    expect(bar.value, closeTo(0.70, 0.001));
  });

  testWidgets('open-draft button is disabled until note_id exists', (
    tester,
  ) async {
    var opened = 0;
    final api = await boot(tester, onOpenNote: (_) => opened++);

    await tester.tap(find.byKey(const Key('processing.openNote')));
    await tester.pump();
    expect(opened, 0, reason: 'there is no note to open yet');

    api.reply = _progress(transcript: 'done', enrich: 'done', noteId: 412);
    await tester.pump(const Duration(seconds: 4));
    await tester.pump();

    await tester.tap(find.byKey(const Key('processing.openNote')));
    await tester.pump();
    expect(opened, 1);
  });

  testWidgets('enrichment being unavailable is said plainly', (tester) async {
    // A meeting is never keyword-extracted, so with no model there will be no
    // summary. Saying so beats a row that spins and then quietly gives up —
    // and the transcript is unaffected, which is the part that matters.
    final api = await boot(tester);
    api.reply = _progress(transcript: 'done', enrich: 'unavailable');
    await tester.pump(const Duration(seconds: 4));
    await tester.pump();

    expect(find.textContaining('no AI model is configured'), findsOneWidget);
    expect(find.textContaining('the transcript is unaffected'), findsOneWidget);
  });

  testWidgets('a failed transcript is reported, not left spinning', (
    tester,
  ) async {
    final api = await boot(tester);
    api.reply = _progress(transcript: 'failed');
    await tester.pump(const Duration(seconds: 4));
    await tester.pump();
    expect(find.textContaining('could not be transcribed'), findsOneWidget);
  });

  testWidgets('poll failures do not crash the screen', (tester) async {
    final api = await boot(tester);
    api.reply = _progress(transcript: 'final');
    await tester.pump(const Duration(seconds: 4));
    await tester.pump();

    api.throws = const UnreachableFailure();
    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(seconds: 4));
    }
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('processing.transcript')), findsOneWidget);
  });

  testWidgets('polling stops once the note exists', (tester) async {
    // Nothing left to ask. Continuing would be a timer running for no reason
    // on a screen the user has probably left.
    final api = await boot(tester);
    api.reply = _progress(transcript: 'done', enrich: 'done', noteId: 5);
    await tester.pump(const Duration(seconds: 4));
    await tester.pump();
    final callsAtNote = api.calls;

    for (var i = 0; i < 3; i++) {
      await tester.pump(const Duration(seconds: 4));
    }
    expect(api.calls, callsAtNote);
  });

  group('formatBytes', () {
    test('reads the way a person would say it', () {
      expect(formatBytes(512), '512 B');
      expect(formatBytes(64000), '64 KB');
      expect(formatBytes(5000000), '5.0 MB');
      expect(formatBytes(73000000), '73 MB');
    });

    test('a 38:04 PCM16 recording is 73 MB, not 61 and not 70', () {
      // 16000 samples/s x 2 bytes x 2284 seconds = 73,088,000 bytes.
      //
      // Three numbers have been attached to this one recording: the canvas
      // drew "61 MB", MA-12's table specifies "73 MB", and dividing by 1024
      // gives "70 MB". The point of computing the figure rather than copying
      // the mock-up was to show a true one, so the units have to be the ones
      // both phone platforms label storage in — decimal.
      const bytes = 16000 * 2 * 2284;
      expect(bytes, 73088000);
      expect(formatBytes(bytes), '73 MB');
    });

    test('the boundaries do not print a unit twice or lose a digit', () {
      expect(formatBytes(0), '0 B');
      expect(formatBytes(999), '999 B');
      expect(formatBytes(1000), '1 KB');
      expect(formatBytes(999999), '1000 KB');
      expect(formatBytes(1000000), '1.0 MB');
      expect(formatBytes(9900000), '9.9 MB');
      expect(formatBytes(10000000), '10 MB');
    });
  });
}
