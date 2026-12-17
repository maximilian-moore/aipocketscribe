import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketscribe/api/failures.dart';
import 'package:pocketscribe/api/notes_api.dart';

import '../../support/fake_notes_api.dart';

import 'package:pocketscribe/audio/recorder.dart';
import 'package:pocketscribe/capture/capture_controller.dart';
import 'package:pocketscribe/db/database.dart';
import 'package:pocketscribe/settings/app_settings.dart';
import 'package:pocketscribe/features/library/library_controller.dart';
import 'package:pocketscribe/features/library/library_providers.dart';
import 'package:pocketscribe/features/library/library_screen.dart';
import 'package:pocketscribe/api/credentials.dart';
import 'package:pocketscribe/api/device_api.dart';
import 'package:pocketscribe/api/recordings_api.dart';
import 'package:pocketscribe/api/todos_api.dart';
import 'package:pocketscribe/features/account/account_screen.dart';
import 'package:pocketscribe/features/auth/signin_controller.dart';
import 'package:pocketscribe/features/account/sign_out.dart';
import 'package:pocketscribe/features/todos/todos_controller.dart';
import 'package:pocketscribe/features/record/processing_screen.dart';
import 'package:pocketscribe/features/record/recording_screen.dart';
import 'package:pocketscribe/features/todos/todos_screen.dart';
import 'package:pocketscribe/features/library/home_shell.dart';
import 'package:pocketscribe/features/record/record_providers.dart';
import 'package:pocketscribe/api/audio_api.dart';
import 'package:pocketscribe/db/tables.dart';
import 'package:pocketscribe/sync/sync_service.dart';
import 'package:pocketscribe/sync/upload_worker.dart';
import 'package:pocketscribe/theme/tokens.dart';

/// The navigation shell (design brief §4).
///
/// Its job is that every screen built so far can actually be reached. Until
/// MA-13 nothing routed to the record gesture, the recording screen or the
/// processing screen — they compiled, passed their tests, and no user could
/// have opened any of them.
/// Answers the draft poller with nothing. The recording screen polls the
/// moment it appears, and an unanswered request outlives the test.
class _StubRecordingsApi implements RecordingsApi {
  @override
  Future<DraftTranscript> draft(String uid) async => DraftTranscript.empty;

  @override
  Future<RecordingProgress> progress(String uid) async =>
      RecordingProgress.fromJson(const {});
}

/// Answers the to-do list with nothing.
class _StubTodosApi implements TodosApi {
  @override
  Future<List<TodoItem>> list({
    TodoFilter filter = TodoFilter.bySource,
  }) async => const [];

  @override
  Future<TodoItem> create({
    required String text,
    DateTime? dueDate,
    List<int>? categoryIds,
  }) => throw UnimplementedError();

  @override
  Future<TodoItem> setDone(TodoItem todo, {required bool done}) =>
      throw UnimplementedError();

  @override
  Future<TodoItem> setDueDate(TodoItem todo, DateTime? due) =>
      throw UnimplementedError();

  @override
  Future<TodoItem> setText(TodoItem todo, String text) =>
      throw UnimplementedError();

  @override
  Future<List<TodoCategory>> listCategories() async => const [];

  @override
  Future<TodoCategory> createCategory(
    String name, {
    String colorKey = 'slate',
  }) => throw UnimplementedError();

  @override
  Future<TodoCategory> updateCategory(
    int id, {
    String? name,
    String? colorKey,
  }) => throw UnimplementedError();

  @override
  Future<void> deleteCategory(int id) => throw UnimplementedError();

  @override
  Future<TodoItem> setCategories(TodoItem todo, List<int> categoryIds) =>
      throw UnimplementedError();

  @override
  Future<int> backfillCategories() => throw UnimplementedError();

  @override
  Future<void> delete(int id) async {}
}

/// Reports no paired devices, without a network.
class _StubDeviceApi implements DeviceApi {
  @override
  Future<List<PsDevice>> list() async => const [];

  @override
  noSuchMethod(Invocation invocation) =>
      throw UnimplementedError(invocation.memberName.toString());
}

class _StubNotesApi extends FakeNotesApiBase {
  List<NoteCard> notes = const [];
  NoteDetail? noteDetail;
  Completer<void>? deleteHold;
  Object? deleteThrows;
  int deleteCalls = 0;

  @override
  Future<List<NoteCard>> list({
    String? query,
    NoteFilter filter = NoteFilter.all,
    String? tag,
    bool hasOpenTodos = false,
    NoteSort sort = NoteSort.newest,
  }) async => notes;

  @override
  Future<NoteDetail> detail(int id) async => noteDetail!;

  @override
  Future<void> markRead(int id) async {}

  @override
  Future<void> delete(int id) async {
    deleteCalls++;
    final gate = deleteHold;
    if (gate != null) await gate.future;
    final failure = deleteThrows;
    if (failure != null) throw failure;
    notes = [
      for (final n in notes)
        if (n.id != id) n,
    ];
  }
}

/// A recorder that stays quiet but reports itself live, so the capture machine
/// can be driven without a microphone.
class StubRecorder implements Recorder {
  StubRecorder({this.permitted = true});

  final _frames = StreamController<Uint8List>.broadcast();
  bool _live = false;
  String? path;

  /// Whether the user has allowed the microphone. False is a fresh install
  /// where nothing has asked yet.
  final bool permitted;

  /// How many times the permission was asked for, so the shell's one-per-
  /// launch prompt can be checked.
  int permissionChecks = 0;

  @override
  Stream<Uint8List> get frames => _frames.stream;
  @override
  bool get isRecording => _live;
  @override
  int get bytesWritten => 32000;

  @override
  CaptureDiagnostics get diagnostics => CaptureDiagnostics.none;
  @override
  Future<bool> hasPermission() async {
    permissionChecks++;
    return permitted;
  }

  @override
  Future<void> start(String filePath) async {
    // A denial is Android refusing to open the microphone, not merely a query
    // answering no — see the note on the same stub in
    // capture/capture_controller_test.dart.
    if (!permitted) throw StateError('AudioRecord: permission denied');
    path = filePath;
    _live = true;
  }

  @override
  Future<String?> stop() async {
    _live = false;
    return path;
  }

  @override
  Future<void> pause() async => _live = false;
  @override
  Future<void> resume() async => _live = true;
  @override
  Future<void> cancel() async {
    _live = false;
    path = null;
  }

  @override
  Future<void> dispose() async => _frames.close();

  /// One frame of alternating-sign PCM16 at [level] of full scale.
  void emit(double level) {
    const samples = 320;
    final amplitude = (level.clamp(0, 1) * 32767).round();
    final bytes = Uint8List(samples * 2);
    final view = ByteData.view(bytes.buffer);
    for (var i = 0; i < samples; i++) {
      view.setInt16(i * 2, i.isEven ? amplitude : -amplitude, Endian.little);
    }
    _frames.add(bytes);
  }
}

/// Records what the shell asks of the sync service, and nothing else.
class _FakeSync implements SyncService {
  SyncService? deletions;
  int kicks = 0;

  @override
  Future<void> deletePending(String uid, {required bool cancelOnServer}) =>
      deletions!.deletePending(uid, cancelOnServer: cancelOnServer);

  @override
  Future<void> kick() async => kicks++;

  @override
  noSuchMethod(Invocation invocation) => null;
}

class _IdleWorker implements UploadWorker {
  @override
  noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  late PsDatabase db;
  late CaptureController capture;

  late StubRecorder recorder;

  Future<void> boot(
    WidgetTester tester, {
    bool microphone = true,
    DateTime Function()? now,
    // MA-26 made tap-and-choose the default, so a test of the hold gesture has
    // to ask for it — the same way a user now does.
    bool simpleControls = true,
    SyncService? sync,
    LocalAudio? localAudio,
    NotesApi? notesApi,
  }) async {
    final effectiveNotesApi = notesApi ?? _StubNotesApi();
    db = PsDatabase.memory();
    recorder = StubRecorder(permitted: microphone);
    capture = CaptureController(
      recorder: recorder,
      outbox: db.localRecordingsDao,
      newUid: () => 'uid-1',
      pathFor: (uid) => '/tmp/$uid.pcm',
      // A widget test advances timers on a fake clock while `DateTime.now()`
      // keeps real time, so a gesture whose length decides its outcome needs
      // a clock the test can move too.
      now: now,
    );
    addTearDown(() async {
      capture.dispose();
      await db.close();
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          captureControllerProvider.overrideWithValue(capture),
          recordingsApiProvider.overrideWith(
            (ref, origin) => _StubRecordingsApi(),
          ),
          todosControllerProvider.overrideWith(
            (ref, origin) => TodosController(api: _StubTodosApi()),
          ),
          deviceApiProvider.overrideWith((ref, origin) => _StubDeviceApi()),
          // No shared preferences plugin in a widget test, and no server for
          // the worker to reach either — the shell only has to survive both
          // being absent.
          installIdProvider.overrideWith((ref) async => 'phone-test'),
          syncServiceProvider.overrideWith((ref, origin) => sync),
          if (localAudio != null)
            localAudioProvider.overrideWithValue(localAudio),
          // The account screen reads the signed-in identity, which pulls in
          // the sign-in controller and everything it is built from.
          credentialStoreProvider.overrideWithValue(InMemoryCredentialStore()),
          settingsStoreProvider.overrideWithValue(
            InMemorySettingsStore(simple: simpleControls),
          ),
          clientFactoryProvider.overrideWithValue(
            (origin) => throw UnimplementedError('no network in this test'),
          ),
          signOutProvider.overrideWith(
            (ref, origin) => SignOut(
              revokeDevice: () async {},
              endSession: () async {},
              credentials: InMemoryCredentialStore(),
              database: db,
              // A path that does not exist: the wipe checks first and
              // returns, which keeps real dart:io out of a widget test's
              // fake-async zone. What the wipe does to a directory that *does*
              // exist is covered in account_screen_test.dart, where the plain
              // `test()` harness can await real I/O.
              recordingsDir: Directory('/nonexistent/ps-shell-test'),
            ),
          ),
          notesApiProvider.overrideWith((ref, origin) => effectiveNotesApi),
          audioApiProvider.overrideWith((ref, origin) => null),
          libraryControllerProvider.overrideWith(
            (ref, origin) => LibraryController(
              api: effectiveNotesApi,
              outbox: db.localRecordingsDao,
              cache: db.libraryCacheDao,
            )..start(),
          ),
        ],
        child: const MaterialApp(
          home: HomeShell(origin: 'https://example.test'),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  testWidgets('the record button is on screen, between the two tabs', (
    tester,
  ) async {
    // Until this shell existed, nothing in the app routed to the record
    // gesture: it compiled, passed its own tests, and no user could reach it.
    await boot(tester);

    expect(find.byKey(const Key('shell.record')), findsOneWidget);
    expect(find.byKey(const Key('shell.tab.library')), findsOneWidget);
    expect(find.byKey(const Key('shell.tab.todos')), findsOneWidget);
    expect(find.byType(LibraryScreen), findsOneWidget);
  });

  testWidgets('the to-dos tab moves to to-dos and back', (tester) async {
    // Tappable as well as swipeable: a screen only reachable by gesture is a
    // screen some people never reach.
    await boot(tester);

    await tester.tap(find.byKey(const Key('shell.tab.todos')));
    await tester.pumpAndSettle();
    expect(find.byType(TodosScreen), findsOneWidget);

    await tester.tap(find.byKey(const Key('shell.tab.library')));
    await tester.pumpAndSettle();
    expect(find.byType(LibraryScreen), findsOneWidget);
  });

  testWidgets('a live capture opens the recording screen', (tester) async {
    // Driven off the controller's state rather than off a tap handler, so
    // every path that starts a recording lands here — including MA-17's
    // accessible button, which does not exist yet.
    await boot(tester);
    expect(find.byType(RecordingScreen), findsNothing);

    await capture.pressDown();
    await capture.release();
    await capture.consentAgreed();
    await tester.pump();
    await tester.pumpAndSettle();

    expect(find.byType(RecordingScreen), findsOneWidget);
  });

  /// A meeting, started through the consent dialog rather than around it.
  ///
  /// Driving the controller straight to `consentAgreed()` leaves the dialog
  /// `RecordAction` has already put on screen — and its modal barrier over
  /// everything underneath, which a later tap then lands on instead of the
  /// widget it was aimed at.
  Future<void> startMeeting(WidgetTester tester) async {
    await capture.pressDown();
    await capture.release();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('consent.agree')));
    await tester.pumpAndSettle();
  }

  testWidgets('a fresh install taps to record and gets the full screen', (
    tester,
  ) async {
    // MA-26. The default is tap-and-choose, and a quick note started that way
    // reaches the same screen a meeting does — which is where the timer and
    // the level meter are. A held quick note had neither, and that is what the
    // user could not see.
    await boot(tester);
    await tester.pump();

    expect(
      find.byKey(const Key('record.slideToCancel')),
      findsNothing,
      reason: 'no gesture surface: the default is a tap',
    );

    await capture.startQuickNote();
    await tester.pumpAndSettle();

    expect(find.byType(RecordingScreen), findsOneWidget);
  });

  testWidgets('a recording left running is never invisible', (tester) async {
    // A meeting runs hands-free and Android's back gesture pops the recording
    // screen, so without the pill the app can be capturing a room with nothing
    // on screen saying so.
    await boot(tester);
    await startMeeting(tester);
    expect(find.byType(RecordingScreen), findsOneWidget);

    // Back out of the recording screen, the way the system gesture does.
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    navigator.pop();
    await tester.pumpAndSettle();

    expect(find.byType(RecordingScreen), findsNothing);
    expect(
      capture.state,
      CaptureState.recordingHandsFree,
      reason: 'the recording is still running',
    );
    expect(find.byKey(const Key('shell.recordingPill')), findsOneWidget);
    expect(find.textContaining('recording · '), findsOneWidget);
  });

  testWidgets('the pill goes back to the recording screen', (tester) async {
    await boot(tester);
    await startMeeting(tester);
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pumpAndSettle();
    // The pill's own half-second clock keeps scheduling frames, so settling
    // once is not the same as the pop transition being over — and until it is,
    // the Navigator absorbs pointers on the page underneath.
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('shell.recordingPill')));
    await tester.pumpAndSettle();

    expect(find.byType(RecordingScreen), findsOneWidget);
  });

  testWidgets('the pill goes when the recording ends on its own', (
    tester,
  ) async {
    // The shell is not rebuilt by a capture state change — `_CaptureListener`
    // fires a callback and nothing more — so a pill read from the shell's own
    // build would go on claiming a recording that a microphone failure had
    // already ended.
    await boot(tester);
    await startMeeting(tester);
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('shell.recordingPill')), findsOneWidget);

    await capture.stop();
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('shell.recordingPill')), findsNothing);
  });

  testWidgets('there is no pill when nothing is recording', (tester) async {
    await boot(tester);
    await tester.pump();

    expect(find.byKey(const Key('shell.recordingPill')), findsNothing);
  });

  testWidgets('a held quick note never opens the recording screen', (
    tester,
  ) async {
    // The design brief gives the hold its own surface: the button grows in
    // place, a slide-to-cancel target appears above it, and letting go ends
    // the note. Pushing the full recording screen for it as well put a Stop
    // button under the user's thumb for a recording that ends when the thumb
    // lifts — and because that screen only comes down once the capture has
    // finished tearing down, any hesitation in the microphone left it on
    // screen long after the finger was gone. That is what the user saw.
    var now = DateTime(2026, 9, 5, 12);
    await boot(tester, now: () => now, simpleControls: false);
    await tester.pump();

    await capture.pressDown();
    now = now.add(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    // Long enough for a pushed route to have finished animating in, so this
    // is the absence of a screen rather than a screen not drawn yet.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    expect(
      capture.state,
      CaptureState.recordingHeld,
      reason: 'the hold engaged, so this is a quick note recording',
    );
    expect(find.byType(RecordingScreen), findsNothing);
    expect(
      find.byKey(const Key('record.slideToCancel')),
      findsOneWidget,
      reason: 'the button itself is the recording UI while held',
    );
  });

  testWidgets('a released quick note still reaches processing', (tester) async {
    // The other half of the same change: with no recording screen to come
    // down, this is the only path that can show the user where their note
    // went, and without it a released hold would queue a recording silently.
    var now = DateTime(2026, 9, 5, 12);
    await boot(tester, now: () => now);

    await capture.pressDown();
    now = now.add(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(
      find.byType(RecordingScreen),
      findsNothing,
      reason: 'nothing was pushed for the hold, so nothing has to come down',
    );

    now = now.add(const Duration(seconds: 3));
    await capture.release();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    expect(find.byType(ProcessingScreen), findsOneWidget);
  });

  testWidgets('signing out leaves the account screen behind', (tester) async {
    // The account screen is a pushed route. Clearing the session rebuilds only
    // what sits underneath it, so without an explicit pop the user signs out
    // and is left looking at the account screen of the account they just left.
    await boot(tester);

    await tester.tap(find.byKey(const Key('library.account')));
    await tester.pumpAndSettle();
    expect(find.byType(AccountScreen), findsOneWidget);

    // Below the fold since MA-17 added the recording-controls card, and a
    // lazily built list has not built it at all until it is scrolled to.
    await tester.scrollUntilVisible(
      find.byKey(const Key('account.signOut')),
      200,
      // The account screen's own list, not the page view underneath it.
      scrollable: find
          .descendant(
            of: find.byType(AccountScreen),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();
    // Found is not the same as fully on screen: `scrollUntilVisible` stops as
    // soon as the widget exists, which can leave it half off the bottom edge.
    await tester.ensureVisible(find.byKey(const Key('account.signOut')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('account.signOut')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('account.confirm.ok')));
    await tester.pumpAndSettle();

    expect(
      find.byType(AccountScreen),
      findsNothing,
      reason: 'the pushed route has to be popped, not just the session cleared',
    );
  });

  group('newRecordingUid', () {
    test('is unique across rapid successive calls', () {
      // A uid collision means two recordings sharing an outbox row, and the
      // outbox is the store where a wrong row costs audio.
      final uids = {for (var i = 0; i < 2000; i++) newRecordingUid()};
      expect(uids, hasLength(2000));
    });

    test('is unique even when the clock does not move', () {
      // Two presses inside the same microsecond is not realistic, but a phone
      // whose clock is coarse or frozen is: the randomness carries it.
      final fixed = DateTime.utc(2026, 9, 4, 12);
      final uids = {for (var i = 0; i < 2000; i++) newRecordingUid(now: fixed)};
      expect(uids.length, greaterThan(1990));
    });

    test('is safe to put in a file path and a URL', () {
      // It becomes both: `pathFor` builds "<uid>.pcm", and the upload worker
      // puts it in the /ingest path.
      final uid = newRecordingUid();
      expect(uid, matches(RegExp(r'^ph-[0-9a-z]+$')));
    });
  });

  testWidgets('the microphone is asked for when the shell opens', (
    tester,
  ) async {
    // Nothing in the app asked for it at all. On a fresh install that made
    // the first press-and-hold race a system dialog, and the recording screen
    // appeared over a microphone that had never been opened.
    await boot(tester);
    await tester.pump();
    expect(recorder.permissionChecks, greaterThanOrEqualTo(1));
  });

  testWidgets('a refused microphone says so instead of doing nothing', (
    tester,
  ) async {
    // `CaptureStatus` has carried a hint since MA-06 and nothing rendered it.
    // A press that could not record ended in silence, indistinguishable from
    // a button that was not working.
    await boot(tester, microphone: false);

    await capture.pressDown();
    await tester.pump();
    await tester.pump();

    expect(find.text(MicrophoneDenied.message), findsOneWidget);
    expect(find.byType(RecordingScreen), findsNothing);
  });

  testWidgets('a press too short to keep explains itself', (tester) async {
    await boot(tester);

    await capture.pressDown();
    await tester.pump(const Duration(milliseconds: 400));
    await capture.release();
    await tester.pump();
    await tester.pump();

    expect(find.text('Hold to record. Tap for a meeting.'), findsOneWidget);
  });

  group('BL-006-T03 deleting a pending recording from the shell', () {
    Future<void> deleteFrom(
      WidgetTester tester,
      RecordingState state, {
      required bool filesExist,
    }) async {
      final dir = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('bl006-'),
      ))!;
      addTearDown(() => tester.runAsync(() => dir.delete(recursive: true)));
      final pcm = File('${dir.path}/uid-9.pcm');
      final local = LocalAudio(cacheDir: dir);
      final wav = local.fileFor('uid-9');
      if (filesExist) {
        await tester.runAsync(() async {
          await pcm.writeAsBytes(List<int>.filled(64, 0));
          await wav.writeAsBytes(List<int>.filled(64, 0));
        });
      }
      final sync = _FakeSync();
      await boot(tester, sync: sync, localAudio: local);
      final cancelled = <String>[];
      sync.deletions = SyncService(
        worker: _IdleWorker(),
        outbox: db.localRecordingsDao,
        recordings: _StubRecordingsApi(),
        deletionAccount: 'test-account',
        cancelUpload: (uid) async => cancelled.add(uid),
        playbackPathsFor: (uid) => local.filesFor(uid).map((file) => file.path),
      );
      await tester.runAsync(
        () => db.localRecordingsDao.enqueue(
          LocalRecordingsCompanion.insert(
            uid: 'uid-9',
            mode: RecordingMode.quicknote,
            startedAt: DateTime.utc(2026, 12, 1),
            filePath: pcm.path,
            state: Value(state),
          ),
        ),
      );
      for (var i = 0; i < 4; i++) {
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump();
      }

      await tester.tap(find.byKey(const Key('library.pending.uid-9')));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.byKey(const Key('pending.delete')),
        200,
        scrollable: find.byType(Scrollable).last,
      );
      await tester.tap(find.byKey(const Key('pending.delete')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('pending.confirmDelete.ok')));
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pumpAndSettle();

      final row = await tester.runAsync(
        () => db.localRecordingsDao.byUid('uid-9'),
      );
      expect(row, isNull, reason: 'the outbox row is removed');
      expect(pcm.existsSync(), isFalse, reason: 'the .pcm file is deleted');
      expect(wav.existsSync(), isFalse, reason: 'the cached .wav is deleted');
      expect(find.byKey(const Key('pending.title')), findsNothing);

      final discards = state == RecordingState.processing
          ? isEmpty
          : equals(['uid-9']);
      expect(cancelled, discards, reason: 'discard for $state');

      // Drift's stream cleanup schedules a zero timer; let it run.
      await tester.pumpWidget(const SizedBox());
      await tester.pump(Duration.zero);
    }

    for (final state in [
      RecordingState.queued,
      RecordingState.uploading,
      RecordingState.retryPending,
      RecordingState.failed,
      RecordingState.processing,
    ]) {
      testWidgets('BL-006-T03 ${state.name}: row and files go, discard only '
          'before processing', (tester) async {
        await deleteFrom(tester, state, filesExist: true);
      });
    }

    testWidgets('BL-006-T03 missing files do not stop the delete', (
      tester,
    ) async {
      await deleteFrom(tester, RecordingState.failed, filesExist: false);
    });

    testWidgets('BL-006 the open sheet follows the row to failed, then done', (
      tester,
    ) async {
      Future<void> flush() async {
        for (var i = 0; i < 4; i++) {
          await tester.runAsync(() => Future<void>.delayed(Duration.zero));
          await tester.pump();
        }
      }

      await boot(tester, sync: _FakeSync());
      await tester.runAsync(
        () => db.localRecordingsDao.enqueue(
          LocalRecordingsCompanion.insert(
            uid: 'uid-7',
            mode: RecordingMode.quicknote,
            startedAt: DateTime.utc(2026, 12, 1),
            filePath: '/nonexistent/uid-7.pcm',
            state: const Value(RecordingState.processing),
          ),
        ),
      );
      Future<void> reveal(Finder f) => tester.scrollUntilVisible(
        f,
        200,
        scrollable: find.byType(Scrollable).last,
      );

      await flush();
      await tester.tap(find.byKey(const Key('library.pending.uid-7')));
      await tester.pumpAndSettle();
      expect(find.text('Uploaded'), findsOneWidget);
      await reveal(find.text('Check status now'));
      expect(find.text('Check status now'), findsOneWidget);

      await tester.runAsync(
        () => db.localRecordingsDao.markUnsendable('uid-7', 'gone'),
      );
      await flush();
      expect(find.text('Not sent', skipOffstage: false), findsOneWidget);
      await reveal(find.byKey(const Key('pending.delete')));
      expect(find.byKey(const Key('pending.delete')), findsOneWidget);
      expect(find.byKey(const Key('pending.retry')), findsNothing);

      await tester.runAsync(() => db.localRecordingsDao.markDone('uid-7', 42));
      await flush();
      expect(
        find.text('This recording is a note now.', skipOffstage: false),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('pending.delete'), skipOffstage: false),
        findsNothing,
      );
      expect(
        find.byKey(const Key('pending.retry'), skipOffstage: false),
        findsNothing,
      );

      // Unmount now, so drift's close timer for the row watch runs inside
      // the test rather than outliving the widget tree.
      await tester.pumpWidget(const SizedBox());
      await tester.pump(Duration.zero);
    });
  });

  group('BL-006-T08 quick note HUD', () {
    List<double> hudBars(WidgetTester tester) => tester
        .widgetList<Container>(
          find.descendant(
            of: find.byKey(const Key('shell.quickNoteWaveform')),
            matching: find.byType(Container),
          ),
        )
        .map((c) => c.constraints!.maxHeight)
        .toList();

    testWidgets('BL-006-T08 shows while held, follows audio, warns near '
        'cancel, and hides on release', (tester) async {
      var now = DateTime(2026, 12, 3, 12);
      await boot(tester, now: () => now, simpleControls: false);
      expect(find.byKey(const Key('shell.quickNoteHud')), findsNothing);

      await capture.pressDown();
      await tester.pump();
      expect(
        find.byKey(const Key('shell.quickNoteHud')),
        findsNothing,
        reason: 'armed is not yet a quick note',
      );
      now = now.add(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      expect(capture.state, CaptureState.recordingHeld);

      expect(find.byKey(const Key('shell.quickNoteHud')), findsOneWidget);
      expect(find.byKey(const Key('shell.quickNoteTimer')), findsOneWidget);
      expect(find.byKey(const Key('shell.quickNoteWaveform')), findsOneWidget);
      expect(find.text('Recording quick note'), findsOneWidget);
      expect(hudBars(tester), hasLength(32));
      expect(hudBars(tester), everyElement(4.0));

      recorder.emit(0.5);
      await tester.pump();
      await tester.pump();
      final bars = hudBars(tester);
      expect(bars.last, greaterThan(4.0), reason: 'a frame moves the bars');
      expect(bars, everyElement(inInclusiveRange(4.0, 40.0)));

      // Ticks alone do not move it.
      await tester.pump(const Duration(milliseconds: 500));
      expect(hudBars(tester), bars);

      Text hint() =>
          tester.widget<Text>(find.byKey(const Key('shell.quickNoteHint')));
      expect(hint().data, 'Release to save · slide left to cancel');
      expect(hint().style!.color, PsColors.muted);

      capture.slide(-60);
      await tester.pump();
      expect(hint().data, 'Release to cancel');
      expect(hint().style!.color, PsColors.danger);

      capture.slide(0);
      await tester.pump();
      now = now.add(const Duration(seconds: 3));
      await capture.release();
      await tester.pump();
      expect(find.byKey(const Key('shell.quickNoteHud')), findsNothing);
      await tester.pump(const Duration(milliseconds: 600));
    });

    testWidgets('BL-006-T08 hides when the hold is slid past cancel', (
      tester,
    ) async {
      var now = DateTime(2026, 12, 3, 12);
      await boot(tester, now: () => now, simpleControls: false);
      await capture.pressDown();
      now = now.add(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      expect(find.byKey(const Key('shell.quickNoteHud')), findsOneWidget);

      capture.slide(-100);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byKey(const Key('shell.quickNoteHud')), findsNothing);
    });

    testWidgets('BL-006-T08 does not take the press from the record button', (
      tester,
    ) async {
      var now = DateTime(2026, 12, 3, 12);
      await boot(tester, now: () => now, simpleControls: false);
      await capture.pressDown();
      now = now.add(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      expect(
        find.ancestor(
          of: find.byKey(const Key('shell.quickNoteHud')),
          matching: find.byType(IgnorePointer),
        ),
        findsWidgets,
      );
      await capture.cancel();
      await tester.pump();
    });
  });

  group('BUG-005 optimistic note delete in HomeShell', () {
    NoteCard card(int id, String title) => NoteCard(
      id: id,
      uid: 'uid-$id',
      title: title,
      category: 'work',
      tags: const ['work'],
      mode: RecordingKind.quicknote,
      date: DateTime.utc(2026, 12, 15, 10),
      durationSeconds: 12,
      unread: false,
      openTodoCount: 0,
      snippet: '',
      enrichStatus: 'ok',
    );

    NoteDetail detail(int id, String title) => NoteDetail(
      id: id,
      uid: 'uid-$id',
      title: title,
      category: 'work',
      tags: const ['work'],
      cleanedText: 'body',
      rawTranscript: 'body',
      summary: 'summary',
      topics: const [],
      openItems: const [],
      enrichStatus: 'ok',
      mode: RecordingKind.quicknote,
      language: 'en',
      durationSeconds: 12,
      date: DateTime.utc(2026, 12, 15, 10),
      hasAudio: false,
      edited: false,
      todos: const [],
    );

    testWidgets(
      'removes card immediately before server finishes and treats 404 as deleted',
      (tester) async {
        final notesApi = _StubNotesApi()
          ..notes = [card(7, 'Delete me'), card(8, 'Keep me')]
          ..noteDetail = detail(7, 'Delete me')
          ..deleteHold = Completer<void>()
          ..deleteThrows = const ServerFailure.withStatus(404, 'Not found');

        await boot(tester, notesApi: notesApi);
        await tester.pumpAndSettle();

        expect(find.byKey(const Key('library.note.7')), findsOneWidget);
        await tester.tap(find.byKey(const Key('library.note.7')));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('note.delete')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('note.confirm.ok')));
        await tester.pumpAndSettle();

        // Card is already gone while DELETE is still in flight.
        expect(find.byKey(const Key('library.note.7')), findsNothing);
        expect(find.byKey(const Key('library.note.8')), findsOneWidget);

        notesApi.deleteHold!.complete();
        await tester.pumpAndSettle();

        // 404 treated as already deleted: stays gone, no error snackbar.
        expect(notesApi.deleteCalls, 1);
        expect(find.byKey(const Key('library.note.7')), findsNothing);
        expect(find.textContaining('Could not delete'), findsNothing);
        // Drain mutationDebounce timer cleanly.
        await tester.pump(const Duration(seconds: 2));
      },
    );

    testWidgets(
      'restores card and shows error message when server delete really fails',
      (tester) async {
        final notesApi = _StubNotesApi()
          ..notes = [card(7, 'Delete me'), card(8, 'Keep me')]
          ..noteDetail = detail(7, 'Delete me')
          ..deleteHold = Completer<void>()
          ..deleteThrows = const ServerFailure.withStatus(
            500,
            'Database locked',
          );

        await boot(tester, notesApi: notesApi);
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('library.note.7')));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const Key('note.delete')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('note.confirm.ok')));
        await tester.pumpAndSettle();

        // Optimistically removed while request is in flight.
        expect(find.byKey(const Key('library.note.7')), findsNothing);

        notesApi.deleteHold!.complete();
        await tester.pumpAndSettle();

        // Restored with clear error message.
        expect(find.byKey(const Key('library.note.7')), findsOneWidget);
        expect(
          find.textContaining('Could not delete note: Database locked'),
          findsOneWidget,
        );
        // Drain mutationDebounce timer cleanly.
        await tester.pump(const Duration(seconds: 2));
      },
    );
  });
}
