import 'dart:async';

import 'package:just_audio/just_audio.dart';

/// Playing back a recording, behind a seam (MA-21).
///
/// An interface rather than `AudioPlayer` directly, for the same reason
/// [Microphone] is one: a widget test has no platform channels, and a player
/// that cannot be faked is a player whose screen cannot be tested at all.
abstract interface class AudioPlayback {
  /// Where the playhead is now. Drives the scrub bar.
  Stream<Duration> get position;

  /// Whether audio is coming out. False while paused, stopped or loading.
  Stream<bool> get playing;

  /// Fires once when the recording reaches its end.
  Stream<void> get completed;

  /// How long the loaded file plays for. Null until one is loaded.
  Duration? get duration;

  bool get isPlaying;

  /// Load a local file, replacing whatever was loaded. Returns its duration.
  Future<Duration?> load(String path);

  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration to);

  /// 1.0 is as recorded. The note sheet offers 1×, 1.5× and 2×.
  Future<void> setSpeed(double speed);

  Future<void> dispose();
}

/// [AudioPlayback] over `just_audio`.
///
/// **Only ever given a local file.** Nothing here takes a URL, and that is a
/// deliberate constraint rather than an omission: a media player uses its own
/// HTTP stack, so it would carry neither the `X-Device-Token` header the API
/// client adds nor the trust-on-first-use certificate gate — and on a
/// self-hosted server with a self-signed certificate, streaming playback would
/// fail with an error nothing could explain. `AudioApi` downloads through the
/// same dio client the uploads use, and hands a path to this.
class JustAudioPlayback implements AudioPlayback {
  JustAudioPlayback({AudioPlayer? player}) : _player = player ?? AudioPlayer();

  final AudioPlayer _player;

  @override
  Stream<Duration> get position => _player.positionStream;

  @override
  Stream<bool> get playing => _player.playingStream;

  /// `processingState` reaching `completed` is the end of the file. Mapped to
  /// a bare event because nothing downstream cares about the state machine.
  @override
  Stream<void> get completed => _player.processingStateStream
      .where((state) => state == ProcessingState.completed)
      .map((_) {});

  @override
  Duration? get duration => _player.duration;

  @override
  bool get isPlaying => _player.playing;

  @override
  Future<Duration?> load(String path) => _player.setFilePath(path);

  @override
  Future<void> play() => _player.play();

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> seek(Duration to) => _player.seek(to);

  @override
  Future<void> setSpeed(double speed) => _player.setSpeed(speed);

  @override
  Future<void> dispose() => _player.dispose();
}
