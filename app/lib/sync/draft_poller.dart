import 'dart:async';

import 'package:flutter/foundation.dart';

import '../api/recordings_api.dart';

/// Polls the live draft transcript while a recording is in progress (MA-11).
///
/// **Nothing constructs one of these today (MA-28).** The recording screen did,
/// and the panel it fed was always empty: the phone uploads when a recording
/// stops, so the uid it polled was one the server had never heard of. This is
/// kept, working and tested, because MA-29 — uploading chunks during capture —
/// is where it becomes true, and the backend half is already built. See
/// `docs/MOBILE_APP_ARCHITECTURE.md`, MA-ADR-05.
///
/// **A poll failure is not a recording failure.** The network is not required
/// for recording to continue — the audio is already on disk — so nothing here
/// is allowed to throw into a build, stop a timer, or surface an error on a
/// screen whose only job at that moment is to keep capturing. A dropped
/// connection means the text stops growing, and that is all it means.
class DraftPoller extends ValueNotifier<DraftTranscript> {
  DraftPoller({
    required this.api,
    required this.uid,
    this.interval = const Duration(seconds: 3),
  }) : super(DraftTranscript.empty);

  final RecordingsApi api;
  final String uid;
  final Duration interval;

  Timer? _timer;
  bool _inFlight = false;
  bool _disposed = false;

  /// Consecutive failures. Exposed so a screen can say "not connected" after a
  /// run of them, rather than on the first — a single missed poll on a phone
  /// is normal and not worth mentioning.
  int get consecutiveFailures => _failures;
  int _failures = 0;

  void start() {
    if (_timer != null) return;
    unawaited(_poll());
    _timer = Timer.periodic(interval, (_) => unawaited(_poll()));
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  Future<void> _poll() async {
    // A slow answer must not stack up behind itself. Skipping is right: the
    // next tick asks the same question, and the answer is cumulative anyway.
    if (_inFlight || _disposed) return;
    _inFlight = true;
    try {
      final next = await api.draft(uid);
      if (_disposed) return;
      _failures = 0;
      // Only ever forward. A server that briefly answers with less than it
      // did before must not make the words on screen go backwards.
      if (next.isFinal || next.throughS >= value.throughS) {
        value = next;
      }
    } catch (_) {
      _failures++;
      // Deliberately silent. See the class comment: the recording continues,
      // and the screen keeps whatever text it already had.
    } finally {
      _inFlight = false;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    stop();
    super.dispose();
  }
}

/// Polls the processing stages after a recording has stopped (MA-12).
///
/// Same rules, plus one: **stages never move backwards.** Two polls can arrive
/// out of order, and a progress screen that steps back a stage reads as
/// something having gone wrong when nothing has.
class ProgressPoller extends ValueNotifier<RecordingProgress?> {
  ProgressPoller({
    required this.api,
    required this.uid,
    this.interval = const Duration(seconds: 3),
  }) : super(null);

  final RecordingsApi api;
  final String uid;
  final Duration interval;

  Timer? _timer;
  bool _inFlight = false;
  bool _disposed = false;
  int _failures = 0;

  int get consecutiveFailures => _failures;

  /// Ordered, so "later" is a question with an answer.
  static const _transcriptOrder = ['draft', 'final', 'done', 'failed'];
  static const _enrichOrder = [
    'waiting',
    'running',
    'done',
    'unavailable',
    'failed',
  ];

  void start() {
    if (_timer != null) return;
    unawaited(_poll());
    _timer = Timer.periodic(interval, (_) => unawaited(_poll()));
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  Future<void> _poll() async {
    if (_inFlight || _disposed) return;
    _inFlight = true;
    try {
      final next = await api.progress(uid);
      if (_disposed) return;
      _failures = 0;
      value = _merge(value, next);
      // Nothing further will arrive, so stop asking. A note means the pipeline
      // finished; a failed transcript means it ended without one, and enrich
      // is reported failed alongside it. Polling on past either is a timer
      // burning battery on a screen the user has almost certainly left.
      if (value!.noteId != null || value!.transcript.isFailed) stop();
    } catch (_) {
      _failures++;
    } finally {
      _inFlight = false;
    }
  }

  /// Keep whichever of the two is further along, stage by stage.
  RecordingProgress _merge(RecordingProgress? current, RecordingProgress next) {
    if (current == null) return next;
    return RecordingProgress(
      uid: next.uid,
      upload: current.upload.complete && !next.upload.complete
          ? current.upload
          : next.upload,
      transcript: _later(current.transcript, next.transcript, _transcriptOrder),
      enrich: _later(current.enrich, next.enrich, _enrichOrder),
      noteId: next.noteId ?? current.noteId,
    );
  }

  StageProgress _later(
    StageProgress current,
    StageProgress next,
    List<String> order,
  ) {
    final a = order.indexOf(current.stage);
    final b = order.indexOf(next.stage);
    if (b > a) return next;
    if (b < a) return current;
    // Same stage: keep the larger percentage, so a bar never retreats either.
    if (next.percent == null) return current;
    if (current.percent == null) return next;
    return next.percent! >= current.percent! ? next : current;
  }

  @override
  void dispose() {
    _disposed = true;
    stop();
    super.dispose();
  }
}
