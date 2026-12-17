import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/failures.dart';
import '../../api/notes_api.dart';
import '../../api/todos_api.dart';
import '../../audio/mic_check.dart';
import '../../audio/playback.dart';
import '../../capture/capture_controller.dart';
import '../../db/database.dart';
import '../../db/tables.dart';
import '../../sync/library_cache.dart';
import '../../sync/sync_service.dart';
import '../../settings/app_settings.dart';
import '../../theme/theme.dart';
import '../../theme/tokens.dart';
import '../record/consent_dialog.dart';
import '../record/live_waveform.dart';
import '../record/processing_screen.dart';
import '../record/record_button.dart';
import '../record/record_providers.dart';
import '../account/account_screen.dart';
import '../auth/signin_controller.dart';
import '../note/note_sheet.dart';
import '../note/pending_sheet.dart';
import '../record/recording_screen.dart';
import '../todos/todos_screen.dart';
import 'library_controller.dart';
import 'library_providers.dart';
import 'library_screen.dart';

/// What the app shows once somebody is signed in (design brief §4).
///
/// A bottom bar with the record button raised at its centre. The device has two
/// physical buttons and a menu; the phone does not imitate that, and the one
/// action worth a permanent place in thumb reach is the one the product exists
/// for.
///
/// Library and to-dos live in a [PageView] because MA-13 asks for them to be
/// swipeable *and* tappable, and a page view gives both from one widget: the
/// swipe is native and the bar buttons animate the same controller. Two routes
/// would need a custom transition to feel like one surface, and still could not
/// track a half-finished drag.
class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({
    super.key,
    required this.origin,
    this.onChangePassword,
    this.onOpenExternalUrl,
  });

  final String origin;

  final Future<void> Function({
    required String currentPassword,
    required String newPassword,
  })?
  onChangePassword;

  final Future<bool> Function(String url)? onOpenExternalUrl;

  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell> {
  final _pages = PageController();
  int _page = 0;

  /// True while a recording flow owns the screen, so the state listener does
  /// not push a second copy of it.
  ///
  /// Changed through [_setRecording], never directly: the recording pill is
  /// drawn from it, and popping the recording screen is not a capture state
  /// change — so nothing else would rebuild the shell to show the pill.
  bool _recording = false;

  void _setRecording(bool value) {
    if (_recording == value) return;
    if (mounted) {
      setState(() => _recording = value);
    } else {
      _recording = value;
    }
  }

  /// True while the processing screen is up, for the same reason.
  bool _processing = false;

  /// The last capture message put on screen, so one hint is not shown twice
  /// for the same failure.
  String? _saidAboutCapture;

  /// The microphone is asked for once per launch, not once per press.
  bool _primed = false;

  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    // Coming back to the foreground is one of the four moments worth trying
    // the outbox again: the phone may have been on a different network, or
    // asleep, for the whole of the last backoff.
    _lifecycle = AppLifecycleListener(
      onResume: () {
        // Two directions, two reasons. Up: the phone may have been on a
        // different network, or asleep, for the whole of the last backoff.
        // Down: a note may have been captured on the ESP32, or a title edited
        // in the dashboard, while this app was not looking.
        unawaited(ref.read(syncServiceProvider(widget.origin))?.kick());
        unawaited(ref.read(librarySyncProvider(widget.origin)).onForeground());
      },
    );
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    _pages.dispose();
    super.dispose();
  }

  /// Get the microphone permission prompt out of the way before the first
  /// gesture.
  ///
  /// Nothing in the app used to ask for it at all. On a fresh install that
  /// meant every recording opened a microphone Android had already
  /// auto-denied — and because the elapsed timer runs off the wall clock, the
  /// recording screen looked identical to a working one while capturing
  /// nothing.
  void _primeMicrophone(CaptureController capture) {
    if (_primed) return;
    _primed = true;
    unawaited(capture.primeMicrophone());
  }

  void _go(int page) {
    _pages.animateToPage(
      page,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
  }

  /// Opens the recording screen once capture is actually under way.
  ///
  /// Driven by the controller's state rather than by the gesture, for the same
  /// reason the consent gate is: every path that starts a recording — the hold,
  /// the meeting tap, MA-17's accessible button — has to land here, and a
  /// screen pushed from a tap handler would only cover the paths somebody
  /// remembered to wire.
  /// The states that take over the whole screen for as long as they last.
  ///
  /// **A held quick note is deliberately absent, and used to be here.** The
  /// design brief gives the hold its own surface: the button grows in place,
  /// a slide-to-cancel target appears above it, and letting go ends the note.
  /// Pushing the full recording screen for it as well put a Stop button under
  /// the user's thumb for a recording that ends when the thumb lifts — and
  /// because that screen only comes down once the capture has finished
  /// tearing down, any hesitation in the microphone left it stranded on
  /// screen after the finger was long gone. A meeting, which nobody is
  /// holding, still gets it.
  static const _fullScreenStates = {
    CaptureState.recordingHandsFree,
    CaptureState.paused,
  };

  void _onCaptureState(CaptureController capture) {
    _reportCaptureTrouble(capture.value);
    final status = capture.value;
    if (!_recording && _fullScreenStates.contains(status.state)) {
      _setRecording(true);
      unawaited(_showRecording(capture));
      return;
    }
    if (_recording || _processing) return;
    // A held quick note never opened the recording screen, so this is the only
    // place its result can be picked up. Without it, releasing the button
    // would queue a perfectly good recording and show the user nothing at all.
    if (status.state == CaptureState.queued && status.uid != null) {
      final uid = status.uid!;
      final duration = status.elapsed;
      // Both synchronous, so a second notification cannot start a second copy
      // before this one has claimed the flow.
      _processing = true;
      capture.acknowledge();
      unawaited(_showProcessing(uid, duration));
    }
  }

  /// Say out loud what the capture state machine has been saying to itself.
  ///
  /// `CaptureStatus` has carried a `hint` and an `error` since MA-06 and
  /// nothing ever rendered either of them. A microphone that would not open,
  /// and a press too short to keep, both ended silently — the user pressed the
  /// button and the app did nothing, with no way to tell the two apart or to
  /// learn that either had happened.
  void _reportCaptureTrouble(CaptureStatus status) {
    final message = status.hint;
    if (message == null) {
      _saidAboutCapture = null;
      return;
    }
    if (message == _saidAboutCapture) return;
    _saidAboutCapture = message;
    if (mounted) _say(message);
  }

  Future<void> _showRecording(CaptureController capture) async {
    final navigator = Navigator.of(context);
    if (!mounted) {
      _setRecording(false);
      return;
    }
    final showDiagnostics = ref.read(appSettingsProvider).captureDiagnostics;

    String? finishedUid;
    await navigator.push<void>(
      MaterialPageRoute(
        builder: (_) => RecordingScreen(
          controller: capture,
          showDiagnostics: showDiagnostics,
          onFinished: (uid) {
            finishedUid = uid;
            navigator.pop();
          },
          // Cancelled, too short, or a microphone that never opened. The
          // screen comes down either way; `_reportCaptureTrouble` says which.
          onAborted: navigator.pop,
        ),
      ),
    );

    final duration = capture.value.elapsed;
    capture.acknowledge();
    _setRecording(false);

    final uid = finishedUid;
    if (uid == null || !mounted) return;
    _processing = true;
    await _showProcessing(uid, duration);
  }

  /// The processing screen, and the library refresh that follows it.
  ///
  /// Reached two ways: after the recording screen comes down for a meeting,
  /// and straight from [_onCaptureState] for a held quick note, which never
  /// had a recording screen to come down. Both end in the same place, because
  /// what happens to a recording must not depend on which gesture made it.
  Future<void> _showProcessing(String uid, Duration duration) async {
    try {
      final api = ref.read(recordingsApiProvider(widget.origin));
      if (api == null || !mounted) return;
      final navigator = Navigator.of(context);

      // The byte count comes from the outbox row, which is what `_finish`
      // actually wrote — not from a figure recomputed here from a duration.
      // The processing screen puts it on screen as a fact about the file.
      final row = await ref
          .read(databaseProvider)
          .localRecordingsDao
          .byUid(uid);
      if (!mounted) return;

      await navigator.push<void>(
        MaterialPageRoute(
          builder: (_) => ProcessingScreen(
            api: api,
            uid: uid,
            recordedBytes: row?.bytesTotal ?? 0,
            duration: Duration(seconds: row?.durationS ?? duration.inSeconds),
            onBackToLibrary: () => navigator.pop(),
            onOpenNote: (_) {
              navigator.pop();
              _say('The note detail sheet needs a note to open.');
            },
          ),
        ),
      );
      // The recording is in the outbox and may already be a note. Either way
      // the library is now out of date with what just happened.
      if (mounted) {
        unawaited(ref.read(librarySyncProvider(widget.origin)).refresh());
      }
    } finally {
      _processing = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = ref.watch(libraryControllerProvider(widget.origin));
    final capture = ref.watch(captureControllerProvider);
    final todos = ref.watch(todosControllerProvider(widget.origin));
    // Watched, not read: this is what constructs the upload worker and starts
    // it draining. Nothing built one before, so a recording reached the outbox
    // and stopped there for ever while the library reported it as queued.
    ref.watch(syncServiceProvider(widget.origin));
    if (controller == null || capture == null || todos == null) {
      // Still opening the database or building the client. Blank rather than a
      // spinner: it takes a frame or two, and a spinner that flashes reads as
      // a slow app.
      return const Scaffold(backgroundColor: PsColors.paper);
    }

    _primeMicrophone(capture);

    // **On automatically with a screen reader, and a setting for everyone
    // else.** The gesture cannot be operated with TalkBack or VoiceOver at
    // all — the screen reader takes the drag before the button sees it — so
    // waiting for somebody to find a toggle would leave them with no way to
    // record. The setting exists for anyone who simply prefers taps.
    final simpleControls =
        ref.watch(appSettingsProvider).simpleRecordingControls ||
        MediaQuery.accessibleNavigationOf(context);

    return ConsentAsker(
      ask: () => ConsentDialog.show(context),
      child: _CaptureListener(
        controller: capture,
        onChanged: () => _onCaptureState(capture),
        child: Scaffold(
          backgroundColor: PsColors.paper,
          body: Column(
            children: [
              // Above everything, including the app bar. A meeting runs
              // hands-free, and Android's back gesture pops the recording
              // screen — so this is what stops the app capturing a room with
              // nothing on screen saying so.
              //
              // **Built from the controller, not from this build's snapshot.**
              // `_CaptureListener` fires a callback and does not rebuild the
              // shell, so a capture that ends on its own — a microphone
              // failure, or a stop from anywhere else — would leave a pill
              // claiming a recording that is over.
              ValueListenableBuilder<CaptureStatus>(
                valueListenable: capture,
                builder: (context, status, _) =>
                    _fullScreenStates.contains(status.state) && !_recording
                    ? _RecordingPill(
                        controller: capture,
                        onTap: () {
                          _setRecording(true);
                          unawaited(_showRecording(capture));
                        },
                      )
                    : const SizedBox.shrink(),
              ),
              Expanded(
                child: Stack(
                  // Expand: the column gives a loose width, and the hidden HUD
                  // is a zero-size child, which would otherwise shrink the
                  // stack and the page view inside it to nothing.
                  fit: StackFit.expand,
                  children: [
                    Positioned.fill(
                      child: PageView(
                        controller: _pages,
                        onPageChanged: (page) {
                          setState(() => _page = page);
                          // Loaded on arrival rather than at start-up: the list is a
                          // network round trip, and most sessions never open this tab.
                          if (page == 1 && !todos.value.loaded) {
                            unawaited(todos.load());
                          }
                        },
                        children: [
                          LibraryScreen(
                            controller: controller,
                            onOpenTodos: () => _go(1),
                            onOpenNote: (note) => unawaited(_openNote(note.id)),
                            onOpenPending: (row) =>
                                unawaited(_openPending(row)),
                            onRecord: () => _say(
                              simpleControls
                                  ? 'Use the record button below to record.'
                                  : 'Hold the record button below to record.',
                            ),
                            onOpenAccount: () => unawaited(_openAccount()),
                          ),
                          TodosScreen(
                            controller: todos,
                            onBack: () => _go(0),
                            onOpenNote: (noteId) =>
                                unawaited(_openNote(noteId)),
                            onManageCategories: () => unawaited(_openAccount()),
                          ),
                        ],
                      ),
                    ),
                    // The held quick note's live card. Here in the body rather
                    // than inside the record button, so the docked button never
                    // moves under the thumb; IgnorePointer so it never takes
                    // the press or the slide away from the button.
                    ValueListenableBuilder<CaptureStatus>(
                      valueListenable: capture,
                      builder: (context, status, _) =>
                          status.state == CaptureState.recordingHeld
                          ? Positioned(
                              left: 20,
                              right: 20,
                              bottom: 72,
                              child: IgnorePointer(
                                child: _QuickNoteHud(
                                  controller: capture,
                                  status: status,
                                ),
                              ),
                            )
                          : const SizedBox.shrink(),
                    ),
                  ],
                ),
              ),
            ],
          ),
          // Docked rather than sitting inside the bar. The button carries a
          // press-hold-drag gesture and grows a slide-to-cancel target above
          // itself while held, so it needs to overflow the bar upward — inside
          // it, that growth is simply clipped.
          floatingActionButton: RecordAction(
            key: const Key('shell.record'),
            controller: capture,
            size: 56,
            simple: simpleControls,
          ),
          floatingActionButtonLocation:
              FloatingActionButtonLocation.centerDocked,
          bottomNavigationBar: _BottomBar(
            page: _page,
            onLibrary: () => _go(0),
            onTodos: () => _go(1),
          ),
        ),
      ),
    );
  }

  /// Opens one note as a sheet (MA-14).
  ///
  /// The row is marked read only once the note is actually on screen — an
  /// unread dot cleared by a failed fetch is a note the user never saw and
  /// will not be told about again.
  /// Open a recording that has not become a note yet (MA-22).
  ///
  /// Nothing here asks the server. Everything shown comes from the outbox row
  /// and the audio from this phone's own disk, which is what lets somebody
  /// examine a recording that will not upload while it is not uploading.
  Future<void> _openPending(LocalRecording recording) async {
    final db = ref.read(databaseProvider);
    final sync = ref.read(syncServiceProvider(widget.origin));

    // The row is watched, so "Check status now" moving it to failed or done
    // shows in the open sheet. The last row seen is kept for when removal
    // emits null just before the sheet closes.
    var latest = recording;
    final rows = db.localRecordingsDao.watchByUid(recording.uid);

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => StreamBuilder<LocalRecording?>(
        stream: rows,
        initialData: recording,
        builder: (context, snapshot) {
          final row = snapshot.data;
          if (row != null) latest = row;
          final displayed = latest;
          return PendingSheet(
            recording: displayed,
            local: ref.read(localAudioProvider),
            newPlayer: JustAudioPlayback.new,
            onRetry: sync == null ? null : () => sync.kick(),
            onDelete: () => _deletePending(displayed, sync),
            canReadAudio: () async {
              final current = await db.localRecordingsDao.byUid(displayed.uid);
              return current != null && !current.state.isDeletion;
            },
          );
        },
      ),
    );
  }

  Future<void> _deletePending(
    LocalRecording recording,
    SyncService? sync,
  ) async {
    final cancelOnServer = recording.state != RecordingState.processing;
    if (sync != null) {
      await sync.deletePending(recording.uid, cancelOnServer: cancelOnServer);
    } else {
      final outbox = ref.read(databaseProvider).localRecordingsDao;
      final account = ref.read(deletionAccountProvider(widget.origin));
      await outbox.markDeleting(
        recording.uid,
        account: cancelOnServer ? account : null,
      );
    }
  }

  Future<void> _openNote(int noteId) async {
    final api = ref.read(notesApiProvider(widget.origin));
    if (api == null) return;
    final cache = ref.read(databaseProvider).libraryCacheDao;

    NoteDetail? loaded;
    try {
      final fetched = await api.detail(noteId);
      await cacheOpenedNote(cache, fetched);
      loaded = fetched;
    } on UnreachableFailure {
      loaded = await readCachedNote(cache, noteId);
    } on NetworkFailure {
      loaded = await readCachedNote(cache, noteId);
    } catch (e) {
      if (mounted) _say(e is ApiFailure ? e.message : 'Could not open it.');
      return;
    }
    if (loaded == null) {
      if (mounted) _say('Could not open it.');
      return;
    }
    if (!mounted) return;
    final note = loaded;

    final sync = ref.read(librarySyncProvider(widget.origin));
    unawaited(api.markRead(noteId).catchError((_) {}));

    var deleted = false;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => NoteSheet(
        note: note,
        api: api,
        cache: cache,
        audio: ref.read(audioApiProvider(widget.origin)),
        newPlayer: JustAudioPlayback.new,
        onChanged: sync.refreshAfterMutation,
        onOptimisticDelete: () {
          deleted = true;
          unawaited(_deleteNoteOptimistically(note));
        },
      ),
    );
    // The read mark or an edit makes the row stale, and an edit can change
    // to-dos as well as the note it was made on. For a delete, the optimistic
    // path removes the card immediately and schedules its own refresh once the
    // server confirms.
    if (!deleted) {
      unawaited(sync.refresh());
    }
  }

  Future<void> _deleteNoteOptimistically(NoteDetail note) async {
    final controller = ref.read(libraryControllerProvider(widget.origin));
    if (controller == null) {
      if (mounted) _say('Could not delete note.');
      return;
    }
    final audio = ref.read(audioApiProvider(widget.origin));
    final sync = ref.read(librarySyncProvider(widget.origin));

    switch (await controller.deleteNote(note.id)) {
      case DeleteNoteSucceeded():
        // The cached copy goes with the note. It is somebody's voice, and a note
        // deleted from the phone should not leave its audio in a cache directory
        // nothing points at any more.
        unawaited(audio?.evict(note.uid) ?? Future<void>.value());
        sync.refreshAfterMutation();
      case DeleteNoteSkipped():
        break;
      case DeleteNoteFailed(:final message):
        if (mounted) _say('Could not delete note: $message');
        sync.refreshAfterMutation();
    }
  }

  TodoCategoryApi? _categoriesApi() {
    final client = ref.read(apiClientProvider(widget.origin)).valueOrNull;
    if (client == null) return null;
    return TodosApi(client);
  }

  Future<void> _openAccount() async {
    final devices = ref.read(deviceApiProvider(widget.origin));
    final connectionCheck = ref.read(connectionCheckProvider(widget.origin));
    final signOut = ref.read(signOutProvider(widget.origin));
    final email = ref.read(signinControllerProvider).user?.email ?? '';
    if (devices == null) return;

    await Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (routeContext) => AccountScreen(
          email: email,
          origin: widget.origin,
          categoriesApi: _categoriesApi(),
          // Read, not watched: this builder runs once for a pushed route, and
          // the screen keeps the toggle's state from here on.
          simpleControls: ref.read(appSettingsProvider).simpleRecordingControls,
          onSimpleControlsChanged: (value) => ref
              .read(appSettingsProvider.notifier)
              .setSimpleRecordingControls(value),
          captureDiagnostics: ref.read(appSettingsProvider).captureDiagnostics,
          onCaptureDiagnosticsChanged: (value) => ref
              .read(appSettingsProvider.notifier)
              .setCaptureDiagnostics(value),
          onMicCheck: micCheckAvailable ? runMicCheck : null,
          onConnectionCheck: connectionCheck?.run,
          devices: devices.list,
          pendingCount: ref
              .read(databaseProvider)
              .localRecordingsDao
              .pendingCount,
          pendingCancellationCount: () => ref
              .read(databaseProvider)
              .localRecordingsDao
              .pendingCancellationCount(
                ref.read(deletionAccountProvider(widget.origin)),
              ),
          onChangeServer: (next) async {
            final sync = ref.read(syncServiceProvider(widget.origin));
            await ref
                .read(signinControllerProvider.notifier)
                .switchServer(next);
            sync?.stop();
            // The cached library belongs to the server it came from. It is
            // keyed by that server's row ids, and every server has a note 1 —
            // so without this the next sign-in opens on the previous server's
            // notes, keeps showing them offline, and then merges the two
            // libraries instead of replacing one.
            final db = ref.read(databaseProvider);
            await db.clearLibraryCache();

            // And the queued recordings go with it. The dialog has already
            // said how many, and offered staying put until they upload, so
            // this is a choice somebody made rather than something that
            // happened to them.
            final orphaned = await db.discardOutbox();
            for (final path in orphaned) {
              try {
                final file = File(path);
                if (file.existsSync()) await file.delete();
              } catch (_) {
                // One file that will not delete must not strand the rest, or
                // leave the phone half-switched.
              }
            }
          },
          onSignOut: () async {
            // Before anything is wiped. A worker sleeping out a backoff would
            // otherwise wake against a server this phone no longer has a
            // session on, holding a token that has just been revoked.
            ref.read(syncServiceProvider(widget.origin))?.stop();
            final problems = await signOut?.call() ?? const <String>[];
            ref.read(signinControllerProvider.notifier).forgetSession();
            // The account screen is a pushed route, and clearing the session
            // only rebuilds what sits underneath it. Without this the user
            // signs out and is left looking at the account screen of the
            // account they have just left.
            if (mounted) {
              Navigator.of(context).popUntil((route) => route.isFirst);
            }
            return problems;
          },
          onClose: () => Navigator.of(routeContext).pop(),
          onChangePassword: widget.onChangePassword,
          onOpenExternalUrl: widget.onOpenExternalUrl,
        ),
      ),
    );
    // Categories may have been renamed, added, deleted, or backfilled in
    // Settings -> Categories; reload To-dos so labels and pills update right away.
    if (mounted) {
      final todos = ref.read(todosControllerProvider(widget.origin));
      if (todos != null && todos.value.loaded) {
        unawaited(todos.load());
      }
    }
  }

  void _say(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message, style: PsType.body(color: PsColors.onFill)),
        backgroundColor: PsColors.ink,
        behavior: SnackBarBehavior.floating,
      ),
    );
  }
}

/// Calls [onChanged] whenever the capture controller moves.
class _CaptureListener extends StatefulWidget {
  const _CaptureListener({
    required this.controller,
    required this.onChanged,
    required this.child,
  });

  final CaptureController controller;
  final VoidCallback onChanged;
  final Widget child;

  @override
  State<_CaptureListener> createState() => _CaptureListenerState();
}

class _CaptureListenerState extends State<_CaptureListener> {
  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_fire);
  }

  @override
  void dispose() {
    widget.controller.removeListener(_fire);
    super.dispose();
  }

  void _fire() => widget.onChanged();

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Library · record · to-dos.
class _BottomBar extends StatelessWidget {
  const _BottomBar({
    required this.page,
    required this.onLibrary,
    required this.onTodos,
  });

  final int page;
  final VoidCallback onLibrary;
  final VoidCallback onTodos;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(
        color: PsColors.headerBg,
        border: Border(top: BorderSide(color: PsColors.line2)),
      ),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 72,
          child: Row(
            children: [
              Expanded(
                child: _Tab(
                  key: const Key('shell.tab.library'),
                  icon: Icons.description_outlined,
                  label: 'Library',
                  active: page == 0,
                  onTap: onLibrary,
                ),
              ),
              // Clear space for the docked record button. It is the only
              // control here carrying a gesture rather than a tap, and a drag
              // starting inside a tab would fight the tab for the pointer.
              const SizedBox(width: 96),
              Expanded(
                child: _Tab(
                  key: const Key('shell.tab.todos'),
                  icon: Icons.checklist,
                  label: 'To-dos',
                  active: page == 1,
                  onTap: onTodos,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Tab extends StatelessWidget {
  const _Tab({
    super.key,
    required this.icon,
    required this.label,
    required this.active,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colour = active ? PsColors.ink : PsColors.muted;
    return Semantics(
      button: true,
      selected: active,
      label: label,
      child: InkWell(
        onTap: onTap,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(icon, size: 22, color: colour),
            const SizedBox(height: 4),
            Text(
              label,
              style: PsType.sans(
                size: 11,
                weight: active ? FontWeight.w600 : FontWeight.w400,
                color: colour,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A recording is running and this screen is not the recording screen.
///
/// Android's back gesture pops the recording screen, and a meeting carries on
/// without anybody holding anything — so without this the app can be capturing
/// a room with nothing on screen saying so. That is the one state this app
/// must never be in silently, whatever else is on the display.
///
/// Tapping goes back to the recording screen, which is where Stop and Pause
/// live. The pill deliberately does not stop the recording itself: a control
/// that ends a meeting on one stray tap in a list is worse than a second tap.
class _RecordingPill extends StatefulWidget {
  const _RecordingPill({required this.controller, required this.onTap});

  final CaptureController controller;
  final VoidCallback onTap;

  @override
  State<_RecordingPill> createState() => _RecordingPillState();
}

class _RecordingPillState extends State<_RecordingPill> {
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    // Its own clock, for the same reason the recording screen has one: the
    // elapsed time comes off the wall clock, not off arriving audio, so a
    // stalled microphone must not show a frozen timer.
    _ticker = Timer.periodic(
      const Duration(milliseconds: 500),
      (_) => setState(() {}),
    );
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  static String _clock(Duration d) {
    final m = d.inMinutes.toString().padLeft(2, '0');
    final s = (d.inSeconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final paused = widget.controller.value.state == CaptureState.paused;
    final label = paused
        ? 'paused · ${_clock(widget.controller.elapsed)}'
        : 'recording · ${_clock(widget.controller.elapsed)}';
    return Semantics(
      button: true,
      liveRegion: true,
      label: '$label. Tap to return to the recording.',
      child: GestureDetector(
        key: const Key('shell.recordingPill'),
        onTap: widget.onTap,
        child: Container(
          width: double.infinity,
          color: paused ? PsColors.tint : PsColors.danger,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                paused ? Icons.pause : Icons.fiber_manual_record,
                size: 12,
                color: paused ? PsColors.tintInk : PsColors.onFill,
              ),
              const SizedBox(width: 8),
              Text(
                label,
                style: PsType.mono(
                  size: 12,
                  color: paused ? PsColors.tintInk : PsColors.onFill,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The live card above the thumb while a quick note is held.
///
/// Says that it is recording, for how long, and how loud, and what letting go
/// will do. The clock ticks on its own timer so a stalled microphone does not
/// freeze it; the waveform moves only on arriving audio frames.
class _QuickNoteHud extends StatefulWidget {
  const _QuickNoteHud({required this.controller, required this.status});

  final CaptureController controller;
  final CaptureStatus status;

  @override
  State<_QuickNoteHud> createState() => _QuickNoteHudState();
}

class _QuickNoteHudState extends State<_QuickNoteHud> {
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(
      const Duration(milliseconds: 250),
      (_) => setState(() {}),
    );
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  static String _clock(Duration d) {
    final m = d.inMinutes.toString().padLeft(2, '0');
    final s = (d.inSeconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final status = widget.status;
    final nearCancel =
        status.slideDx <= widget.controller.thresholds.cancelSlideDx * 0.6;
    return Container(
      key: const Key('shell.quickNoteHud'),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      decoration: BoxDecoration(
        color: PsColors.card,
        border: Border.all(
          color: nearCancel ? PsColors.dangerTint : PsColors.line,
        ),
        borderRadius: BorderRadius.circular(PsRadii.card),
        boxShadow: PsShadows.lg,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: nearCancel ? PsColors.danger : PsColors.accent,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                'Recording quick note',
                style: PsType.sans(
                  size: 13,
                  weight: FontWeight.w600,
                  color: PsColors.ink,
                ),
              ),
              const Spacer(),
              Text(
                _clock(widget.controller.elapsed),
                key: const Key('shell.quickNoteTimer'),
                style: PsType.mono(
                  size: 13,
                  weight: FontWeight.w500,
                  color: PsColors.ink,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          LiveWaveform(
            key: const Key('shell.quickNoteWaveform'),
            level: status.level,
            frozen: false,
            seq: status.frameSeq,
            height: 44,
            barCount: 32,
            barWidth: 4,
            barSpacing: 3,
            minBarHeight: 4,
          ),
          const SizedBox(height: 6),
          Text(
            nearCancel
                ? 'Release to cancel'
                : 'Release to save · slide left to cancel',
            key: const Key('shell.quickNoteHint'),
            textAlign: TextAlign.center,
            style: PsType.mono(
              size: 11,
              color: nearCancel ? PsColors.danger : PsColors.muted,
            ),
          ),
        ],
      ),
    );
  }
}
