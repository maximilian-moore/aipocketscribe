import 'dart:typed_data';

/// A canonical 44-byte RIFF/WAVE header, so a headerless PCM recording can be
/// played (MA-21).
///
/// **The phone's own recordings are not files any player can open.** Capture
/// writes raw PCM16 / 16 kHz / mono with no container (MA-ADR-04), because raw
/// PCM concatenates by byte-append — which is what lets the server transcribe a
/// half-uploaded recording and what stops a dropped chunk corrupting what came
/// before. The cost lands here: to listen to a recording still on the phone,
/// something has to put a header on it first.
///
/// **This is a port of `wav_header` in `backend/app/engines/transcribe.py`**,
/// which does the same job at assembly for the same reason. The two must agree:
/// a recording is played from the phone before it uploads and from the server
/// afterwards, and a listener should not be able to tell which they got. If you
/// change one, change the other.
class Wav {
  /// What the recorder produces, and the only format this app captures in.
  static const int sampleRate = 16000;
  static const int channels = 1;
  static const int bitsPerSample = 16;

  static const int headerBytes = 44;

  static int get _bytesPerSample => bitsPerSample ~/ 8;

  /// Bytes of PCM per second, for turning a file size into a duration.
  static int get bytesPerSecond => sampleRate * channels * _bytesPerSample;

  /// The header for [pcmBytes] of payload.
  ///
  /// A zero-length recording gets a valid header describing zero samples,
  /// rather than a corrupt file: an empty capture is exactly the recording
  /// somebody is trying to play back to find out what happened (MA-23), and it
  /// should open and be silent, not fail to open.
  static Uint8List header(int pcmBytes) {
    if (pcmBytes < 0) throw ArgumentError.value(pcmBytes, 'pcmBytes');
    final blockAlign = channels * _bytesPerSample;
    final byteRate = sampleRate * blockAlign;

    final bytes = Uint8List(headerBytes);
    final view = ByteData.view(bytes.buffer);
    var at = 0;

    void ascii(String s) {
      for (final code in s.codeUnits) {
        bytes[at++] = code;
      }
    }

    void u32(int value) {
      view.setUint32(at, value, Endian.little);
      at += 4;
    }

    void u16(int value) {
      view.setUint16(at, value, Endian.little);
      at += 2;
    }

    ascii('RIFF');
    u32(36 + pcmBytes); // everything after this field
    ascii('WAVE');
    ascii('fmt ');
    u32(16); // fmt chunk size
    u16(1); // PCM, uncompressed
    u16(channels);
    u32(sampleRate);
    u32(byteRate);
    u16(blockAlign);
    u16(bitsPerSample);
    ascii('data');
    u32(pcmBytes);

    return bytes;
  }

  /// How long [pcmBytes] of payload plays for.
  static Duration durationOf(int pcmBytes) => Duration(
    microseconds: (pcmBytes / bytesPerSecond * Duration.microsecondsPerSecond)
        .round(),
  );

  /// Does this file already carry a container? The server returns WAV, and
  /// putting a second header on one would leave 44 bytes of noise at the front.
  static bool hasHeader(List<int> start) {
    if (start.length < 12) return false;
    return start[0] == 0x52 && // R
        start[1] == 0x49 && // I
        start[2] == 0x46 && // F
        start[3] == 0x46 && // F
        start[8] == 0x57 && // W
        start[9] == 0x41 && // A
        start[10] == 0x56 && // V
        start[11] == 0x45; // E
  }
}
