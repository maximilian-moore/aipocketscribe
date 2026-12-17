import 'dart:math' as math;
import 'dart:typed_data';

/// Rolling loudness of the last [windowMs], normalised to 0..1, for the record
/// button's pulse ring.
///
/// Root-mean-square rather than peak: the design asks for a ring that breathes
/// with the voice, and peak amplitude jumps on every consonant, which reads as
/// strobing. RMS over a short window is what "how loud is this right now"
/// actually looks like.
///
/// This drives an animation and nothing else. It is never uploaded, never
/// stored, and no decision depends on it.
class AmplitudeMeter {
  AmplitudeMeter({
    this.windowMs = 60,
    this.sampleRate = 16000,
    this.floorDb = -58,
    this.ceilingDb = -6,
  }) : _windowSamples = (sampleRate * windowMs / 1000).round();

  /// How much history the level reflects. 60 ms is short enough for the
  /// waveform to follow syllables and still long enough not to strobe.
  final int windowMs;
  final int sampleRate;

  /// Quieter than this counts as silence. Chosen so ordinary room tone sits
  /// near zero and does not leave the ring permanently half-lit.
  final double floorDb;

  /// Louder than this counts as full scale. Phone speech rarely gets near
  /// 0 dBFS, so a lower ceiling spreads normal speech across the range.
  final double ceilingDb;

  final int _windowSamples;

  /// Squared sample magnitudes, as a fixed-size ring.
  ///
  /// A ring rather than a list with `removeAt(0)`, because this is fed every
  /// sample: at 16 kHz with a 100 ms window, shifting a 1600-element list per
  /// sample is about 25 million element copies a second, sustained for the
  /// whole recording, on the isolate that is also animating the ring it feeds.
  /// A ring buffer makes it two array writes.
  late final Float64List _window = Float64List(_windowSamples);
  int _head = 0;
  int _filled = 0;
  double _sumSquares = 0;

  /// The loudest [level] seen since the last [reset].
  ///
  /// The number that answers "did this microphone ever hear anything real",
  /// after the fact, when the live level has long since fallen back to zero.
  double get peak => _peak;
  double _peak = 0;

  /// The current level, 0 (silence) to 1 (full scale).
  double get level {
    if (_filled == 0) return 0;
    final rms = math.sqrt(_sumSquares / _filled);
    if (rms <= 0) return 0;
    // Linear RMS spends almost all of its range on sounds a person would call
    // loud, so a normal speaking voice would barely move the ring. Decibels
    // are how loudness is actually perceived, so the mapping is done there.
    final db = 20 * (math.log(rms) / math.ln10);
    if (db <= floorDb) return 0;
    final linear = ((db - floorDb) / (ceilingDb - floorDb)).clamp(0.0, 1.0);
    // A gentle perceptual curve lifts quiet-to-normal speech so the bars move
    // visibly, while silence stays at 0 and the order of levels is unchanged.
    return math.pow(linear, 0.75).toDouble().clamp(0.0, 1.0);
  }

  /// Feed one frame of PCM16 little-endian mono, exactly as captured.
  ///
  /// Uses [ByteData.sublistView] rather than `buffer.asInt16List(offsetInBytes)`
  /// because Flutter's `StandardMethodCodec` decodes `EventChannel` byte arrays
  /// as views into the envelope buffer at an **odd** `offsetInBytes` (e.g. 5
  /// bytes for frames of 254..65535 bytes). `asInt16List` throws `ArgumentError`
  /// on odd offsets, silently killing the frame listener while disk capture
  /// keeps running (BUG-004).
  ///
  /// Updates [peak] once per frame rather than once per sample: the level is a
  /// rolling window, so it cannot move meaningfully between two samples 62
  /// microseconds apart, and this runs on the capture path.
  void addFrame(Uint8List frame) {
    final data = ByteData.sublistView(frame);
    final count = frame.lengthInBytes ~/ 2;
    for (var i = 0; i < count; i++) {
      // 32768, not 32767: Int16's range is asymmetric, and dividing by the
      // positive maximum lets a full-scale negative sample come out above 1.
      final s = data.getInt16(i * 2, Endian.little);
      final normalised = s / 32768.0;
      _push(normalised * normalised);
    }
    final now = level;
    if (now > _peak) _peak = now;
  }

  void _push(double squared) {
    // Overwrite the oldest slot and adjust the running sum by the difference,
    // so neither the window nor the sum is ever rebuilt.
    _sumSquares += squared - _window[_head];
    _window[_head] = squared;
    _head = (_head + 1) % _windowSamples;
    if (_filled < _windowSamples) _filled++;
    // A running sum accumulates floating-point drift over a long recording:
    // subtracting the same values that were added is not exact, and the residue
    // can go slightly negative, which would make sqrt() return NaN.
    if (_sumSquares < 0) _sumSquares = 0;
  }

  void reset() {
    _window.fillRange(0, _window.length, 0);
    _head = 0;
    _filled = 0;
    _sumSquares = 0;
    _peak = 0;
  }
}
