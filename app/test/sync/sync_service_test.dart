/// The wiring MA-08 was missing.
///
/// `UploadWorker` was built, tested nine ways, and never constructed. These
/// tests are about the other half of the sentence: something has to decide
/// when the worker runs, and something has to ask the server whether the note
/// arrived — otherwise a recording reaches the outbox and stays there while
/// every visible part of the app reports that it is on its way.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketscribe/api/failures.dart';
import 'package:pocketscribe/api/ingest_api.dart';
import 'package:pocketscribe/api/recordings_api.dart';
import 'package:pocketscribe/db/database.dart';
import 'package:pocketscribe/db/tables.dart';
import 'package:pocketscribe/sync/sync_service.dart';
import 'package:pocketscribe/sync/upload_worker.dart';

const chunkBytes = 1000;

class FakeIngest implements IngestApi {
  final List<({String uid, int seq, bool isFinal})> sent = [];

  /// Uids that should fail on their first chunk, once each.
  final Set<String> failOn = {};

  /// When set, a chunk with this seq waits for [gate] before it is taken, so a
  /// test can act while an upload is in flight.
  int? holdSeq;
  Completer<void>? gate;
  final Completer<void> held = Completer<void>();

  /// When true, the held chunk fails once [gate] opens instead of being taken.
  bool failHeld = false;

  @override
  Future<void> sendChunk({
    required String uid,
    required int seq,
    required Uint8List data,
    required bool isFinal,
    required RecordingMode mode,
    required DateTime startedAt,
    required String deviceId,
    int durationS = 0,
  }) async {
    if (failOn.remove(uid)) {
      throw const NetworkFailure('dropped');
    }
    final g = gate;
    if (g != null && seq == holdSeq) {
      if (!held.isCompleted) held.complete();
      await g.future;
      if (failHeld) {
        failHeld = false;
        throw const NetworkFailure('dropped');
      }
    }
    sent.add((uid: uid, seq: seq, isFinal: isFinal));
  }

  final List<String> discarded = [];

  @override
  Future<void> discardUpload(String uid) async => discarded.add(uid);

  @override
  Future<ResumePoint> resumePoint(String uid) async =>
      const ResumePoint(nextSeq: 0, bytes: 0, complete: false);
}

/// `/api/recordings/{uid}/progress`, answering only the question the service
/// asks it: has this become a note yet?
class FakeRecordings implements RecordingsApi {
  final Map<String, int> noteIds = {};
  final List<String> asked = [];
  bool unreachable = false;

  /// Thrown instead of answering, when set.
  Object? failure;

  /// The transcript stage reported, per uid. Defaults to `done`.
  final Map<String, String> transcriptStage = {};

  @override
  Future<RecordingProgress> progress(String uid) async {
    asked.add(uid);
    if (unreachable) throw const UnreachableFailure();
    final f = failure;
    if (f != null) throw f;
    return RecordingProgress(
      uid: uid,
      upload: const UploadProgress(complete: true),
      transcript: StageProgress(stage: transcriptStage[uid] ?? 'done'),
      enrich: const StageProgress(stage: 'done'),
      noteId: noteIds[uid],
    );
  }

  @override
  Future<DraftTranscript> draft(String uid) async => DraftTranscript.empty;
}

late PsDatabase db;
late FakeIngest ingest;
late FakeRecordings recordings;
late Map<String, Uint8List> files;
late List<String> deleted;

UploadWorker _worker({Future<void> Function(Duration)? sleep}) => UploadWorker(
  db: db,
  ingest: ingest,
  deviceId: 'phone-1',
  chunkBytes: chunkBytes,
  readFile: (path) async {
    final bytes = files[path];
    if (bytes == null) throw StateError('no such file: $path');
    return bytes;
  },
  deleteFile: (path) async {
    deleted.add(path);
    files.remove(path);
  },
  sleep: sleep ?? (_) async {},
);

SyncService _service({
  UploadWorker? worker,
  Future<List<String>> Function()? listAudioFiles,
  void Function()? onChanged,
  Duration confirmInterval = const Duration(milliseconds: 20),
}) {
  return SyncService(
    worker: worker ?? _worker(),
    outbox: db.localRecordingsDao,
    recordings: recordings,
    listAudioFiles: listAudioFiles,
    startedAtOf: (_) => DateTime.utc(2026, 9, 3, 11),
    onChanged: onChanged,
    confirmInterval: confirmInterval,
    // The network watcher is a nudge, not an oracle. Held permanently "up" so
    // it never fires a transition and the triggers under test are the only
    // ones running.
    networkProbe: () async => true,
  );
}

Future<void> _queue(
  String uid, {
  RecordingMode mode = RecordingMode.quicknote,
  DateTime? consentAt,
  int bytes = 2500,
}) async {
  files['/tmp/$uid.pcm'] = Uint8List(bytes);
  await db.localRecordingsDao.enqueue(
    LocalRecordingsCompanion.insert(
      uid: uid,
      mode: mode,
      startedAt: DateTime.utc(2026, 9, 3, 12),
      filePath: '/tmp/$uid.pcm',
      consentAt: Value(consentAt),
    ),
  );
}

/// Let the outbox stream deliver and any drain it started finish.
Future<void> _settle() async {
  for (var i = 0; i < 8; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  setUp(() {
    db = PsDatabase.memory();
    ingest = FakeIngest();
    recordings = FakeRecordings();
    files = {};
    deleted = [];
  });
  tearDown(() => db.close());

  test(
    'BUG-002 failed file deletion never requeues audio after restart',
    () async {
      final dir = await Directory.systemTemp.createTemp('ps-delete-');
      addTearDown(() => dir.delete(recursive: true));
      await db.close();
      final databaseFile = File('${dir.path}/test.sqlite');
      db = PsDatabase(NativeDatabase(databaseFile));
      final pcm = await File('${dir.path}/a.pcm').writeAsBytes([1, 2]);
      final part = await File('${dir.path}/cached.wav.part')
          .writeAsBytes([1, 2]);
      final wav = await File('${dir.path}/cached.wav').writeAsBytes([1, 2]);
      await db.localRecordingsDao.enqueue(
        LocalRecordingsCompanion.insert(
          uid: 'a',
          mode: RecordingMode.quicknote,
          startedAt: DateTime.utc(2026, 12, 17),
          filePath: pcm.path,
          state: const Value(RecordingState.processing),
        ),
      );
      var refuseUnlink = true;
      SyncService makeService() => SyncService(
        worker: UploadWorker(db: db, ingest: ingest, deviceId: 'test-phone'),
        outbox: db.localRecordingsDao,
        recordings: recordings,
        listAudioFiles: () async => [if (pcm.existsSync()) pcm.path],
        startedAtOf: (_) => DateTime.utc(2026, 12, 17),
        playbackPathsFor: (_) => [wav.path, part.path],
        deleteFile: (path) async {
          if (path == pcm.path && refuseUnlink) {
            throw FileSystemException('injected unlink failure', path);
          }
          final file = File(path);
          if (await file.exists()) await file.delete();
        },
      );
      final before = makeService();
      await before.deletePending('a', cancelOnServer: false);
      await before.kick();
      expect(pcm.existsSync(), isTrue);
      expect(wav.existsSync(), isFalse);
      expect(part.existsSync(), isFalse);
      before.stop();
      await db.close();

      db = PsDatabase(NativeDatabase(databaseFile));
      final restarted = makeService();
      addTearDown(restarted.stop);
      await restarted.start();
      expect(await db.localRecordingsDao.nextPending(), isNull);
      expect(ingest.sent, isEmpty);
      refuseUnlink = false;
      await restarted.kick();
      expect(pcm.existsSync(), isFalse);
      expect(await db.localRecordingsDao.byUid('a'), isNull);
    },
  );

  test(
    'BUG-001 final acknowledgement cannot undo an offline cancellation',
    () async {
      await _queue('a', bytes: chunkBytes);
      final gate = Completer<void>();
      ingest
        ..holdSeq = 0
        ..gate = gate;
      final requests = <String>[];
      var online = false;
      SyncService makeService(String account) => SyncService(
        worker: _worker(),
        outbox: db.localRecordingsDao,
        recordings: recordings,
        deletionAccount: account,
        deleteFile: (path) async => files.remove(path),
        cancelUpload: (uid) async {
          requests.add('$account/$uid');
          if (!online) throw const NetworkFailure();
        },
      );
      final service = makeService('original');
      addTearDown(service.stop);
      final firstKick = service.kick();
      await ingest.held.future;
      await service.deletePending('a', cancelOnServer: true);
      gate.complete();
      await firstKick;
      await service.kick();
      expect(ingest.sent.single.isFinal, isTrue);
      expect(
        (await db.localRecordingsDao.byUid('a'))!.state,
        RecordingState.deleting,
      );
      expect(files, isEmpty);
      expect(requests, isNotEmpty);

      service.stop();
      online = true;
      final otherAccount = makeService('different');
      await otherAccount.kick();
      otherAccount.stop();
      expect(requests, everyElement('original/a'));
      expect(await db.localRecordingsDao.byUid('a'), isNotNull);

      final originalAccount = makeService('original');
      addTearDown(originalAccount.stop);
      await originalAccount.kick();
      expect(await db.localRecordingsDao.byUid('a'), isNull);
      expect(ingest.sent, hasLength(1));
    },
  );

  test('a recording already in the outbox is uploaded on start', () async {
    // The bug, in one line: this is what never happened. A recording made
    // before the app was last closed sat in `queued` for ever.
    await _queue('a');
    final service = _service();
    addTearDown(service.dispose);

    await service.start();

    expect(ingest.sent.map((c) => c.seq), [0, 1, 2]);
    final row = await db.localRecordingsDao.byUid('a');
    expect(row!.state, RecordingState.processing);
  });

  test(
    'a recording queued while running is uploaded without a nudge',
    () async {
      final service = _service();
      addTearDown(service.dispose);
      await service.start();
      expect(ingest.sent, isEmpty);

      await _queue('a');
      await _settle();

      expect(ingest.sent.map((c) => c.uid), everyElement('a'));
      expect(ingest.sent, isNotEmpty);
    },
  );

  test('the note arriving is what releases the local audio', () async {
    await _queue('a');
    final service = _service();
    addTearDown(service.dispose);

    // Uploaded, but the server has not made a note of it yet.
    recordings.noteIds.clear();
    await service.start();
    expect(deleted, isEmpty, reason: 'audio is the durable copy until then');
    expect((await db.localRecordingsDao.byUid('a'))!.noteId, isNull);

    // Now it has.
    recordings.noteIds['a'] = 42;
    await service.kick();

    final row = await db.localRecordingsDao.byUid('a');
    expect(row!.state, RecordingState.done);
    expect(row.noteId, 42);
    expect(deleted, ['/tmp/a.pcm']);
  });

  test('an unreachable server keeps the audio and tries again', () async {
    await _queue('a');
    recordings.unreachable = true;
    final service = _service();
    addTearDown(service.dispose);

    await service.start();
    expect(deleted, isEmpty);
    expect(
      (await db.localRecordingsDao.byUid('a'))!.state,
      RecordingState.processing,
    );

    recordings
      ..unreachable = false
      ..noteIds['a'] = 7;
    await service.kick();
    expect(
      (await db.localRecordingsDao.byUid('a'))!.state,
      RecordingState.done,
    );
  });

  test(
    'the confirm timer runs only while something is waiting on it',
    () async {
      final service = _service();
      addTearDown(service.dispose);
      await service.start();
      await _settle();
      expect(
        recordings.asked,
        isEmpty,
        reason: 'an empty outbox must not poll the server on a timer',
      );

      await _queue('a');
      recordings.noteIds['a'] = 5;
      await _settle();
      expect(recordings.asked, contains('a'));

      // Confirmed and gone. The timer stops with it.
      await _settle();
      final after = recordings.asked.length;
      await _settle();
      expect(recordings.asked, hasLength(after));
    },
  );

  test('audio left by a killed process is claimed at start-up', () async {
    // A file with no row is a recording the process died in the middle of.
    // Architecture §6 promises it is recoverable; nothing collected it.
    files['/tmp/orphan.pcm'] = Uint8List(1200);
    final service = _service(listAudioFiles: () async => ['/tmp/orphan.pcm']);
    addTearDown(service.dispose);

    await service.start();

    final row = await db.localRecordingsDao.byUid('orphan');
    expect(row, isNotNull);
    expect(
      row!.mode,
      RecordingMode.quicknote,
      reason: 'never a meeting: there is no record of consent for it',
    );
    expect(ingest.sent.map((c) => c.uid), everyElement('orphan'));
  });

  test('stop ends the service, and nothing runs after it', () async {
    final service = _service();
    await service.start();
    service.stop();

    await _queue('a');
    await _settle();
    await service.kick();

    expect(ingest.sent, isEmpty);
  });

  test('a delivered note tells the library it is stale', () async {
    var told = 0;
    await _queue('a');
    recordings.noteIds['a'] = 3;
    final service = _service(onChanged: () => told++);
    addTearDown(service.dispose);

    await service.start();
    expect(told, 1);

    // Nothing changed the second time round, so nothing is announced.
    await service.kick();
    expect(told, 1);
  });

  group('BL-006 reconciling stuck rows', () {
    Future<void> uploaded(String uid) async {
      await _queue(uid);
      await db.localRecordingsDao.markProcessing(uid);
    }

    test('BL-006-T05 a server transcription failure marks the row failed and '
        'keeps the audio', () async {
      await uploaded('a');
      recordings.transcriptStage['a'] = 'failed';
      final service = _service();
      addTearDown(service.dispose);

      await service.start();
      await _settle();

      final row = await db.localRecordingsDao.byUid('a');
      expect(row!.state, RecordingState.failed);
      expect(row.lastError, contains('Server transcription failed'));
      expect(deleted, isEmpty, reason: 'audio is never auto-deleted');
      expect(files.containsKey('/tmp/a.pcm'), isTrue);

      // Nothing is left in processing, so the confirm timer stops asking.
      await _settle();
      final after = recordings.asked.length;
      await _settle();
      await _settle();
      expect(recordings.asked, hasLength(after));
    });

    test('BL-006-T05 a 404 from the server marks the row failed and keeps '
        'the audio', () async {
      await uploaded('a');
      recordings.failure = const ServerFailure.withStatus(404, 'not found');
      final service = _service();
      addTearDown(service.dispose);

      await service.start();
      await _settle();

      final row = await db.localRecordingsDao.byUid('a');
      expect(row!.state, RecordingState.failed);
      expect(row.lastError, contains('no longer has this recording'));
      expect(deleted, isEmpty);
      expect(files.containsKey('/tmp/a.pcm'), isTrue);

      await _settle();
      final after = recordings.asked.length;
      await _settle();
      await _settle();
      expect(recordings.asked, hasLength(after));
    });

    for (final (name, failure) in [
      ('unreachable', const UnreachableFailure() as Object),
      ('network', const NetworkFailure('dropped')),
      ('server 500', const ServerFailure.withStatus(500, 'boom')),
    ]) {
      test('BL-006-T06 a transient $name failure leaves the row in '
          'processing', () async {
        await uploaded('a');
        recordings.failure = failure;
        final service = _service();
        addTearDown(service.dispose);

        await service.start();
        await _settle();

        final row = await db.localRecordingsDao.byUid('a');
        expect(row!.state, RecordingState.processing);
        expect(row.lastError, isNull);
        expect(deleted, isEmpty);
        expect(recordings.asked, contains('a'));
      });
    }

    test('BL-006-T04 start recovers an interrupted uploading row and resumes '
        'the upload', () async {
      await _queue('a');
      // A killed process left it mid-upload, one chunk acknowledged.
      await db.localRecordingsDao.markChunkAcked('a', 0);
      expect(
        (await db.localRecordingsDao.byUid('a'))!.state,
        RecordingState.uploading,
      );

      final service = _service();
      addTearDown(service.dispose);
      await service.start();

      expect(ingest.sent.map((c) => c.seq), [1, 2]);
      expect(
        (await db.localRecordingsDao.byUid('a'))!.state,
        RecordingState.processing,
      );
    });

    test('BL-006-T04 concurrent kicks during an in-flight chunk leave the '
        'active row uploading', () async {
      await _queue('a');
      ingest
        ..holdSeq = 1
        ..gate = Completer<void>();
      final service = _service();
      addTearDown(service.dispose);

      final starting = service.start();
      await ingest.held.future;
      // Chunk 0 is acknowledged, chunk 1 is on the wire.
      expect(
        (await db.localRecordingsDao.byUid('a'))!.state,
        RecordingState.uploading,
      );

      await Future.wait([service.kick(), service.kick()]);
      await _settle();
      expect(
        (await db.localRecordingsDao.byUid('a'))!.state,
        RecordingState.uploading,
        reason: 'only the drain owner resets, and only at drain start',
      );

      ingest.gate!.complete();
      await starting;
      await _settle();
      expect(ingest.sent.map((c) => c.seq), [0, 1, 2]);
      expect(
        (await db.localRecordingsDao.byUid('a'))!.state,
        RecordingState.processing,
      );
    });

    test('BL-006-T04 a rebuilt service waits for the old worker before '
        'resetting its in-flight row', () async {
      await _queue('a');
      ingest
        ..holdSeq = 1
        ..gate = Completer<void>();
      final old = _service();
      final starting = old.start();
      await ingest.held.future;
      // The provider rebuilds: the old service stops with chunk 1 on the wire.
      old.dispose();

      final rebuilt = _service();
      addTearDown(rebuilt.dispose);
      final restarting = rebuilt.start();
      await _settle();
      expect(
        (await db.localRecordingsDao.byUid('a'))!.state,
        RecordingState.uploading,
        reason: 'the new drain must not reset a row the old one still owns',
      );
      expect(ingest.sent.map((c) => c.seq), [0]);

      ingest.gate!.complete();
      await starting;
      await restarting;
      await _settle();
      // Chunk 1 is sent once, by the old worker; the new one carries on.
      expect(ingest.sent.map((c) => c.seq), [0, 1, 2]);
      expect(
        (await db.localRecordingsDao.byUid('a'))!.state,
        RecordingState.processing,
      );
    });

    test('BL-006-T04 a stopped worker whose in-flight chunk fails does not '
        'make the rebuilt service wait out its backoff', () async {
      await _queue('a');
      ingest
        ..holdSeq = 1
        ..gate = Completer<void>()
        ..failHeld = true;
      // The old worker's backoff would never end on its own.
      final old = _service(
        worker: _worker(sleep: (_) => Completer<void>().future),
      );
      final starting = old.start();
      await ingest.held.future;
      old.dispose();

      final rebuilt = _service();
      addTearDown(rebuilt.dispose);
      final restarting = rebuilt.start();
      ingest.gate!.complete();
      await starting.timeout(const Duration(seconds: 5));
      await restarting.timeout(const Duration(seconds: 5));
      await _settle();
      expect(
        (await db.localRecordingsDao.byUid('a'))!.state,
        RecordingState.processing,
      );
    });
  });
}
