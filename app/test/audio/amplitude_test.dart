import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketscribe/audio/amplitude.dart';

/// PCM16 little-endian mono, exactly what the recorder captures.
Uint8List _pcm(List<int> samples) {
  final bytes = Uint8List(samples.length * 2);
  final view = ByteData.view(bytes.buffer);
  for (var i = 0; i < samples.length; i++) {
    view.setInt16(i * 2, samples[i], Endian.little);
  }
  return bytes;
}

Uint8List _silence(int n) => _pcm(List.filled(n, 0));

Uint8List _fullScale(int n) =>
    _pcm(List.generate(n, (i) => i.isEven ? 32767 : -32768));

Uint8List _sine(int n, {required double amplitude}) => _pcm(
  List.generate(
    n,
    (i) => (math.sin(2 * math.pi * 220 * i / 16000) * amplitude * 32767)
        .round()
        .clamp(-32768, 32767),
  ),
);

void main() {
  test('silence is near zero, full scale is near one', () async {
    final quiet = AmplitudeMeter()..addFrame(_silence(1600));
    expect(quiet.level, 0);

    final loud = AmplitudeMeter()..addFrame(_fullScale(1600));
    expect(loud.level, greaterThan(0.95));
  });

  test('a normal speaking level lands in the middle of the range', () {
    // The point of the decibel mapping: on a linear scale an ordinary voice
    // barely moves the ring, and the animation looks broken rather than alive.
    final meter = AmplitudeMeter()..addFrame(_sine(1600, amplitude: 0.1));
    expect(meter.level, greaterThan(0.15));
    expect(meter.level, lessThan(0.85));
  });

  test('louder input gives a higher level', () {
    double levelFor(double amplitude) =>
        (AmplitudeMeter()..addFrame(_sine(1600, amplitude: amplitude))).level;
    expect(levelFor(0.5), greaterThan(levelFor(0.1)));
    expect(levelFor(0.1), greaterThan(levelFor(0.01)));
  });

  test('the level is always inside 0..1', () {
    for (final frame in [
      _silence(320),
      _fullScale(320),
      _sine(320, amplitude: 1.0),
      _pcm(List.filled(320, -32768)), // the asymmetric extreme of Int16
    ]) {
      final meter = AmplitudeMeter()..addFrame(frame);
      expect(meter.level, inInclusiveRange(0, 1), reason: 'level out of range');
    }
  });

  test('the window forgets: loud then quiet falls back to quiet', () {
    // It is a rolling window, so the ring follows the voice rather than
    // latching at whatever the loudest moment was.
    final meter = AmplitudeMeter(windowMs: 100)..addFrame(_fullScale(1600));
    final loud = meter.level;
    // Two full windows of silence, so nothing loud can still be in scope.
    meter.addFrame(_silence(3200));
    expect(meter.level, lessThan(loud));
    expect(meter.level, 0);
  });

  test('a fresh meter reads zero, not undefined', () {
    expect(AmplitudeMeter().level, 0);
  });

  test('reset clears the history', () {
    final meter = AmplitudeMeter()..addFrame(_fullScale(1600));
    meter.reset();
    expect(meter.level, 0);
  });

  test('an odd-length frame does not throw', () {
    // A frame can end mid-sample; the meter drives an animation and must never
    // be the thing that interrupts a recording.
    final meter = AmplitudeMeter();
    expect(
      () => meter.addFrame(Uint8List.fromList([0x10, 0x20, 0x30])),
      returnsNormally,
    );
  });

  test('a long recording stays cheap and stays sane', () {
    // The window is a ring buffer, not a list that shifts on every sample: at
    // 16 kHz a per-sample shift of a 1600-element list is roughly 25 million
    // element copies a second, on the isolate that is also animating the ring
    // this feeds. This also exercises the running sum over enough samples for
    // floating-point drift to show up as a NaN if it were mishandled.
    final meter = AmplitudeMeter();
    final stopwatch = Stopwatch()..start();
    // 60 seconds of audio, in realistic frame sizes.
    for (var i = 0; i < 6000; i++) {
      meter.addFrame(_sine(160, amplitude: 0.3));
    }
    stopwatch.stop();
    expect(meter.level, inInclusiveRange(0, 1));
    expect(meter.level.isNaN, isFalse);
    expect(
      stopwatch.elapsedMilliseconds,
      lessThan(2000),
      reason: 'a minute of audio must not cost seconds of CPU to meter',
    );
  });

  test('the running sum does not drift negative over silence', () {
    // Subtracting the same values that were added is not exact in floating
    // point, and a negative residue would make sqrt() return NaN.
    final meter = AmplitudeMeter();
    for (var i = 0; i < 200; i++) {
      meter.addFrame(_sine(160, amplitude: 0.4));
    }
    for (var i = 0; i < 200; i++) {
      meter.addFrame(_silence(160));
    }
    expect(meter.level, 0);
    expect(meter.level.isNaN, isFalse);
  });

  test('BL-006-T07 calibrated meter: silence, full scale, monotonic, speech '
      'response', () {
    double levelFor(double amplitude) =>
        (AmplitudeMeter()..addFrame(_sine(1600, amplitude: amplitude))).level;

    expect((AmplitudeMeter()..addFrame(_silence(1600))).level, 0.0);
    expect(
      (AmplitudeMeter()..addFrame(_fullScale(1600))).level,
      greaterThan(0.95),
    );

    final loud = levelFor(0.5);
    final normal = levelFor(0.1);
    final quiet = levelFor(0.01);
    expect(loud, greaterThan(normal));
    expect(normal, greaterThan(quiet));

    // Peak 0.1, RMS about 0.0707, about -23 dBFS.
    expect(normal, greaterThan(0.15));
    expect(normal, lessThan(0.85));

    // Peak 0.0251, RMS about 0.0178, about -35 dBFS: ordinary phone speech.
    final speech = levelFor(0.0251);
    expect(speech, greaterThanOrEqualTo(0.45));
    for (final v in [loud, normal, quiet, speech]) {
      expect(v.isNaN, isFalse);
      expect(v, inInclusiveRange(0, 1));
    }
  });

  test('BUG-004: odd-offset Uint8List view (EventChannel envelope) moves the '
      'meter identically to an aligned frame', () {
    // Flutter's StandardMethodCodec decodes EventChannel Uint8List payloads of
    // 254..65535 bytes as a view at offsetInBytes == 5 (1-byte success tag +
    // 1-byte type tag + 1-byte 254 size marker + 2-byte uint16 length).
    final aligned = _sine(1600, amplitude: 0.0251);
    const envelopeHeader = 5;
    final envelope = Uint8List(envelopeHeader + aligned.length);
    envelope.setRange(envelopeHeader, envelope.length, aligned);
    final unalignedView = Uint8List.sublistView(envelope, envelopeHeader);
    expect(unalignedView.offsetInBytes, envelopeHeader);

    final alignedMeter = AmplitudeMeter()..addFrame(aligned);
    final viewMeter = AmplitudeMeter();
    expect(() => viewMeter.addFrame(unalignedView), returnsNormally);
    expect(viewMeter.level, greaterThanOrEqualTo(0.45));
    expect(viewMeter.level, closeTo(alignedMeter.level, 1e-12));
    expect(viewMeter.peak, closeTo(alignedMeter.peak, 1e-12));
  });
}
