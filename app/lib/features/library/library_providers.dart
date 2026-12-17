import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../api/dio_client.dart';
import '../../api/audio_api.dart';
import '../../api/auth_api.dart';
import '../../api/connection_check.dart';
import '../../api/device_api.dart';
import '../../api/ingest_api.dart';
import '../../api/install_id.dart';
import '../../api/notes_api.dart';
import '../../api/recordings_api.dart';
import '../../api/todos_api.dart';
import '../../db/database.dart';
import '../../sync/library_sync.dart';
import '../../sync/sync_service.dart';
import '../../sync/upload_worker.dart';
import '../account/sign_out.dart';
import '../auth/signin_controller.dart';
import '../record/record_providers.dart';
import '../todos/todos_controller.dart';
import 'library_controller.dart';

/// The on-device database, opened once for the life of the process.
///
/// Overridden with `PsDatabase.memory()` in tests. Not auto-disposed: the
/// outbox is the durable record of unsent audio, and a provider that closed it
/// because nothing happened to be watching would be closing the one store the
/// upload worker needs open.
final databaseProvider = Provider<PsDatabase>((ref) {
  final db = PsDatabase.open();
  ref.onDispose(db.close);
  return db;
});

/// A client for the server the user is signed in to.
///
/// Keyed by origin so that switching servers builds a new one rather than
/// reusing a client still pointing at the old host with the old cookie jar.
final apiClientProvider = FutureProvider.family<PsApiClient, String>((
  ref,
  origin,
) {
  return ref.watch(clientFactoryProvider)(origin);
});

/// The notes endpoints, for one origin.
final notesApiProvider = Provider.family<NotesApi?, String>((ref, origin) {
  final client = ref.watch(apiClientProvider(origin)).valueOrNull;
  return client == null ? null : NotesApi(client);
});

/// The draft and progress endpoints, for one origin.
///
/// A provider rather than something the shell builds from the client inline:
/// that made the navigation impossible to exercise without standing up a whole
/// HTTP stack, which is how a screen ends up with no test covering whether it
/// can be reached at all.
final recordingsApiProvider = Provider.family<RecordingsApi?, String>((
  ref,
  origin,
) {
  final client = ref.watch(apiClientProvider(origin)).valueOrNull;
  return client == null ? null : RecordingsApi(client);
});

/// The library controller for one origin.
///
/// `autoDispose` here and not on [databaseProvider]: this holds a debounce
/// timer and an outbox subscription, both of which should stop when the
/// library is off screen. The data underneath them should not.
final libraryControllerProvider = Provider.autoDispose
    .family<LibraryController?, String>((ref, origin) {
      final client = ref.watch(apiClientProvider(origin)).valueOrNull;
      if (client == null) return null;
      final db = ref.watch(databaseProvider);
      final controller = LibraryController(
        api: NotesApi(client),
        outbox: db.localRecordingsDao,
        cache: db.libraryCacheDao,
        deletionAccount: ref.watch(deletionAccountProvider(origin)),
      )..start();
      ref.onDispose(controller.dispose);
      return controller;
    });

/// The to-do list for one origin (MA-15).
// Explicitly typed to break the inference cycle with [librarySyncProvider]:
// this one wires a to-do mutation to a library refresh, and that one reads
// this back to refresh the to-do list. The cycle is only in type inference —
// at runtime each read happens after the other is built.
final AutoDisposeProviderFamily<TodosController?, String>
todosControllerProvider = Provider.autoDispose.family<TodosController?, String>(
  (ref, origin) {
    final client = ref.watch(apiClientProvider(origin)).valueOrNull;
    if (client == null) return null;
    final controller = TodosController(
      api: TodosApi(client),
      cache: ref.watch(databaseProvider).libraryCacheDao,
    );
    // Trigger 4. Read lazily: the sync provider reads this one back, and
    // resolving it here would be a cycle.
    controller.onMutated = () =>
        ref.read(librarySyncProvider(origin)).refreshAfterMutation();
    ref.onDispose(controller.dispose);
    return controller;
  },
);

/// When the library is allowed to go and look (MA-20).
final librarySyncProvider = Provider.autoDispose.family<LibrarySync, String>((
  ref,
  origin,
) {
  final sync = LibrarySync(
    refreshNotes: () async =>
        ref.read(libraryControllerProvider(origin))?.refresh(),
    // Only if it has ever been opened. Refreshing a tab nobody has looked at
    // is a request for a list that is not on screen.
    refreshTodos: () async {
      final todos = ref.read(todosControllerProvider(origin));
      if (todos == null || !todos.value.loaded) return;
      await todos.load();
    },
  );
  ref.onDispose(sync.dispose);
  return sync;
});

/// This phone's pairing with one server (MA-03, MA-16).
final deviceApiProvider = Provider.family<DeviceApi?, String>((ref, origin) {
  final client = ref.watch(apiClientProvider(origin)).valueOrNull;
  if (client == null) return null;
  return DeviceApi(client, ref.watch(credentialStoreProvider));
});

/// This installation's `device_id` for `/ingest`, read once and cached.
final installIdProvider = FutureProvider<String>((ref) => installId());

/// Where downloaded and converted audio is cached (MA-21).
///
/// The cache directory, not documents: the system may reclaim it, and nothing
/// is lost when it does — a synced recording is still on the server and a
/// queued one is still in the outbox directory, which this is not.
final audioCacheDirProvider = FutureProvider<Directory>((ref) async {
  final base = await getApplicationCacheDirectory();
  return Directory(p.join(base.path, 'audio'));
});

/// Downloads a synced recording's audio so it can be played (MA-21).
final audioApiProvider = Provider.family<AudioApi?, String>((ref, origin) {
  final client = ref.watch(apiClientProvider(origin)).valueOrNull;
  final dir = ref.watch(audioCacheDirProvider).valueOrNull;
  if (client == null || dir == null) return null;
  return AudioApi(client, cacheDir: dir);
});

/// Wraps a queued recording's raw capture so it can be played (MA-21).
///
/// No client and no origin: a recording that has not uploaded is on this phone
/// and nowhere else, and playing it has to work with the radio off.
final localAudioProvider = Provider<LocalAudio?>((ref) {
  final dir = ref.watch(audioCacheDirProvider).valueOrNull;
  return dir == null ? null : LocalAudio(cacheDir: dir);
});

/// The connection check (MA-27), ready to run.
///
/// Null until the client, the device id and the credential store all exist —
/// the account screen hides the card rather than offering a button that can
/// only fail.
final connectionCheckProvider = Provider.family<ConnectionCheck?, String>((
  ref,
  origin,
) {
  final client = ref.watch(apiClientProvider(origin)).valueOrNull;
  final deviceId = ref.watch(installIdProvider).valueOrNull;
  if (client == null || deviceId == null) return null;
  final credentials = ref.watch(credentialStoreProvider);
  return ConnectionCheck(
    origin: origin,
    // Through the client, not a bare Dio: this has to fail the same way the
    // upload does, over the same certificate trust and the same error mapping.
    // A check that reached servers the uploads cannot would be worse than none.
    checkHealth: () => client.send(
      (dio) => dio.get('/health'),
      decode: (body) => body is Map
          ? body.map((k, v) => MapEntry('$k', v))
          : <String, dynamic>{},
    ),
    deviceToken: () => credentials.deviceToken(origin),
    ingest: IngestApi(client),
    deviceId: deviceId,
  );
});

/// The outbox survives an expired session, which can be followed by sign-in
/// to a different account. Only the original origin and user may retry.
final deletionAccountProvider = Provider.family<String?, String>((ref, origin) {
  final state = ref.watch(signinControllerProvider);
  final user = state.user;
  return state.origin == origin && user != null ? '$origin#${user.id}' : null;
});

/// The upload half of the app, actually running.
///
/// Nothing built one of these before, which is why a recording could reach the
/// outbox and stop there. It is `autoDispose` and keyed by origin so that
/// signing out — or switching servers — tears down the worker along with the
/// shell that was watching it, rather than leaving one retrying against a
/// server this phone no longer has a session on.
final syncServiceProvider = Provider.autoDispose.family<SyncService?, String>((
  ref,
  origin,
) {
  final client = ref.watch(apiClientProvider(origin)).valueOrNull;
  final devices = ref.watch(deviceApiProvider(origin));
  final deviceId = ref.watch(installIdProvider).valueOrNull;
  final dir = ref.watch(recordingsDirProvider).valueOrNull;
  if (client == null || devices == null || deviceId == null || dir == null) {
    return null;
  }

  final db = ref.watch(databaseProvider);
  final accountId = ref.watch(
    signinControllerProvider.select((s) => s.user?.id),
  );
  final recordings = RecordingsApi(client);
  final service = SyncService(
    worker: UploadWorker(
      db: db,
      ingest: IngestApi(client),
      deviceId: deviceId,
      // A token the server has revoked is not a transient failure, and
      // retrying it for ever stalls everything behind it. Forget it and pair
      // again — MA-03's own acceptance is that the phone recovers by itself.
      onUnauthorized: () async {
        try {
          await devices.forgetLocalToken();
          await devices.ensureToken();
          return true;
        } catch (_) {
          return false;
        }
      },
    ),
    outbox: db.localRecordingsDao,
    recordings: recordings,
    deletionAccount: ref.watch(deletionAccountProvider(origin)),
    cancelUpload: accountId == null
        ? null
        : (uid) => recordings.cancelUpload(uid, accountId),
    playbackPathsFor: (uid) async {
      final cache = await ref.read(audioCacheDirProvider.future);
      return LocalAudio(cacheDir: cache).filesFor(uid).map((file) => file.path);
    },
    listAudioFiles: () => audioFilesIn(dir),
    startedAtOf: fileModifiedAt,
    // Trigger 3: an upload finished and the note exists.
    onChanged: () => ref.read(librarySyncProvider(origin)).refresh().ignore(),
  );
  ref.onDispose(service.dispose);
  unawaited(service.start());
  return service;
});

/// The sign-out sequence (MA-16).
///
/// Assembled here because it needs one of nearly everything — the session, the
/// pairing, the database and the audio directory — and a screen that had to
/// gather those itself could quietly be given the wrong one.
final signOutProvider = Provider.family<SignOut?, String>((ref, origin) {
  final client = ref.watch(apiClientProvider(origin)).valueOrNull;
  final devices = ref.watch(deviceApiProvider(origin));
  final dir = ref.watch(recordingsDirProvider).valueOrNull;
  if (client == null || devices == null || dir == null) return null;
  return SignOut(
    revokeDevice: devices.revokeThisDevice,
    endSession: AuthApi(client).logout,
    credentials: ref.watch(credentialStoreProvider),
    database: ref.watch(databaseProvider),
    recordingsDir: Directory(dir),
    audioCacheDir: ref.watch(audioCacheDirProvider).valueOrNull,
  );
});
