import 'dart:io';
import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../audio/recorder.dart';
import '../../capture/capture_controller.dart';
import '../library/library_providers.dart';

/// Where recordings are written.
///
/// Application support, not a cache or temporary directory: the file is the
/// durable copy of a recording until the server confirms the note (MA-ADR-08),
/// and the OS is free to delete a cache directory whenever it is short of
/// space. Losing one of these loses audio.
final recordingsDirProvider = FutureProvider<String>((ref) async {
  final root = await getApplicationSupportDirectory();
  return p.join(root.path, 'recordings');
});

/// Every recording on disk, for the orphan sweep at start-up.
///
/// A file with no outbox row is audio from a process that was killed while it
/// was recording — the file is complete (MA-ADR-08) but the row is written
/// when recording stops, which that process never reached.
/// [UploadWorker.recoverOrphans] adopts these; this is how it finds them.
Future<List<String>> audioFilesIn(String dir) async {
  final directory = Directory(dir);
  if (!directory.existsSync()) return const [];
  return [
    await for (final entity in directory.list(followLinks: false))
      if (entity is File && entity.path.endsWith('.pcm')) entity.path,
  ];
}

/// When an orphaned file was recorded, as well as anything can know.
///
/// Its modification time, which for a file appended to throughout a recording
/// is when the recording *ended* rather than when it began. Wrong by the
/// length of the recording, and deliberately not corrected: the alternative is
/// inventing a start time from a duration nobody measured. A recovered
/// recording is dated close enough to sit in the right place in the library.
DateTime fileModifiedAt(String path) {
  try {
    return File(path).statSync().modified;
  } on FileSystemException {
    return DateTime.now();
  }
}

/// A uid for a new recording.
///
/// Generated on the phone before any network call, because the outbox row has
/// to exist before the first byte goes up. It only has to be unique within one
/// account — the server never looks one up without the owning account
/// alongside it — so time plus randomness is enough, and it avoids taking a
/// uuid dependency for one call site.
String newRecordingUid({DateTime? now, Random? random}) {
  final stamp = (now ?? DateTime.now()).toUtc().microsecondsSinceEpoch;
  final rand = (random ?? Random.secure()).nextInt(1 << 32);
  return 'ph-${stamp.toRadixString(36)}${rand.toRadixString(36)}';
}

/// Builds the microphone the capture controller opens.
///
/// The app uses [PsRecorder]. An end-to-end test overrides this with a
/// recorder that writes known PCM, so the suite does not need a second copy
/// of the capture wiring.
final recorderFactoryProvider = Provider<Recorder Function()>(
  (ref) => PsRecorder.new,
);

/// The capture state machine, wired to the real microphone and the real outbox.
///
/// One per app rather than one per screen: it owns the microphone, and a
/// second instance would be a second thing able to open it.
final captureControllerProvider = Provider<CaptureController?>((ref) {
  final dir = ref.watch(recordingsDirProvider).valueOrNull;
  if (dir == null) return null;
  final controller = CaptureController(
    recorder: ref.watch(recorderFactoryProvider)(),
    outbox: ref.watch(databaseProvider).localRecordingsDao,
    newUid: newRecordingUid,
    pathFor: (uid) => p.join(dir, '$uid.pcm'),
  );
  ref.onDispose(controller.dispose);
  return controller;
});
