/// MA-22. A recording that has not become a note, opened.
///
/// Before this the row could not be tapped at all: the library said "queued"
/// and there was no way to find out whether the audio behind it held a
/// meeting, silence, or nothing.
library;

import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketscribe/db/database.dart';
import 'package:pocketscribe/db/tables.dart';
import 'package:pocketscribe/api/audio_api.dart';
import 'package:pocketscribe/features/note/pending_sheet.dart';
import 'package:pocketscribe/theme/theme.dart';

import 'audio_player_test.dart' show FakePlayback;

LocalRecording _row({
  RecordingState state = RecordingState.queued,
  RecordingMode mode = RecordingMode.quicknote,
  String? lastError,
  int bytes = 320000,
  int chunksTotal = 2,
  int chunksAcked = 0,
  String captureSource = '',
  double peak = 0,
}) => LocalRecording(
  uid: 'uid-1',
  mode: mode,
  startedAt: DateTime.utc(2026, 9, 6, 9, 30),
  durationS: 95,
  filePath: '/tmp/uid-1.pcm',
  bytesTotal: bytes,
  chunksTotal: chunksTotal,
  chunksAcked: chunksAcked,
  state: state,
  consentAt: mode == RecordingMode.meeting ? DateTime.utc(2026, 9, 6) : null,
  lastError: lastError,
  attemptCount: 0,
  noteId: null,
  captureSource: captureSource,
  peakLevel: peak,
);

Future<void> boot(
  WidgetTester tester,
  LocalRecording recording, {
  Future<void> Function()? onRetry,
  Future<void> Function()? onDelete,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: buildPsTheme(),
      home: Scaffold(
        body: PendingSheet(
          recording: recording,
          onRetry: onRetry,
          onDelete: onDelete,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// The actions sit at the bottom of a sheet that opens at 60% of the screen,
/// so a `ListView` has not built them until they are scrolled to.
Future<void> tapAction(WidgetTester tester, Key key) async {
  await tester.scrollUntilVisible(
    find.byKey(key),
    200,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.ensureVisible(find.byKey(key));
  await tester.pumpAndSettle();
  await tester.tap(find.byKey(key));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('a queued recording says the audio is safe', (tester) async {
    await boot(tester, _row());

    expect(find.text('Quick note'), findsOneWidget);
    expect(find.text('Waiting to upload'), findsOneWidget);
    expect(find.textContaining('safe on this phone'), findsOneWidget);
  });

  testWidgets('an uploading one says how far it has got', (tester) async {
    await boot(
      tester,
      _row(state: RecordingState.uploading, chunksTotal: 3, chunksAcked: 1),
    );

    expect(find.text('Chunk 2 of 3.'), findsOneWidget);
  });

  testWidgets('a retrying one quotes the reason it failed', (tester) async {
    // "Waiting for network" for a certificate the phone will not trust sends
    // somebody to look at their Wi-Fi for a fault that was never there.
    await boot(
      tester,
      _row(
        state: RecordingState.retryPending,
        lastError: 'The server had a problem handling that.',
      ),
    );

    expect(find.text('The last attempt failed'), findsOneWidget);
    expect(
      find.textContaining('The server had a problem handling that.'),
      findsOneWidget,
    );
  });

  testWidgets('an uploaded one says the server has it', (tester) async {
    await boot(tester, _row(state: RecordingState.processing));

    expect(find.text('Uploaded'), findsOneWidget);
    expect(find.textContaining('Being transcribed now'), findsOneWidget);
  });

  testWidgets('a given-up one is never promised a retry', (tester) async {
    await boot(
      tester,
      _row(
        state: RecordingState.failed,
        lastError: 'no audio was captured on this phone',
      ),
      onRetry: () async {},
    );

    expect(find.text('Not sent'), findsOneWidget);
    expect(find.textContaining('no audio was captured'), findsOneWidget);
    expect(
      find.byKey(const Key('pending.retry')),
      findsNothing,
      reason: 'no amount of asking again puts audio in an empty file',
    );
  });

  testWidgets('the transcript and summary are visibly placeholders', (
    tester,
  ) async {
    // Drawn like content, an empty transcript panel claims the recording is
    // empty — a different and much worse thing than "not yet".
    await boot(tester, _row());

    final transcript = tester.widget<Text>(
      find.byKey(const Key('pending.transcript')),
    );
    expect(transcript.data, contains('Not transcribed yet'));
    expect(transcript.style!.fontStyle, FontStyle.italic);

    final summary = tester.widget<Text>(
      find.byKey(const Key('pending.summary')),
    );
    expect(summary.data, contains('No summary yet'));
  });

  testWidgets('every state renders a status, none falls through blank', (
    tester,
  ) async {
    for (final state in RecordingState.values) {
      await boot(tester, _row(state: state));
      final title = tester.widget<Text>(
        find.byKey(const Key('pending.statusTitle')),
      );
      expect(title.data, isNotEmpty, reason: 'no sentence for $state');
      final detail = tester.widget<Text>(
        find.byKey(const Key('pending.statusDetail')),
      );
      expect(detail.data, isNotEmpty, reason: 'no detail for $state');
    }
  });

  testWidgets('retry asks the outbox to try now', (tester) async {
    var retries = 0;
    await boot(tester, _row(), onRetry: () async => retries++);

    await tapAction(tester, const Key('pending.retry'));

    expect(retries, 1);
  });

  testWidgets('delete asks first, and says what it costs', (tester) async {
    // The one action here that cannot be undone: this audio is on this phone
    // and nowhere else.
    var deletes = 0;
    await boot(tester, _row(), onDelete: () async => deletes++);

    await tapAction(tester, const Key('pending.delete'));
    expect(find.textContaining('cannot be undone'), findsOneWidget);
    expect(
      find.textContaining('delete any audio or note'),
      findsOneWidget,
      reason:
          'a recording part way through uploading is not only on this phone',
    );

    await tester.tap(find.byKey(const Key('pending.confirmDelete.cancel')));
    await tester.pumpAndSettle();
    expect(deletes, 0, reason: 'declining keeps the recording');

    await tapAction(tester, const Key('pending.delete'));
    await tester.tap(find.byKey(const Key('pending.confirmDelete.ok')));
    await tester.pumpAndSettle();
    expect(deletes, 1);
  });

  testWidgets('what the microphone was doing is shown when it is known', (
    tester,
  ) async {
    await boot(
      tester,
      _row(captureSource: 'voiceRecognition (after mic)', peak: 0.42),
    );

    final line = tester
        .widget<Text>(find.byKey(const Key('pending.diagnostics')))
        .data!;
    expect(line, contains('voiceRecognition (after mic)'));
    expect(line, contains('peak 0.42'));
  });

  testWidgets('and is absent for a recording made before it was measured', (
    tester,
  ) async {
    await boot(tester, _row());

    expect(find.byKey(const Key('pending.diagnostics')), findsNothing);
  });

  testWidgets('a meeting is named as one', (tester) async {
    await boot(tester, _row(mode: RecordingMode.meeting));

    expect(find.text('Meeting'), findsOneWidget);
  });

  group('the player it owns', () {
    testWidgets('is built once, however often the sheet rebuilds', (
      tester,
    ) async {
      // A `StatelessWidget` calling newPlayer() in build() made a second
      // player on every rebuild — a system text-scale change was enough — and
      // disposed neither: the first went on playing with nothing able to stop
      // it while the controls drove an empty one.
      var built = 0;
      final players = <FakePlayback>[];

      Widget app(double textScale) => MaterialApp(
        theme: buildPsTheme(),
        home: MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
          child: Scaffold(
            body: PendingSheet(
              recording: _row(),
              local: LocalAudio(cacheDir: Directory.systemTemp),
              newPlayer: () {
                built++;
                final p = FakePlayback();
                players.add(p);
                return p;
              },
            ),
          ),
        ),
      );

      await tester.pumpWidget(app(1));
      await tester.pumpAndSettle();
      expect(built, 1);

      // The same tree, redrawn — the rebuild that used to double it.
      await tester.pumpWidget(app(1.3));
      await tester.pumpAndSettle();

      expect(built, 1, reason: 'the sheet keeps the player it already has');
      expect(players.single.disposed, isFalse);
    });

    testWidgets('BUG-002 stops playback as deletion starts', (tester) async {
      final player = FakePlayback();
      Widget app(RecordingState state) => MaterialApp(
        home: Scaffold(
          body: PendingSheet(
            recording: _row(state: state),
            local: LocalAudio(cacheDir: Directory.systemTemp),
            newPlayer: () => player,
          ),
        ),
      );
      await tester.pumpWidget(app(RecordingState.queued));
      await player.play();
      await tester.pump();
      await tester.pumpWidget(app(RecordingState.deleting));
      expect(player.isPlaying, isFalse);
      expect(find.byKey(const Key('note.player')), findsNothing);
    });

    testWidgets('is disposed with the sheet', (tester) async {
      final player = FakePlayback();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildPsTheme(),
          home: Scaffold(
            body: PendingSheet(
              recording: _row(),
              local: LocalAudio(cacheDir: Directory.systemTemp),
              newPlayer: () => player,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));

      expect(player.disposed, isTrue);
    });

    testWidgets('an empty recording still gets one', (tester) async {
      // MA-23 keeps these on purpose. It plays silence, which is the answer
      // somebody opening it is looking for.
      await tester.pumpWidget(
        MaterialApp(
          theme: buildPsTheme(),
          home: Scaffold(
            body: PendingSheet(
              recording: _row(state: RecordingState.failed, bytes: 0),
              local: LocalAudio(cacheDir: Directory.systemTemp),
              newPlayer: FakePlayback.new,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('note.player')), findsOneWidget);
    });
  });

  testWidgets('BL-006-T01 a processing recording can be deleted, with '
      'processing-specific copy', (tester) async {
    // BL-006 reverses MA-22's lock-out: a row stuck in `processing` (server
    // failed or lost it) had no way out of the library. The confirmation says
    // honestly that the server may still write it up.
    var deletes = 0;
    await boot(
      tester,
      _row(state: RecordingState.processing),
      onDelete: () async => deletes++,
    );

    await tapAction(tester, const Key('pending.delete'));
    expect(find.byKey(const Key('pending.confirmDelete')), findsOneWidget);
    expect(
      find.textContaining('delete the note from the library'),
      findsOneWidget,
    );
    expect(find.textContaining('it will not become a note'), findsNothing);
    expect(find.byKey(const Key('pending.notDeletable')), findsNothing);

    await tester.tap(find.byKey(const Key('pending.confirmDelete.ok')));
    await tester.pumpAndSettle();
    expect(deletes, 1);
  });

  testWidgets('BL-006-T01 a done recording, already a note, offers no '
      'delete', (tester) async {
    await boot(tester, _row(state: RecordingState.done), onDelete: () async {});
    await tester.drag(find.byType(Scrollable).first, const Offset(0, -2000));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('pending.delete')), findsNothing);
    expect(find.byKey(const Key('pending.notDeletable')), findsNothing);
  });

  testWidgets('BL-006-T02 processing offers "Check status now"; failed and '
      'done offer no retry', (tester) async {
    var retries = 0;
    await boot(
      tester,
      _row(state: RecordingState.processing),
      onRetry: () async => retries++,
      onDelete: () async {},
    );
    await tester.scrollUntilVisible(
      find.byKey(const Key('pending.retry')),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(
      find.descendant(
        of: find.byKey(const Key('pending.retry')),
        matching: find.text('Check status now'),
      ),
      findsOneWidget,
    );
    await tapAction(tester, const Key('pending.retry'));
    expect(retries, 1);

    for (final state in [RecordingState.failed, RecordingState.done]) {
      await boot(
        tester,
        _row(state: state),
        onRetry: () async => retries++,
        onDelete: () async {},
      );
      await tester.drag(find.byType(Scrollable).first, const Offset(0, -2000));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const Key('pending.retry')),
        findsNothing,
        reason: 'no retry for $state',
      );
    }
  });

  test('a companion row is what the DAO stores', () async {
    // Guards the fixture above against the table drifting away from it.
    final db = PsDatabase.memory();
    addTearDown(db.close);
    await db.localRecordingsDao.enqueue(
      LocalRecordingsCompanion.insert(
        uid: 'uid-1',
        mode: RecordingMode.quicknote,
        startedAt: DateTime.utc(2026, 9, 6),
        filePath: '/tmp/uid-1.pcm',
        captureSource: const Value('mic'),
        peakLevel: const Value(0.5),
      ),
    );

    final row = await db.localRecordingsDao.byUid('uid-1');
    expect(row!.captureSource, 'mic');
    expect(row.peakLevel, closeTo(0.5, 0.0001));
  });
}
