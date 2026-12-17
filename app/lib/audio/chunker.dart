import 'dart:typed_data';

/// Repacks a stream of arbitrary-sized PCM frames into the fixed-size chunks
/// `POST /ingest` expects.
///
/// The microphone hands over whatever frame size the platform feels like —
/// hundreds of bytes, sometimes thousands, and not a constant. The upload
/// contract needs something quite different: chunks of exactly
/// [chunkBytes], numbered from 0 with no gaps, with `final` set on the last
/// one and only the last one. This class is the join between the two, and it
/// is the easiest thing in the audio path to get subtly wrong.
///
/// The invariant that matters is **total bytes in equals total bytes out**. A
/// repacking bug does not throw and does not sound broken in a short test; it
/// drops or duplicates a fraction of a second, and the transcript comes back
/// very slightly wrong in a way nobody traces back to here.
///
/// Calls are **serialised internally**, which is not a nicety. The natural way
/// to feed this is a stream listener, and a listener does not await: as soon as
/// [sink] is a network call and therefore slow, several `add`s and a `flush`
/// overlap. Without serialisation a `flush` landing inside another call's await
/// window sees a buffer that looks emptier than it is, emits a final chunk
/// early, and the bytes still held by the first call are then never sent —
/// silent truncation of the end of a recording, which is the worst failure this
/// class could have.
class Chunker {
  Chunker(this.sink);

  /// 16000 samples/s x 2 bytes x 5 seconds (MA-ADR-04). Five seconds is short
  /// enough that a dropped connection costs almost nothing, and long enough
  /// that the request overhead is noise.
  static const int chunkBytes = 160000;

  /// Where a completed chunk goes. Awaited, so a slow sink applies
  /// backpressure rather than letting chunks pile up in memory.
  final Future<void> Function(int seq, Uint8List data, bool isFinal) sink;

  final BytesBuilder _buffer = BytesBuilder(copy: false);
  int _seq = 0;
  int _bytesIn = 0;
  int _bytesOut = 0;
  bool _flushed = false;

  /// Sequence number the next emitted chunk will carry.
  int get nextSeq => _seq;

  /// Bytes accepted so far — every byte, including those still buffered.
  int get bytesIn => _bytesIn;

  /// Bytes handed to the sink so far.
  int get bytesOut => _bytesOut;

  /// Bytes waiting for the rest of their chunk.
  int get pending => _buffer.length;

  /// Serialises every public call, so no two ever interleave. See the class
  /// comment: this is a correctness requirement, not tidiness.
  ///
  /// Created on first use rather than in the constructor, because a `Future`
  /// binds to the zone it is created in — a chunker built outside the async
  /// zone that later drives it would chain onto a future nothing ever runs.
  Future<void>? _tail;

  Future<void> _serialise(Future<void> Function() work) {
    // Chain onto whatever is already queued, and swallow a predecessor's error
    // here so one failed chunk does not cancel the calls behind it — the caller
    // still gets its own error from the returned future.
    final previous = _tail ?? Future<void>.value();
    final next = previous.then((_) => work(), onError: (_, _) => work());
    _tail = next.catchError((_) {});
    return next;
  }

  /// Accept one frame from the microphone. Emits whole chunks only.
  ///
  /// A single frame larger than [chunkBytes] is split across as many chunks as
  /// it takes — the platform is allowed to hand over anything.
  Future<void> add(Uint8List frame) => _serialise(() => _add(frame));

  Future<void> _add(Uint8List frame) async {
    if (_flushed) {
      throw StateError('Chunker.add() after flush(): the final chunk is sent');
    }
    if (frame.isEmpty) return;
    _bytesIn += frame.length;
    _buffer.add(frame);
    while (_buffer.length >= chunkBytes) {
      // takeBytes() empties the builder, so whatever is past this chunk goes
      // straight back in — that remainder is the next chunk's opening bytes,
      // and losing it is exactly the drop this class exists to prevent. It is
      // put back BEFORE the await, so no other call can observe the buffer
      // without it.
      final all = _buffer.takeBytes();
      final chunk = Uint8List.sublistView(all, 0, chunkBytes);
      if (all.length > chunkBytes) {
        _buffer.add(Uint8List.sublistView(all, chunkBytes));
      }
      await _emit(chunk, false);
    }
  }

  /// Emit whatever is left as the final chunk.
  ///
  /// Always emits exactly one chunk, even when the buffer is empty, so the
  /// server always sees a terminator and can assemble the file. A recording
  /// that ended on an exact chunk boundary would otherwise never be completed.
  Future<void> flush() => _serialise(_flush);

  Future<void> _flush() async {
    if (_flushed) return;
    _flushed = true;
    await _emit(_buffer.takeBytes(), true);
  }

  Future<void> _emit(Uint8List data, bool isFinal) async {
    _bytesOut += data.length;
    await sink(_seq++, data, isFinal);
  }
}
