import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:pocketscribe/audio/recorder.dart';

/// A [Recorder] that writes a known PCM16 sine and never opens a microphone.
///
/// The file is the bytes [UploadWorker] later slices. Frames are views with
/// `offsetInBytes == 5`, the shape `EventChannel` actually delivers (BUG-004).
class SyntheticRecorder implements Recorder {
  SyntheticRecorder({this.totalBytes = 3200});

  /// Even. PCM16 is two bytes per sample.
  final int totalBytes;

  final StreamController<Uint8List> _frames =
      StreamController<Uint8List>.broadcast();

  IOSink? _sink;
  String? _path;
  int _written = 0;
  bool _recording = false;

  @override
  Stream<Uint8List> get frames => _frames.stream;

  @override
  bool get isRecording => _recording;

  @override
  int get bytesWritten => _written;

  @override
  CaptureDiagnostics get diagnostics =>
      const CaptureDiagnostics(openedWith: 'synthetic');

  @override
  Future<bool> hasPermission() async => true;

  @override
  Future<void> start(String filePath) async {
    final file = File(filePath);
    await file.parent.create(recursive: true);
    final pcm = _sine(totalBytes);
    _sink = file.openWrite();
    _sink!.add(pcm);
    await _sink!.flush();
    _path = filePath;
    _written = pcm.length;
    _recording = true;
    if (!_frames.isClosed) _frames.add(_oddView(pcm));
  }

  @override
  Future<String?> stop() async {
    _recording = false;
    await _sink?.flush();
    await _sink?.close();
    _sink = null;
    return _path;
  }

  @override
  Future<void> pause() async {
    _recording = false;
  }

  @override
  Future<void> resume() async {
    if (_sink != null) _recording = true;
  }

  @override
  Future<void> cancel() async {
    await stop();
    final path = _path;
    if (path == null) return;
    final file = File(path);
    if (file.existsSync()) await file.delete();
    _path = null;
    _written = 0;
  }

  @override
  Future<void> dispose() async {
    await stop();
    await _frames.close();
  }

  /// 440 Hz, 16 kHz, mono, little-endian. Every sample is non-zero.
  static Uint8List _sine(int bytes) {
    final samples = bytes ~/ 2;
    final data = ByteData(samples * 2);
    for (var i = 0; i < samples; i++) {
      final wave = math.sin(2 * math.pi * 440 * i / 16000);
      final sample = (wave * 8000).round().clamp(-32767, 32767);
      data.setInt16(i * 2, sample == 0 ? 1 : sample, Endian.little);
    }
    return data.buffer.asUint8List();
  }

  /// A view whose first byte sits at an odd offset in its buffer.
  static Uint8List _oddView(Uint8List pcm) {
    final padded = Uint8List(pcm.length + 5);
    padded.setRange(5, 5 + pcm.length, pcm);
    return Uint8List.sublistView(padded, 5);
  }
}
