import 'dio_client.dart';
import 'failures.dart';

/// The two endpoints the recording and processing screens live on (MA-09,
/// MA-10). Both are polled every three seconds while a recording is live
/// (MA-ADR-06), so both are cheap by contract.
class RecordingsApi {
  RecordingsApi(this._client);

  final PsApiClient _client;

  /// A transcript of what has been uploaded so far.
  Future<DraftTranscript> draft(String uid) {
    return _client.send(
      (dio) => dio.get('/api/recordings/$uid/draft'),
      decode: DraftTranscript.fromJson,
    );
  }

  /// The four stages behind the "writing it up" screen.
  Future<RecordingProgress> progress(String uid) {
    return _client.send(
      (dio) => dio.get('/api/recordings/$uid/progress'),
      decode: RecordingProgress.fromJson,
    );
  }
}

extension RecordingCancellation on RecordingsApi {
  /// Cancel an upload using the account session. The backend checks the
  /// expected owner even if the cookie changed after this request was queued.
  Future<void> cancelUpload(String uid, int accountId) => _client.send(
    (dio) => dio.delete(
      '/api/recordings/$uid/upload',
      queryParameters: {'account_id': accountId},
    ),
    decode: (body) {
      if (body is! Map || body['uid'] != uid || body['cancelled'] != true) {
        throw const ServerFailure('The server did not confirm the deletion.');
      }
    },
  );
}

/// What the server can transcribe of a recording so far.
///
/// [isFinal] is the field the UI turns on, and getting it wrong is the failure
/// this whole two-tier design has to avoid: a draft comes from a fast model
/// with no punctuation pass, and a user who mistakes one for the finished
/// transcript will quote it.
class DraftTranscript {
  const DraftTranscript({
    required this.uid,
    required this.text,
    required this.throughS,
    required this.model,
    required this.isFinal,
  });

  factory DraftTranscript.fromJson(dynamic body) {
    final map = body is Map ? body : const {};
    return DraftTranscript(
      uid: map['uid'] as String? ?? '',
      text: map['text'] as String? ?? '',
      throughS: (map['through_s'] as num?)?.toInt() ?? 0,
      model: map['model'] as String? ?? '',
      // Absent means draft. A missing field must never be read as "this is the
      // final transcript".
      isFinal: map['final'] as bool? ?? false,
    );
  }

  static const empty = DraftTranscript(
    uid: '',
    text: '',
    throughS: 0,
    model: '',
    isFinal: false,
  );

  final String uid;
  final String text;

  /// How much of the recording this text covers.
  final int throughS;

  /// Which model produced it — shown so the header is honest about which tier
  /// the words on screen came from.
  final String model;

  final bool isFinal;

  bool get hasText => text.trim().isNotEmpty;
}

/// How far along the server is.
class RecordingProgress {
  const RecordingProgress({
    required this.uid,
    required this.upload,
    required this.transcript,
    required this.enrich,
    this.noteId,
  });

  factory RecordingProgress.fromJson(dynamic body) {
    final map = body is Map ? body : const {};
    return RecordingProgress(
      uid: map['uid'] as String? ?? '',
      upload: UploadProgress.fromJson(map['upload']),
      transcript: StageProgress.fromJson(map['transcript']),
      enrich: StageProgress.fromJson(map['enrich']),
      noteId: (map['note_id'] as num?)?.toInt(),
    );
  }

  final String uid;
  final UploadProgress upload;
  final StageProgress transcript;
  final StageProgress enrich;

  /// Null until the note row exists. This is what the "open the draft note"
  /// button waits for.
  final int? noteId;
}

class UploadProgress {
  const UploadProgress({
    this.receivedChunks,
    this.totalChunks,
    this.complete = false,
  });

  factory UploadProgress.fromJson(dynamic body) {
    final map = body is Map ? body : const {};
    return UploadProgress(
      receivedChunks: (map['received_chunks'] as num?)?.toInt(),
      totalChunks: (map['total_chunks'] as num?)?.toInt(),
      complete: map['complete'] as bool? ?? false,
    );
  }

  /// Both are null once the upload is done: the server deletes the parts when
  /// it assembles, so afterwards the honest answer to "how many chunks" is
  /// that nobody knows any more. [complete] is the field to read.
  final int? receivedChunks;
  final int? totalChunks;
  final bool complete;
}

/// One stage of the pipeline.
class StageProgress {
  const StageProgress({required this.stage, this.percent});

  factory StageProgress.fromJson(dynamic body) {
    final map = body is Map ? body : const {};
    return StageProgress(
      stage: map['stage'] as String? ?? 'waiting',
      // **Null is a real answer, not a missing one.** The server reports a
      // stage without a percentage rather than inventing one, because a
      // fabricated bar that sticks at 99% is worse than no bar at all.
      percent: (map['percent'] as num?)?.toInt(),
    );
  }

  final String stage;
  final int? percent;

  bool get isDone => stage == 'done';
  bool get isFailed => stage == 'failed';
  bool get isUnavailable => stage == 'unavailable';
  bool get isWaiting => stage == 'waiting';
  bool get hasPercent => percent != null;
}
