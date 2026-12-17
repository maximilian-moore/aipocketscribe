import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../db/tables.dart';
import 'dio_client.dart';

/// The upload half of the device contract (MA-ADR-03).
///
/// Deliberately thin. `POST /ingest` already does everything the phone needs —
/// it is idempotent on `(uid, seq)`, resets on `seq == 0`, assembles on
/// `final=true`, and `GET /device/uploads/{uid}` reports the first missing
/// sequence number. That is a complete resumable protocol, written for the
/// ESP32 and inherited free. Nothing here invents anything on top of it.
class IngestApi {
  IngestApi(this._client);

  final PsApiClient _client;

  /// Send one chunk.
  ///
  /// `seq` counts from 0 with no gaps, and `isFinal` is true on the last chunk
  /// and only the last. The server assembles when it sees that flag, so an
  /// upload without one is never turned into a note.
  Future<void> sendChunk({
    required String uid,
    required int seq,
    required Uint8List data,
    required bool isFinal,
    required RecordingMode mode,
    required DateTime startedAt,
    required String deviceId,
    int durationS = 0,
  }) {
    return _client.send(
      (dio) => dio.post(
        '/ingest',
        data: FormData.fromMap({
          'device_id': deviceId,
          'recording_uid': uid,
          'mode': mode.name,
          'seq': seq,
          'final': isFinal.toString(),
          // Raw PCM, not a container (MA-ADR-04). The server prepends a WAV
          // header when it needs one.
          'audio_ext': 'pcm',
          'duration_s': durationS,
          'started_at': startedAt.toUtc().toIso8601String(),
          'chunk': MultipartFile.fromBytes(data, filename: '$uid.$seq.pcm'),
        }),
      ),
      decode: (_) {},
    );
  }

  /// Where to resume from, after a drop.
  Future<ResumePoint> resumePoint(String uid) {
    return _client.send(
      (dio) => dio.get('/device/uploads/$uid'),
      decode: (body) => ResumePoint.fromJson(body),
    );
  }

  /// Throw away whatever the server has buffered under [uid].
  ///
  /// Only the connection check uses this, to take back the chunk it sent to
  /// prove the upload path works (MA-27). The server refuses once a recording
  /// has been assembled under the uid, so this can never reach a real
  /// recording's audio.
  Future<void> discardUpload(String uid) {
    return _client.send(
      (dio) => dio.delete('/device/uploads/$uid'),
      decode: (_) {},
    );
  }
}

/// What the server already holds for a recording.
class ResumePoint {
  const ResumePoint({
    required this.nextSeq,
    required this.bytes,
    required this.complete,
  });

  factory ResumePoint.fromJson(dynamic body) {
    final map = body is Map ? body : const {};
    return ResumePoint(
      nextSeq: (map['next_seq'] as num?)?.toInt() ?? 0,
      bytes: (map['bytes'] as num?)?.toInt() ?? 0,
      complete: map['complete'] as bool? ?? false,
    );
  }

  /// The first chunk the server does *not* have, counting from 0 and stopping
  /// at the first gap.
  final int nextSeq;

  /// The size of that contiguous run.
  final int bytes;

  /// The recording was already assembled. Nothing left to send.
  final bool complete;

  /// Is it safe to continue from [nextSeq] with chunks of [chunkBytes]?
  ///
  /// **This check is the whole point of the resume probe.** The server counts
  /// chunks, not bytes, so if a previous attempt used a different chunk size
  /// its `next_seq` means something different — continuing from it would skip
  /// or duplicate audio, and the recording would be silently wrong rather than
  /// visibly broken. If the arithmetic does not agree, start again from zero.
  bool canResumeWith(int chunkBytes) =>
      nextSeq > 0 && bytes == nextSeq * chunkBytes;
}
