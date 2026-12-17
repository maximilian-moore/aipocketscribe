import 'dart:async';

import 'package:flutter/material.dart';

import '../../api/audio_api.dart';
import '../../api/failures.dart';
import '../../audio/playback.dart';
import '../../theme/theme.dart';
import '../../theme/tokens.dart';

/// Where a recording's audio comes from, resolved when play is pressed.
///
/// One type for both cases because the player must not care which it got: the
/// point of MA-21 is that a queued recording and a synced one are equally
/// listenable, and a control that behaved differently for each would be a
/// worse answer than no control.
typedef AudioSource = Future<String> Function();

/// Listen to a recording (MA-21).
///
/// **This is the feature that makes the rest of the app checkable.** Until it
/// existed there was no way, from the phone, to find out whether a recording
/// held anything — the transcript came back from a server that had its own
/// reasons to be empty, and a silent microphone and a broken upload produced
/// the same nothing. Now the audio can be played where it was captured.
///
/// It loads on demand rather than on build: a note sheet opens far more often
/// than its audio is played, and a download per open would spend somebody's
/// data on a file they did not ask for.
class RecordingPlayer extends StatefulWidget {
  const RecordingPlayer({
    super.key,
    required this.source,
    required this.player,
    this.totalDuration,
    this.onError,
    this.canPlay,
  });

  /// Resolves to a local file path. May download; may throw [ApiFailure] or
  /// [AudioMissing].
  final AudioSource source;

  /// Built by the caller so a widget test can hand over a fake, and so two
  /// sheets cannot each own a player and both play at once.
  final AudioPlayback player;

  /// What the row already knows, shown before the file is loaded so the
  /// control is not a blank until the first byte arrives.
  final Duration? totalDuration;

  final void Function(Object error)? onError;
  final bool Function()? canPlay;

  @override
  State<RecordingPlayer> createState() => _RecordingPlayerState();
}

class _RecordingPlayerState extends State<RecordingPlayer> {
  static const _speeds = [1.0, 1.5, 2.0];

  StreamSubscription<Duration>? _positions;
  StreamSubscription<bool>? _playingChanges;
  StreamSubscription<void>? _completions;

  bool _loaded = false;
  bool _loading = false;
  bool _playing = false;
  Duration _position = Duration.zero;
  Duration? _duration;
  int _speed = 0;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _duration = widget.totalDuration;
    _positions = widget.player.position.listen((at) {
      if (mounted) setState(() => _position = at);
    });
    _playingChanges = widget.player.playing.listen((playing) {
      if (mounted) setState(() => _playing = playing);
    });
    _completions = widget.player.completed.listen((_) {
      // Back to the start, paused. A player that sits at the end with a full
      // bar makes the next press look like it did nothing.
      if (!mounted) return;
      unawaited(widget.player.pause());
      unawaited(widget.player.seek(Duration.zero));
      setState(() => _position = Duration.zero);
    });
  }

  @override
  void dispose() {
    unawaited(_positions?.cancel() ?? Future<void>.value());
    unawaited(_playingChanges?.cancel() ?? Future<void>.value());
    unawaited(_completions?.cancel() ?? Future<void>.value());
    unawaited(widget.player.dispose());
    super.dispose();
  }

  Future<void> _toggle() async {
    if (widget.canPlay?.call() == false) return;
    if (_playing) {
      await widget.player.pause();
      return;
    }
    if (!_loaded) {
      await _load();
      if (!_loaded) return;
    }
    if (mounted && widget.canPlay?.call() != false) {
      await widget.player.play();
    }
  }

  Future<void> _load() async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final path = await widget.source();
      if (!mounted || widget.canPlay?.call() == false) return;
      final duration = await widget.player.load(path);
      if (!mounted) return;
      setState(() {
        _loaded = true;
        _duration = duration ?? _duration;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _error = e);
      widget.onError?.call(e);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _cycleSpeed() async {
    final next = (_speed + 1) % _speeds.length;
    setState(() => _speed = next);
    await widget.player.setSpeed(_speeds[next]);
  }

  static String _clock(Duration d) {
    final m = d.inMinutes.toString().padLeft(2, '0');
    final s = (d.inSeconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final total = _duration ?? Duration.zero;
    final canScrub = _loaded && total > Duration.zero;
    final progress = canScrub
        ? (_position.inMilliseconds / total.inMilliseconds).clamp(0.0, 1.0)
        : 0.0;

    return Container(
      key: const Key('note.player'),
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: PsColors.chipBg,
        borderRadius: BorderRadius.circular(PsRadii.card),
      ),
      child: Column(
        children: [
          Row(
            children: [
              Semantics(
                button: true,
                label: _playing ? 'Pause the recording' : 'Play the recording',
                child: GestureDetector(
                  key: const Key('note.player.toggle'),
                  onTap: _loading ? null : () => unawaited(_toggle()),
                  child: Container(
                    width: 38,
                    height: 38,
                    decoration: const BoxDecoration(
                      color: PsColors.accent,
                      shape: BoxShape.circle,
                    ),
                    child: _loading
                        ? const Padding(
                            padding: EdgeInsets.all(10),
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: PsColors.onFill,
                            ),
                          )
                        : Icon(
                            _playing ? Icons.pause : Icons.play_arrow,
                            color: PsColors.onFill,
                          ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Text(
                '${_clock(_position)} / ${_clock(total)}',
                key: const Key('note.player.time'),
                style: PsType.mono(size: 11, color: PsColors.muted),
              ),
              const Spacer(),
              Semantics(
                button: true,
                label: 'Playback speed ${_speeds[_speed]} times',
                child: GestureDetector(
                  key: const Key('note.player.speed'),
                  onTap: () => unawaited(_cycleSpeed()),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: PsColors.card,
                      borderRadius: BorderRadius.circular(PsRadii.pill),
                      border: Border.all(color: PsColors.line),
                    ),
                    child: Text(
                      '${_speeds[_speed]}×',
                      style: PsType.mono(size: 11, color: PsColors.chipInk),
                    ),
                  ),
                ),
              ),
            ],
          ),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 2,
              overlayShape: SliderComponentShape.noOverlay,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
              disabledThumbColor: PsColors.line,
              disabledActiveTrackColor: PsColors.line,
              disabledInactiveTrackColor: PsColors.line,
            ),
            child: Slider(
              key: const Key('note.player.scrub'),
              value: progress,
              activeColor: PsColors.accent,
              inactiveColor: PsColors.line,
              onChanged: canScrub
                  ? (value) {
                      final to = total * value;
                      setState(() => _position = to);
                      unawaited(widget.player.seek(to));
                    }
                  : null,
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(
                  child: Text(
                    // The real reason, so somebody can act on it: an
                    // unreachable server and a certificate this phone will not
                    // trust have completely different fixes.
                    switch (_error) {
                      final AudioMissing m => m.sentence,
                      final ApiFailure f => f.message,
                      final e => 'Could not play this recording: $e',
                    },
                    key: const Key('note.player.error'),
                    style: PsType.mono(size: 11, color: PsColors.danger),
                  ),
                ),
                const SizedBox(width: 8),
                GestureDetector(
                  key: const Key('note.player.retry'),
                  onTap: () => unawaited(_load()),
                  child: Text(
                    'Retry',
                    style: PsType.mono(size: 11, color: PsColors.accent),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
