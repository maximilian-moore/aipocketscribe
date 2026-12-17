import 'package:flutter/material.dart';

import '../../theme/tokens.dart';

/// A ribbon of recent input levels, one bar per arriving audio frame.
///
/// Shared by the recording screen and the quick-note card above the thumb.
///
/// The ribbon advances only when [seq] changes, and [seq] counts audio frames
/// (`CaptureStatus.frameSeq`). Rebuilds from a ticking clock carry the same
/// [seq], so a stalled microphone stops the ribbon rather than scrolling one
/// stale level — a dead microphone must not look like a working one.
///
/// Frozen when paused: nothing is appended and the bars turn grey, which is
/// half of how a paused recording is told apart from a running one.
///
/// Bars are plain [Container]s in a [Row], so their heights can be read in
/// widget tests.
class LiveWaveform extends StatefulWidget {
  const LiveWaveform({
    super.key,
    required this.level,
    required this.frozen,
    required this.seq,
    this.height = 68,
    this.barCount = 40,
    this.barWidth = 4,
    this.barSpacing = 3,
    this.minBarHeight = 4,
  }) : assert(height >= minBarHeight + 4),
       assert(barCount > 0);

  /// The newest level, 0..1.
  final double level;
  final bool frozen;

  /// Counts arriving audio frames. The ribbon moves only when this changes.
  final int seq;

  final double height;
  final int barCount;
  final double barWidth;
  final double barSpacing;
  final double minBarHeight;

  @override
  State<LiveWaveform> createState() => _LiveWaveformState();
}

class _LiveWaveformState extends State<LiveWaveform> {
  /// A ring rather than a shifting list: no copying on every frame.
  late List<double> _history = List<double>.filled(widget.barCount, 0);
  int _head = 0;

  @override
  void didUpdateWidget(LiveWaveform old) {
    super.didUpdateWidget(old);
    if (widget.barCount != old.barCount) {
      _history = List<double>.filled(widget.barCount, 0);
      _head = 0;
    }
    if (widget.frozen || widget.seq == old.seq) return;
    _history[_head] = widget.level.clamp(0.0, 1.0);
    _head = (_head + 1) % widget.barCount;
  }

  /// Oldest first, so the ribbon reads left to right.
  Iterable<double> get _ordered sync* {
    final n = _history.length;
    for (var i = 0; i < n; i++) {
      yield _history[(_head + i) % n];
    }
  }

  @override
  Widget build(BuildContext context) {
    // 2 px of clearance top and bottom.
    final maxBarHeight = widget.height - 4;
    final span = maxBarHeight - widget.minBarHeight;
    final colour = widget.frozen ? PsColors.line : PsColors.accent;
    return SizedBox(
      height: widget.height,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          for (final level in _ordered)
            Container(
              width: widget.barWidth,
              height: widget.minBarHeight + level * span,
              margin: EdgeInsets.symmetric(horizontal: widget.barSpacing / 2),
              decoration: BoxDecoration(
                color: colour,
                borderRadius: BorderRadius.circular(widget.barWidth / 2),
              ),
            ),
        ],
      ),
    );
  }
}
