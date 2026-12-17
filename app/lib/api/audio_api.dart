import 'dart:io';

import 'package:dio/dio.dart';

import '../audio/wav.dart';
import 'dio_client.dart';
import 'failures.dart';

/// Getting a recording's audio onto this phone so it can be played (MA-21).
///
/// **Everything is played from a local file, never streamed.** A media player
/// uses its own HTTP stack: it would not carry the `X-Device-Token` header the
/// client's interceptor adds, and it would not honour the trust-on-first-use
/// certificate gate — so on a self-hosted server with a self-signed
/// certificate, streaming playback fails with an error nothing can explain.
/// Downloading through the same dio client the uploads use reuses the auth, the
/// certificate trust and the error mapping, and leaves exactly one playback
/// path for both a queued recording and a synced one.
class AudioApi {
  AudioApi(this._client, {required this.cacheDir});

  final PsApiClient _client;

  /// Where downloaded audio is kept. The app's cache directory, so the system
  /// may reclaim it and nothing is lost when it does — the server still has it.
  final Directory cacheDir;

  File fileFor(String uid) => File('${cacheDir.path}/$uid.wav');

  /// The recording's audio as a playable local file.
  ///
  /// Cached by uid. A recording's audio never changes once it is assembled, so
  /// a second play costs nothing and works offline.
  ///
  /// **Streamed to disk, never held in memory.** A 40-minute meeting is about
  /// 77 MB of PCM16, and reading it into a list and then writing that list out
  /// held two copies at once — a couple of hundred megabytes at the peak, on a
  /// phone, to play a file that is about to be read back off the disk anyway.
  Future<String> download(String uid) async {
    final cached = fileFor(uid);
    if (cached.existsSync() && cached.lengthSync() > 0) return cached.path;

    await cacheDir.create(recursive: true);
    // Downloaded under a temporary name and renamed, so a transfer interrupted
    // part way cannot leave a half file under the real name — which would be
    // cached as though it were the whole recording and play as a truncated one.
    final part = File('${cached.path}.part');
    try {
      await _client.send(
        (dio) => dio.download(
          '/device/recordings/$uid/audio',
          part.path,
          // The client is built with `validateStatus: (_) => true` so that
          // `send` can read an error body, but `download` writes whatever it
          // receives — including an error page — so this one call refuses a
          // non-2xx before anything reaches the file.
          options: Options(validateStatus: (s) => s != null && s < 400),
        ),
        decode: (_) {},
      );
    } catch (e) {
      if (part.existsSync()) {
        try {
          await part.delete();
        } on FileSystemException {
          // The next attempt overwrites it. Nothing was cached under the real
          // name, which is the part that matters.
        }
      }
      // A 404 here is not a server problem, it is the answer: this account has
      // no audio under that uid any more. Said in its own words, because a
      // download that streams to a file does not always give the client the
      // server's error body to read — and "the server had a problem handling
      // that" under a play button tells nobody anything.
      if (e is ServerFailure && e.status == 404) {
        throw const AudioMissing.onServer();
      }
      rethrow;
    }
    await part.rename(cached.path);
    return cached.path;
  }

  /// Drop a cached copy: the note was deleted, or the phone signed out.
  Future<void> evict(String uid) async {
    for (final file in [fileFor(uid), File('${fileFor(uid).path}.part')]) {
      if (file.existsSync()) {
        try {
          await file.delete();
        } on FileSystemException {
          // A cache entry that will not delete is not worth a failure: the
          // system reclaims this directory anyway.
        }
      }
    }
  }

  /// Everything this app has cached. Sign-out empties it.
  Future<void> evictAll() async {
    if (!cacheDir.existsSync()) return;
    try {
      await cacheDir.delete(recursive: true);
    } on FileSystemException {
      // As above.
    }
  }
}

/// Turning the phone's own headerless PCM into something playable (MA-21).
///
/// Separate from [AudioApi] because it touches no network: a queued recording
/// is on this phone and nowhere else, and playing it must work with the radio
/// off. That is the case that proves the microphone worked, so it is the case
/// that must not depend on a server.
class LocalAudio {
  LocalAudio({required this.cacheDir});

  final Directory cacheDir;

  File fileFor(String uid) => File('${cacheDir.path}/local-$uid.wav');

  List<File> filesFor(String uid) {
    final wav = fileFor(uid);
    return [wav, File('${wav.path}.part')];
  }

  /// A playable copy of the raw capture at [pcmPath].
  ///
  /// The recording itself is never modified. It is the durable copy of
  /// somebody's audio (MA-ADR-08) and it is still waiting to upload; rewriting
  /// it in place to add 44 bytes would change the file the upload worker is
  /// about to read and the byte count the outbox row already recorded.
  Future<String> playableCopy(
    String uid,
    String pcmPath, {
    Future<bool> Function()? mayRead,
  }) async {
    final source = File(pcmPath);
    if (await mayRead?.call() == false || !source.existsSync()) {
      throw const AudioMissing();
    }

    final [out, part] = filesFor(uid);
    final pcmBytes = source.lengthSync();
    // Rebuilt when the recording has grown — a file still being written, or a
    // cached copy from an earlier, shorter state.
    if (out.existsSync() &&
        out.lengthSync() == pcmBytes + Wav.headerBytes &&
        pcmBytes > 0) {
      return out.path;
    }

    // Already a container: the server's copy, or a recorder that uploaded one.
    // A second header would leave 44 bytes of noise at the front.
    final head = await source.openRead(0, 12).expand((c) => c).toList();
    if (Wav.hasHeader(head)) return pcmPath;

    await cacheDir.create(recursive: true);
    if (!source.existsSync()) throw const AudioMissing();
    try {
      final sink = part.openWrite();
      try {
        sink.add(Wav.header(pcmBytes));
        await sink.addStream(source.openRead());
        await sink.flush();
      } finally {
        await sink.close();
      }
      // A stream can finish from an open handle after the PCM was removed.
      // Check the deletion and publish without yielding back to file cleanup.
      if (await mayRead?.call() == false || !source.existsSync()) {
        throw const AudioMissing();
      }
      return part.renameSync(out.path).path;
    } catch (_) {
      try {
        await part.delete();
      } on FileSystemException {
        // Cleanup may have removed it already, or will retry from its marker.
      }
      rethrow;
    }
  }
}

/// The audio this recording names is not there.
///
/// Its own type because it has its own answer, and the two cases have
/// different ones: a file gone from the phone is unrecoverable, while audio
/// the server no longer holds may simply have been pruned by its retention
/// setting — the note and its transcript are unaffected either way.
class AudioMissing implements Exception {
  const AudioMissing() : onServer = false;
  const AudioMissing.onServer() : onServer = true;

  final bool onServer;

  static const message =
      'The audio file for this recording is not on this phone any more.';

  static const serverMessage =
      'The server no longer has the audio for this recording. The note and '
      'its transcript are unaffected.';

  String get sentence => onServer ? serverMessage : message;

  @override
  String toString() => sentence;
}
