import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketscribe/api/failures.dart';
import 'package:pocketscribe/api/notes_api.dart';

import '../../support/fake_notes_api.dart';

import 'package:pocketscribe/db/database.dart';
import 'package:pocketscribe/db/tables.dart';
import 'package:pocketscribe/features/library/library_controller.dart';
import 'package:pocketscribe/features/library/library_screen.dart';
import 'package:pocketscribe/theme/theme.dart';
import 'package:pocketscribe/theme/tokens.dart';

/// A server the test answers for, recording exactly what it was asked.
class FakeNotesApi extends FakeNotesApiBase {
  List<NoteCard> reply = const [];
  Object? throws;

  /// Completed by the test, to keep a response open. Without it every answer
  /// lands before the first frame is built, and "this is not shown yet" is not
  /// a claim any assertion can check.
  Completer<void>? hold;

  /// Every call, in order. The debounce tests assert on the *count*, so this
  /// has to be append-only rather than a "last query" field.
  final List<Map<String, Object?>> calls = [];

  @override
  Future<List<NoteCard>> list({
    String? query,
    NoteFilter filter = NoteFilter.all,
    String? tag,
    bool hasOpenTodos = false,
    NoteSort sort = NoteSort.newest,
  }) async {
    calls.add({
      'query': query,
      'filter': filter,
      'tag': tag,
      'hasOpenTodos': hasOpenTodos,
      'sort': sort,
    });
    final answer = reply;
    final failure = throws;
    final gate = hold;
    if (gate != null) await gate.future;
    if (failure != null) throw failure;
    return answer;
  }
}

NoteCard _note({
  int id = 1,
  String title = 'Quarterly report',
  String category = 'work',
  List<String> tags = const ['work'],
  RecordingKind mode = RecordingKind.quicknote,
  bool unread = false,
  int openTodos = 0,
  DateTime? date,
  bool undated = false,
  int durationSeconds = 95,
}) => NoteCard(
  id: id,
  uid: 'uid-$id',
  title: title,
  category: category,
  tags: tags,
  mode: mode,
  date: undated ? null : (date ?? DateTime.utc(2026, 9, 3, 12)),
  durationSeconds: durationSeconds,
  unread: unread,
  openTodoCount: openTodos,
  snippet: 'a snippet',
  enrichStatus: 'ok',
);

void main() {
  late PsDatabase db;
  late FakeNotesApi api;
  late LibraryController controller;

  /// Built in the test body rather than `setUp`: objects made there live
  /// outside the zone `testWidgets` creates, and their futures are driven by a
  /// zone `tester.pump` never advances.
  Future<void> boot(
    WidgetTester tester, {
    List<NoteCard> notes = const [],
    Duration debounce = const Duration(milliseconds: 300),
    VoidCallback? onOpenTodos,
    void Function(LocalRecording recording)? onOpenPending,
    DateTime? today,
  }) async {
    db = PsDatabase.memory();
    api = FakeNotesApi()..reply = notes;
    controller = LibraryController(
      api: api,
      outbox: db.localRecordingsDao,
      debounce: debounce,
    );
    addTearDown(() async {
      controller.dispose();
      await db.close();
    });
    controller.start();

    await tester.pumpWidget(
      MaterialApp(
        theme: buildPsTheme(),
        home: LibraryScreen(
          controller: controller,
          onOpenTodos: onOpenTodos,
          onOpenPending: onOpenPending,
          today: today,
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  /// Puts a row in the outbox the way the capture controller would.
  Future<void> queue(
    String uid, {
    RecordingMode mode = RecordingMode.quicknote,
    RecordingState state = RecordingState.queued,
    DateTime? startedAt,
    String? lastError,
  }) async {
    await db.localRecordingsDao.enqueue(
      LocalRecordingsCompanion.insert(
        uid: uid,
        mode: mode,
        startedAt: startedAt ?? DateTime.utc(2026, 9, 3, 12),
        filePath: '/tmp/$uid.pcm',
        durationS: const Value(95),
        consentAt: Value(
          mode == RecordingMode.meeting ? DateTime.utc(2026, 9, 3, 12) : null,
        ),
      ),
    );
    if (state != RecordingState.queued || lastError != null) {
      await (db.update(
        db.localRecordings,
      )..where((r) => r.uid.equals(uid))).write(
        LocalRecordingsCompanion(
          state: Value(state),
          lastError: Value(lastError),
        ),
      );
    }
  }

  testWidgets('empty state teaches the gesture', (tester) async {
    // Day one is the only screen most people judge the app on, and nothing
    // else tells them that holding records and tapping starts a meeting.
    await boot(tester);

    expect(find.text('nothing here yet'), findsOneWidget);
    expect(
      find.text('Your library fills itself. You only have to talk.'),
      findsOneWidget,
    );
    expect(find.byKey(const Key('library.empty.record')), findsOneWidget);
    expect(find.text('~20 sec is plenty'), findsOneWidget);
    expect(
      find.textContaining('Pair your ESP32'),
      findsOneWidget,
      reason: 'the hardware is the product; day one has to mention it',
    );
  });

  testWidgets('an empty search says so instead of teaching the gesture', (
    tester,
  ) async {
    // Showing "your library fills itself" to somebody with a typo in the
    // search box is absurd, and hides the fact that a filter is on.
    await boot(tester, notes: [_note()]);
    api.reply = const [];
    await tester.enterText(find.byKey(const Key('library.search')), 'zzz');
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();

    expect(find.text('nothing matches'), findsOneWidget);
    expect(find.byKey(const Key('library.empty.record')), findsNothing);
  });

  testWidgets('pending rows render inline with a pending chip', (tester) async {
    await boot(tester, notes: [_note()]);
    await queue('uid-pending');
    await tester.pump();
    await tester.pump();

    expect(
      find.byKey(const Key('library.pending.uid-pending')),
      findsOneWidget,
    );
    expect(find.text('pending'), findsOneWidget);
    expect(
      find.text('waiting to upload · the audio is safe on this phone'),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('library.note.1')),
      findsOneWidget,
      reason: 'the pending row sits in the list, not instead of it',
    );
  });

  testWidgets('no global offline banner is shown', (tester) async {
    // The design is explicit: a queued recording is a row where its note will
    // be. A bar across the top says the app is broken; the row says the audio
    // is safe, which is the true thing.
    await boot(tester, notes: [_note()]);
    await queue('uid-pending');
    await tester.pump();
    await tester.pump();

    for (final wording in [
      'You are offline',
      'No connection',
      'Offline',
      'No internet connection',
    ]) {
      expect(find.text(wording), findsNothing, reason: wording);
    }
    expect(find.byKey(const Key('library.staleNotice')), findsNothing);
  });

  testWidgets('a failed upload never claims the recording was lost', (
    tester,
  ) async {
    // The upload worker does not delete audio on failure — the file is still
    // on the phone. Saying anything else would be false as well as alarming.
    await boot(tester);
    await queue(
      'uid-failed',
      state: RecordingState.failed,
      lastError: 'this phone is no longer paired with the server',
    );
    await tester.pump();
    await tester.pump();

    expect(find.textContaining('lost'), findsNothing);
    expect(
      find.text('not sent · this phone is no longer paired with the server'),
      findsOneWidget,
      reason: 'the row stores why, and the row is where somebody looks',
    );
    expect(
      find.textContaining('will retry'),
      findsNothing,
      reason: 'a recording the worker has given up on is not retried',
    );
  });

  testWidgets('a pending recording can be opened', (tester) async {
    // MA-22. Before this the row was a container: the library said "queued"
    // and there was no way to find out what the audio behind it held.
    LocalRecording? opened;
    await boot(tester, onOpenPending: (row) => opened = row);
    await queue('uid-pending');
    await tester.pump();
    await tester.pump();

    await tester.tap(find.byKey(const Key('library.pending.uid-pending')));
    await tester.pumpAndSettle();

    expect(opened, isNotNull);
    expect(opened!.uid, 'uid-pending');
  });

  testWidgets('a retrying upload says what went wrong last time', (
    tester,
  ) async {
    // "Waiting for network" for a certificate the phone will not trust, or a
    // server that answered 500, sends somebody to look at their Wi-Fi for a
    // fault that was never there.
    await boot(tester);
    await queue(
      'uid-retry',
      state: RecordingState.retryPending,
      lastError: 'The server had a problem handling that.',
    );
    await tester.pump();
    await tester.pump();

    expect(
      find.text('The server had a problem handling that. · will retry'),
      findsOneWidget,
    );
    expect(find.text('retrying'), findsOneWidget);
  });

  testWidgets('an uploaded recording says the server has it', (tester) async {
    await boot(tester);
    await queue('uid-processing', state: RecordingState.processing);
    await tester.pump();
    await tester.pump();

    expect(find.text('uploaded · the server is writing it up'), findsOneWidget);
  });

  testWidgets('a confirmed recording stops showing as pending', (tester) async {
    // Otherwise every recording appears twice — once as its outbox row and
    // once as the note it became — for as long as the row lingers.
    await boot(tester, notes: [_note()]);
    await queue('uid-done', state: RecordingState.done);
    await tester.pump();
    await tester.pump();

    expect(find.byKey(const Key('library.pending.uid-done')), findsNothing);
  });

  testWidgets('queued count appears in the app bar only when the outbox is '
      'non-empty', (tester) async {
    await boot(tester, notes: [_note()]);
    expect(
      find.byKey(const Key('library.queuedCount')),
      findsNothing,
      reason: '"0 queued" is a permanent reminder of nothing',
    );

    await queue('uid-a');
    await tester.pump();
    await tester.pump();
    expect(find.text('1 queued'), findsOneWidget);

    await queue('uid-b');
    await tester.pump();
    await tester.pump();
    expect(find.text('2 queued'), findsOneWidget);
  });

  testWidgets('unread notes show an accent dot', (tester) async {
    await boot(
      tester,
      notes: [_note(id: 1, unread: true), _note(id: 2, unread: false)],
    );

    expect(find.byKey(const Key('library.note.1.unread')), findsOneWidget);
    expect(find.byKey(const Key('library.note.2.unread')), findsNothing);

    final dot = tester.widget<Container>(
      find.byKey(const Key('library.note.1.unread')),
    );
    expect(
      (dot.decoration as BoxDecoration).color,
      PsColors.accent,
      reason: 'the dot is the accent, which is what makes it scannable',
    );
  });

  testWidgets('the other tag pills survive selecting one', (tester) async {
    // The server filters, so a tag-filtered answer contains only notes
    // carrying that tag. Pills built from the visible list therefore collapse
    // to the one already selected, and there is no way to switch tags — only
    // to clear and start again.
    await boot(
      tester,
      notes: [
        _note(id: 1, tags: const ['work']),
        _note(id: 2, tags: const ['family']),
      ],
    );
    expect(find.byKey(const Key('library.pill.tag.work')), findsOneWidget);
    expect(find.byKey(const Key('library.pill.tag.family')), findsOneWidget);

    // What the server would now return for tag=work.
    api.reply = [
      _note(id: 1, tags: const ['work']),
    ];
    await tester.tap(find.byKey(const Key('library.pill.tag.work')));
    await tester.pump();
    await tester.pump();

    expect(api.calls.last['tag'], 'work');
    expect(
      find.byKey(const Key('library.pill.tag.family')),
      findsOneWidget,
      reason: 'switching to another tag has to stay possible',
    );
  });

  testWidgets('the empty state does not flash before the first answer', (
    tester,
  ) async {
    // Day one is the screen people judge the app on, and content that appears
    // and is then replaced reads as data that was there and vanished.
    db = PsDatabase.memory();
    // Held open, so the first frames are genuinely built before any answer
    // exists — which is the only state this test is about.
    final gate = Completer<void>();
    api = FakeNotesApi()
      ..reply = [_note()]
      ..hold = gate;
    controller = LibraryController(api: api, outbox: db.localRecordingsDao);
    addTearDown(() async {
      controller.dispose();
      await db.close();
    });
    controller.start();

    await tester.pumpWidget(
      MaterialApp(
        theme: buildPsTheme(),
        home: LibraryScreen(controller: controller),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(
      find.text('nothing here yet'),
      findsNothing,
      reason: 'no answer has arrived; "empty" is not yet known to be true',
    );

    gate.complete();
    api.hold = null;
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const Key('library.note.1')), findsOneWidget);
  });

  testWidgets('a failed recording is not counted as queued', (tester) async {
    // It is still shown in the list — the audio is on the phone. But the badge
    // claims the phone is about to send something, and for a failed row that
    // is not true.
    await boot(tester, notes: [_note()]);
    await queue('uid-ok');
    await queue('uid-failed', state: RecordingState.failed);
    await tester.pump();
    await tester.pump();

    expect(find.text('1 queued'), findsOneWidget);
    expect(
      find.byKey(const Key('library.pending.uid-failed')),
      findsOneWidget,
      reason: 'still visible, just not counted as on its way',
    );
  });

  testWidgets('search debounces and queries the API once', (tester) async {
    // Every keystroke searching every transcript this account owns is one
    // query per character typed on a phone keyboard.
    await boot(tester, notes: [_note()]);
    final before = api.calls.length;

    final field = find.byKey(const Key('library.search'));
    await tester.enterText(field, 'q');
    await tester.pump(const Duration(milliseconds: 50));
    await tester.enterText(field, 'qu');
    await tester.pump(const Duration(milliseconds: 50));
    await tester.enterText(field, 'quarter');
    await tester.pump(const Duration(milliseconds: 50));
    expect(
      api.calls.length,
      before,
      reason: 'nothing goes out while the user is still typing',
    );

    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();

    expect(api.calls.length, before + 1);
    expect(api.calls.last['query'], 'quarter');
  });

  testWidgets('swiping left moves to to-dos', (tester) async {
    var toTodos = 0;
    await boot(tester, notes: [_note()], onOpenTodos: () => toTodos++);

    await tester.fling(
      find.byKey(const Key('library.note.1')),
      const Offset(-300, 0),
      1200,
    );
    await tester.pumpAndSettle();

    expect(toTodos, 1);
  });

  testWidgets('a small horizontal nudge does not change screens', (
    tester,
  ) async {
    // A low velocity threshold turns every imprecise scroll into a screen
    // change, which is worse than the swipe not working at all.
    var toTodos = 0;
    await boot(tester, notes: [_note()], onOpenTodos: () => toTodos++);

    await tester.fling(
      find.byKey(const Key('library.note.1')),
      const Offset(-20, 0),
      50,
    );
    await tester.pumpAndSettle();

    expect(toTodos, 0);
  });

  testWidgets('the segmented control asks the server for one mode', (
    tester,
  ) async {
    await boot(tester, notes: [_note()]);
    await tester.tap(find.byKey(const Key('library.segment.meeting')));
    await tester.pump();
    await tester.pump();

    expect(api.calls.last['filter'], NoteFilter.meeting);
  });

  testWidgets('unread first is a sort, not a client-side shuffle', (
    tester,
  ) async {
    // The server sorts stably, so newest-first survives within each group.
    // Re-sorting here would scramble the order it was toggled on top of.
    await boot(tester, notes: [_note()]);
    await tester.tap(find.byKey(const Key('library.pill.unread')));
    await tester.pump();
    await tester.pump();

    expect(api.calls.last['sort'], NoteSort.unreadFirst);
  });

  testWidgets('a failed refresh keeps the notes already on screen', (
    tester,
  ) async {
    // A dropped connection is a stale list, not deleted data.
    await boot(tester, notes: [_note(title: 'Quarterly report')]);
    expect(find.text('Quarterly report'), findsOneWidget);

    api.throws = const UnreachableFailure();
    await controller.refresh();
    await tester.pump();

    expect(find.text('Quarterly report'), findsOneWidget);
    expect(find.byKey(const Key('library.staleNotice')), findsOneWidget);
  });

  testWidgets('count tiles split notes from meetings', (tester) async {
    await boot(
      tester,
      notes: [
        _note(id: 1),
        _note(id: 2),
        _note(id: 3, mode: RecordingKind.meeting),
      ],
    );

    final notes = tester.widget<Container>(
      find.descendant(
        of: find.byKey(const Key('library.count.notes')),
        matching: find.byType(Container),
      ),
    );
    expect(notes, isNotNull);
    expect(find.text('2'), findsOneWidget);
    expect(find.text('1'), findsOneWidget);
  });

  testWidgets('BL-015-T05 the library header reads AI PocketScribe', (
    tester,
  ) async {
    await boot(tester);
    expect(find.text('AI PocketScribe'), findsOneWidget);
    expect(find.text('PocketScribe'), findsNothing);
  });

  group('relativeLabel', () {
    final now = DateTime.utc(2026, 9, 4, 12);

    test('reads the way somebody skimming a list would want', () {
      expect(
        relativeLabel(now.subtract(const Duration(seconds: 20)), now: now),
        'just now',
      );
      expect(
        relativeLabel(now.subtract(const Duration(minutes: 5)), now: now),
        '5 min ago',
      );
      expect(
        relativeLabel(now.subtract(const Duration(hours: 1)), now: now),
        '1 hour ago',
      );
      expect(
        relativeLabel(now.subtract(const Duration(hours: 5)), now: now),
        '5 hours ago',
      );
      expect(
        relativeLabel(now.subtract(const Duration(days: 1)), now: now),
        '1 day ago',
      );
      expect(
        relativeLabel(now.subtract(const Duration(days: 3)), now: now),
        '3 days ago',
      );
    });

    test('falls back to a date once relative stops being useful', () {
      expect(relativeLabel(DateTime.utc(2026, 7, 2), now: now), '2026-07-02');
    });

    test('a clock skew does not produce a negative age', () {
      // The server stamps the date and the phone reads it. The two clocks
      // disagree, and "-1 min ago" is nonsense on a note that just arrived.
      expect(
        relativeLabel(now.add(const Duration(minutes: 3)), now: now),
        'just now',
      );
    });

    test('an unparseable date does not blank the card', () {
      expect(relativeLabel(null, now: now), 'unknown date');
    });
  });

  test('BL-018-T03 day clusters follow the local calendar', () {
    final today = DateTime(2026, 12, 16, 12);
    expect(
      dayClusterLabel(DateTime(2026, 12, 16, 15, 33), today: today),
      'Today, Wednesday, December 16',
    );
    expect(
      dayClusterLabel(DateTime(2026, 12, 15, 19, 40), today: today),
      'Yesterday, Tuesday, December 15',
    );
    expect(
      dayClusterLabel(DateTime(2026, 12, 14, 9), today: today),
      'Monday, December 14',
    );
    expect(
      dayClusterLabel(DateTime(2026, 12, 14, 9), today: today),
      isNot(contains('2026')),
    );
    expect(dayClusterLabel(null, today: today), 'Undated');
    expect(noteTimeOfDay(null), '');
    expect(noteTimeOfDay(DateTime(2026, 12, 16, 15, 33)), '15:33');
    expect(noteTimeOfDay(DateTime(2026, 12, 16, 0, 5)), '00:05');

    // Bucket and clock both come from the same local instant, on any host zone.
    final instant = DateTime.utc(2026, 12, 15, 23, 55);
    final local = instant.toLocal();
    expect(
      noteTimeOfDay(instant),
      '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}',
    );
    final label = dayClusterLabel(
      instant,
      today: DateTime(local.year, local.month, local.day, 12),
    );
    expect(label, startsWith('Today, '));
    expect(label, contains('${local.day}'));

    final grouped = clusterLibraryNotes(
      [
        _note(id: 1, unread: true, date: DateTime(2026, 12, 16, 15, 33)),
        _note(id: 2, date: DateTime(2026, 12, 16, 9, 1)),
        _note(id: 3, date: DateTime(2026, 12, 15, 19, 40)),
        _note(id: 4, undated: true),
      ],
      today: today,
      unreadFirst: true,
    );
    expect(grouped.map((group) => group.label).toList(), [
      'Unread',
      'Today, Wednesday, December 16',
      'Yesterday, Tuesday, December 15',
      'Undated',
    ]);
    expect(grouped.first.notes.map((note) => note.id), [1]);
    expect(grouped[1].notes.map((note) => note.id), [2]);
    expect(grouped[1].headerKey, '2026-12-16');
    expect(grouped.last.headerKey, 'undated');
  });

  testWidgets(
    'BL-018-T04 day headers, unread group, and time of day on cards',
    (tester) async {
      tester.view.physicalSize = const Size(900, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final today = DateTime(2026, 12, 16, 12);
      await boot(
        tester,
        today: today,
        notes: [
          _note(
            id: 1,
            title: 'Afternoon thought',
            unread: true,
            date: DateTime(2026, 12, 16, 15, 33),
            durationSeconds: 412,
          ),
          _note(
            id: 2,
            title: 'Yesterday meeting',
            date: DateTime(2026, 12, 15, 19, 40),
            durationSeconds: 412,
          ),
        ],
      );
      await queue('uid-pending');
      await tester.pump();
      await tester.pump();

      expect(find.text('15:33'), findsOneWidget);
      expect(find.text('19:40'), findsOneWidget);
      expect(find.text('06:52'), findsNothing);
      expect(find.text('6:52'), findsNothing);
      expect(
        tester
            .getTopLeft(find.byKey(const Key('library.pending.uid-pending')))
            .dy,
        lessThan(
          tester.getTopLeft(find.text('Today, Wednesday, December 16')).dy,
        ),
      );

      await tester.tap(find.byKey(const Key('library.pill.unread')));
      await tester.pump();
      await tester.pump();

      expect(find.text('Unread'), findsOneWidget);
      expect(find.text('Yesterday, Tuesday, December 15'), findsOneWidget);
      expect(find.text('Today, Wednesday, December 16'), findsNothing);
      expect(
        tester.getTopLeft(find.byKey(const Key('library.dayHeader.unread'))).dy,
        lessThan(
          tester
              .getTopLeft(find.byKey(const Key('library.dayHeader.2026-12-15')))
              .dy,
        ),
      );
      expect(find.text('15:33'), findsOneWidget);
    },
  );
}
