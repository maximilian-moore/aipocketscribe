import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketscribe/api/failures.dart';
import 'package:pocketscribe/api/notes_api.dart';
import 'package:pocketscribe/features/note/note_sheet.dart';
import 'package:pocketscribe/theme/theme.dart';

import '../../support/fake_notes_api.dart';

class FakeNotesApi extends FakeNotesApiBase {
  NoteDetail? updateReply;
  Object? updateThrows;
  Object? deleteThrows;
  int deletes = 0;
  int reprocesses = 0;
  Map<String, Object?>? lastUpdate;

  @override
  Future<NoteDetail> update(
    int id, {
    String? title,
    String? category,
    List<String>? tags,
    String? cleanedText,
    String? rawTranscript,
    String? summary,
    int? expectedRev,
  }) async {
    lastUpdate = {
      'title': title,
      'category': category,
      'tags': tags,
      'expectedRev': expectedRev,
    };
    if (updateThrows != null) throw updateThrows!;
    return updateReply!;
  }

  @override
  Future<void> delete(int id) async {
    deletes++;
    if (deleteThrows != null) throw deleteThrows!;
  }

  @override
  Future<void> reprocess(int id) async => reprocesses++;
}

NoteDetail _note({
  RecordingKind mode = RecordingKind.meeting,
  String enrichStatus = 'ok',
  String title = 'Quarterly planning',
  List<NoteTopic> topics = const [],
  List<String> open = const [],
  String transcript = 'the raw words as spoken',
  String summary = 'we agreed the budget',
  bool edited = false,
}) => NoteDetail(
  id: 12,
  uid: 'uid-12',
  title: title,
  category: 'work',
  tags: const ['work'],
  cleanedText: 'a tidied quick note',
  rawTranscript: transcript,
  summary: summary,
  topics: topics,
  openItems: open,
  enrichStatus: enrichStatus,
  mode: mode,
  language: 'en',
  durationSeconds: 2284,
  date: DateTime.utc(2026, 9, 3, 14, 20),
  hasAudio: true,
  edited: edited,
  todos: const [],
);

void main() {
  late FakeNotesApi api;

  Future<void> open(WidgetTester tester, NoteDetail note) async {
    api = FakeNotesApi();
    // Torn down first. Pumping a second NoteSheet of the same type reuses the
    // existing State, which keeps the note it was built with — so a test that
    // opens two notes in a row would silently assert twice about the first.
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(
      MaterialApp(
        theme: buildPsTheme(),
        home: Scaffold(
          body: NoteSheet(note: note, api: api),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('renders topics decisions and open items for a meeting', (
    tester,
  ) async {
    await open(
      tester,
      _note(
        topics: const [
          NoteTopic(
            headline: 'Budget',
            discussion: 'We went through the numbers.',
            decisions: ['Approve the Q4 spend'],
          ),
        ],
        open: const ['Who signs the contract'],
      ),
    );

    expect(find.text('Budget'), findsOneWidget);
    expect(find.text('We went through the numbers.'), findsOneWidget);
    // Decisions are kept apart from the discussion because the enrichment
    // prompt is explicit that "consider X" is not a decision. Merging them on
    // screen would undo that distinction.
    expect(find.byKey(const Key('note.decisionsHeading')), findsOneWidget);
    expect(find.text('Approve the Q4 spend'), findsOneWidget);
    expect(find.byKey(const Key('note.openHeading')), findsOneWidget);
    expect(find.text('Who signs the contract'), findsOneWidget);
  });

  testWidgets('quicknotes do not render meeting-only sections', (tester) async {
    // Absent, not empty. An empty "topics" heading on a quick note suggests
    // the model failed to fill in something it was never asked for.
    await open(tester, _note(mode: RecordingKind.quicknote));

    expect(find.byKey(const Key('note.topicsHeading')), findsNothing);
    expect(find.byKey(const Key('note.openHeading')), findsNothing);
    expect(find.byKey(const Key('note.cleanedText')), findsOneWidget);
  });

  testWidgets('draft transcript segment is visually distinct from final', (
    tester,
  ) async {
    // A note only ever holds the final text — the server discards the draft
    // the moment the real transcript lands, precisely so the two cannot be
    // confused. The transcript tab therefore says which one it is showing
    // rather than leaving it to be assumed.
    await open(tester, _note());
    await tester.tap(find.byKey(const Key('note.segment.transcript')));
    await tester.pump();

    expect(find.byKey(const Key('note.finalTranscript')), findsOneWidget);
    expect(find.text('the raw words as spoken'), findsOneWidget);
    expect(
      tester
          .widget<Text>(find.byKey(const Key('note.transcriptProvenance')))
          .data,
      contains('not the live draft'),
    );
    expect(find.byKey(const Key('recording.draftLabel')), findsNothing);
  });

  testWidgets('enrichment failure shows the reason and keeps the transcript', (
    tester,
  ) async {
    await open(tester, _note(enrichStatus: 'no_engine'));

    expect(find.byKey(const Key('note.enrichFailed')), findsOneWidget);
    expect(find.text('No meeting summary'), findsOneWidget);
    expect(
      tester.widget<Text>(find.byKey(const Key('note.enrichReason'))).data,
      contains('No AI model is configured'),
    );
    expect(
      find.text('The transcript is complete and unaffected.'),
      findsOneWidget,
    );

    // And it really is readable.
    await tester.tap(find.byKey(const Key('note.segment.transcript')));
    await tester.pump();
    expect(find.text('the raw words as spoken'), findsOneWidget);
  });

  testWidgets('each enrichment failure gives its own reason', (tester) async {
    // "Could not summarise" tells somebody nothing about what to do next.
    // Whether their server has no model, or the recording was too long, or the
    // model answered with rubbish, are three different next steps.
    final reasons = {
      'no_engine': 'No AI model is configured',
      'too_long': 'longer than the model can summarise',
      'failed': 'did not return a usable summary',
    };
    for (final entry in reasons.entries) {
      await open(tester, _note(enrichStatus: entry.key));
      expect(
        tester.widget<Text>(find.byKey(const Key('note.enrichReason'))).data,
        contains(entry.value),
        reason: entry.key,
      );
    }
  });

  testWidgets('edit is blocked with an explanation when offline', (
    tester,
  ) async {
    // v1 does not queue note edits. The one thing that must not happen is
    // accepting the text and dropping it.
    await open(tester, _note());
    await tester.tap(find.byKey(const Key('note.edit')));
    await tester.pump();

    await tester.enterText(
      find.byKey(const Key('note.titleField')),
      'A better title',
    );
    api.updateThrows = const UnreachableFailure();
    await tester.tap(find.byKey(const Key('note.save')));
    await tester.pump();
    await tester.pump();

    expect(
      tester.widget<Text>(find.byKey(const Key('note.editError'))).data,
      contains('needs a connection'),
    );
    expect(
      find.text('A better title'),
      findsOneWidget,
      reason: 'the typed text is still there to try again with',
    );
  });

  testWidgets('a successful edit sends exactly what was typed', (tester) async {
    await open(tester, _note());
    await tester.tap(find.byKey(const Key('note.edit')));
    await tester.pump();

    await tester.enterText(
      find.byKey(const Key('note.titleField')),
      'A better title',
    );
    api.updateReply = _note(title: 'A better title');
    await tester.tap(find.byKey(const Key('note.save')));
    await tester.pump();
    await tester.pump();

    expect(api.lastUpdate!['title'], 'A better title');
    expect(find.byKey(const Key('note.titleField')), findsNothing);
    expect(find.text('A better title'), findsOneWidget);
  });

  testWidgets('delete asks for confirmation', (tester) async {
    await open(tester, _note());

    await tester.tap(find.byKey(const Key('note.delete')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('note.confirm')), findsOneWidget);

    await tester.tap(find.byKey(const Key('note.confirm.cancel')));
    await tester.pumpAndSettle();
    expect(api.deletes, 0, reason: 'cancelling must not delete anything');

    await tester.tap(find.byKey(const Key('note.delete')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('note.confirm.ok')));
    await tester.pumpAndSettle();
    expect(api.deletes, 1);
  });

  testWidgets('re-running warns about hand edits only when there are some', (
    tester,
  ) async {
    // Warning about losing edits on a note nobody has edited trains people to
    // dismiss the dialog without reading it.
    await open(tester, _note(edited: false));
    await tester.tap(find.byKey(const Key('note.rerun')));
    await tester.pumpAndSettle();
    expect(find.textContaining('transcript edits are kept'), findsOneWidget);
    expect(find.textContaining('note to-dos will be replaced'), findsOneWidget);
    await tester.tap(find.byKey(const Key('note.confirm.cancel')));
    await tester.pumpAndSettle();

    await open(tester, _note(edited: true));
    await tester.tap(find.byKey(const Key('note.rerun')));
    await tester.pumpAndSettle();
    expect(find.textContaining('transcript edits are kept'), findsOneWidget);
  });

  testWidgets(
    'BUG-005 optimistic delete closes sheet immediately without waiting for api.delete',
    (tester) async {
      api = FakeNotesApi();
      var triggered = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildPsTheme(),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () {
                  showModalBottomSheet<void>(
                    context: context,
                    isScrollControlled: true,
                    builder: (_) => NoteSheet(
                      note: _note(),
                      api: api,
                      onOptimisticDelete: () => triggered++,
                    ),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('note.delete')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('note.confirm.ok')));
      await tester.pumpAndSettle();

      expect(triggered, 1);
      expect(api.deletes, 0, reason: 'caller runs background delete');
      expect(find.byType(NoteSheet), findsNothing);
    },
  );

  testWidgets('BUG-005 standalone delete treats 404 as already deleted', (
    tester,
  ) async {
    api = FakeNotesApi()
      ..deleteThrows = const ServerFailure.withStatus(404, 'Not found');
    var deletedCalled = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildPsTheme(),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () {
                showModalBottomSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  builder: (_) => NoteSheet(
                    note: _note(),
                    api: api,
                    onDeleted: () => deletedCalled++,
                  ),
                );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('note.delete')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('note.confirm.ok')));
    await tester.pumpAndSettle();

    expect(api.deletes, 1);
    expect(deletedCalled, 1);
    expect(find.byType(NoteSheet), findsNothing);
  });

  testWidgets('BL-018-T05 pins the title and close button and guards discard', (
    tester,
  ) async {
    api = FakeNotesApi();
    final note = _note(
      summary: List.filled(
        80,
        'A long line of the meeting summary that should scroll.',
      ).join('\n'),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: buildPsTheme(),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () {
                showModalBottomSheet<void>(
                  context: context,
                  isScrollControlled: true,
                  backgroundColor: Colors.transparent,
                  builder: (_) => NoteSheet(note: note, api: api),
                );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    final closeSize = tester.getSize(find.byKey(const Key('note.close')));
    expect(closeSize.width, greaterThanOrEqualTo(48));
    expect(closeSize.height, greaterThanOrEqualTo(48));
    expect(find.text('Quarterly planning'), findsOneWidget);
    expect(find.text('meeting'), findsWidgets);

    await tester.scrollUntilVisible(
      find.byKey(const Key('note.delete')),
      400,
      scrollable: find.descendant(
        of: find.byType(ListView),
        matching: find.byType(Scrollable),
      ),
    );
    expect(find.byKey(const Key('note.title')).hitTestable(), findsOneWidget);
    expect(find.byKey(const Key('note.close')).hitTestable(), findsOneWidget);
    expect(find.byKey(const Key('note.delete')).hitTestable(), findsOneWidget);
    expect(find.byKey(const Key('note.meta')).hitTestable(), findsNothing);

    await tester.tap(find.byKey(const Key('note.close')));
    await tester.pumpAndSettle();
    expect(find.byType(NoteSheet), findsNothing);
  });

  testWidgets(
    'BL-018-T05 tapping close asks before discarding an unsaved edit',
    (tester) async {
      api = FakeNotesApi();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildPsTheme(),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () {
                  showModalBottomSheet<void>(
                    context: context,
                    isScrollControlled: true,
                    backgroundColor: Colors.transparent,
                    builder: (_) => NoteSheet(note: _note(), api: api),
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const Key('note.edit')));
      await tester.tap(find.byKey(const Key('note.edit')));
      await tester.pump();
      await tester.enterText(
        find.byKey(const Key('note.titleField')),
        'Changed title',
      );
      await tester.pump();
      await tester.tap(find.byKey(const Key('note.close')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('note.discard')), findsOneWidget);
      expect(find.text('Discard unsaved changes?'), findsOneWidget);
      expect(find.text('Edit note'), findsOneWidget);
      expect(find.byType(NoteSheet), findsOneWidget);
    },
  );

  testWidgets(
    'BL-019-T05 NoteSheet edit-mode title field spans the sheet body',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(800, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await open(tester, _note());
      await tester.tap(find.byKey(const Key('note.edit')));
      await tester.pump();

      final field = tester.getRect(find.byKey(const Key('note.titleField')));
      final sheet = tester.getRect(find.byType(NoteSheet));
      expect(field.width, greaterThan(sheet.width * 0.9));
      expect(field.left - sheet.left, lessThan(32));
      expect(sheet.right - field.right, lessThan(32));
    },
  );
}
