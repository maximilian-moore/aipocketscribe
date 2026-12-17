/// MA-21. The 44 bytes that make a phone's own recording playable.
///
/// These matter more than their size suggests: the app's capture format is
/// headerless PCM, so getting this wrong means every recording still on the
/// phone either fails to open or plays as noise — and the recordings on the
/// phone are exactly the ones somebody is trying to check.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketscribe/audio/wav.dart';

int _u32(Uint8List b, int at) =>
    ByteData.view(b.buffer).getUint32(at, Endian.little);
int _u16(Uint8List b, int at) =>
    ByteData.view(b.buffer).getUint16(at, Endian.little);
String _ascii(Uint8List b, int at, int len) =>
    String.fromCharCodes(b.sublist(at, at + len));

void main() {
  test('the header describes exactly what the recorder produces', () {
    final header = Wav.header(32000);

    expect(header, hasLength(44));
    expect(_ascii(header, 0, 4), 'RIFF');
    expect(_u32(header, 4), 36 + 32000, reason: 'everything after this field');
    expect(_ascii(header, 8, 4), 'WAVE');
    expect(_ascii(header, 12, 4), 'fmt ');
    expect(_u32(header, 16), 16, reason: 'fmt chunk size');
    expect(_u16(header, 20), 1, reason: 'PCM, uncompressed');
    expect(_u16(header, 22), 1, reason: 'mono');
    expect(_u32(header, 24), 16000);
    expect(_u32(header, 28), 32000, reason: 'byte rate: 16000 * 1 * 2');
    expect(_u16(header, 32), 2, reason: 'block align');
    expect(_u16(header, 34), 16, reason: 'bits per sample');
    expect(_ascii(header, 36, 4), 'data');
    expect(_u32(header, 40), 32000);
  });

  test('it agrees with the backend, which writes the same header', () {
    // `wav_header` in backend/app/engines/transcribe.py. A recording is played
    // from the phone before it uploads and from the server afterwards, and a
    // listener must not be able to tell which they got.
    final header = Wav.header(1000);
    expect(_u32(header, 4), 36 + 1000);
    expect(_u32(header, 40), 1000);
    expect(_u32(header, 28), _u32(header, 24) * _u16(header, 32));
  });

  test('an empty recording gets a valid header, not a corrupt file', () {
    // An empty capture is precisely the recording somebody plays back to find
    // out what happened (MA-23). It should open and be silent.
    final header = Wav.header(0);

    expect(_u32(header, 4), 36);
    expect(_u32(header, 40), 0);
    expect(_ascii(header, 0, 4), 'RIFF');
  });

  test('a negative length is rejected rather than written', () {
    expect(() => Wav.header(-1), throwsArgumentError);
  });

  test('duration follows from the byte count', () {
    expect(Wav.durationOf(Wav.bytesPerSecond), const Duration(seconds: 1));
    expect(
      Wav.durationOf(Wav.bytesPerSecond * 95),
      const Duration(seconds: 95),
    );
    expect(Wav.durationOf(0), Duration.zero);
  });

  test('a file that already has a header is recognised', () {
    expect(Wav.hasHeader(Wav.header(10)), isTrue);
    expect(Wav.hasHeader(Uint8List(12)), isFalse);
    expect(Wav.hasHeader(Uint8List(3)), isFalse, reason: 'too short to tell');
  });

  test('a real file round-trips to the size a player expects', () async {
    final dir = await Directory.systemTemp.createTemp('ps-wav-');
    addTearDown(() => dir.delete(recursive: true));

    const pcmBytes = 3200; // a tenth of a second
    final file = File('${dir.path}/note.wav');
    await file.writeAsBytes([...Wav.header(pcmBytes), ...Uint8List(pcmBytes)]);

    expect(file.lengthSync(), pcmBytes + Wav.headerBytes);
    final head = await file.openRead(0, 12).expand((c) => c).toList();
    expect(Wav.hasHeader(head), isTrue);
    expect(Wav.durationOf(pcmBytes), const Duration(milliseconds: 100));
  });
}
