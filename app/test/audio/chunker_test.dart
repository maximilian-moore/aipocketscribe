import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketscribe/audio/chunker.dart';

/// Collects what the chunker emits, so a test can assert on the whole run.
class _Sink {
  final List<(int seq, Uint8List data, bool isFinal)> chunks = [];

  Future<void> call(int seq, Uint8List data, bool isFinal) async {
    chunks.add((seq, data, isFinal));
  }

  int get totalBytes => chunks.fold(0, (n, c) => n + c.$2.length);
  List<int> get seqs => chunks.map((c) => c.$1).toList();
  Uint8List get concatenated {
    final out = BytesBuilder();
    for (final c in chunks) {
      out.add(c.$2);
    }
    return out.takeBytes();
  }
}

/// `n` bytes with a recognisable pattern, so a reordering or a duplication
/// shows up as wrong content rather than merely a wrong length.
Uint8List _frame(int n, int start) =>
    Uint8List.fromList(List.generate(n, (i) => (start + i) % 256));

void main() {
  test('repacks small frames into 160000-byte chunks', () async {
    final sink = _Sink();
    final chunker = Chunker(sink.call);
    // 1000 frames of 500 bytes = 500,000 bytes = 3 full chunks + 20,000 over.
    for (var i = 0; i < 1000; i++) {
      await chunker.add(_frame(500, i * 500));
    }
    expect(sink.chunks.length, 3);
    expect(sink.chunks.every((c) => c.$2.length == Chunker.chunkBytes), isTrue);
    await chunker.flush();
    expect(sink.chunks.last.$2.length, 20000);
  });

  test('repacks oversized frames without loss', () async {
    // The platform is allowed to hand over anything, including a frame larger
    // than a whole chunk.
    final sink = _Sink();
    final chunker = Chunker(sink.call);
    await chunker.add(_frame(Chunker.chunkBytes * 2 + 7, 0));
    await chunker.flush();
    expect(sink.chunks.length, 3);
    expect(sink.chunks[0].$2.length, Chunker.chunkBytes);
    expect(sink.chunks[1].$2.length, Chunker.chunkBytes);
    expect(sink.chunks[2].$2.length, 7);
  });

  test('sequence numbers have no gaps', () async {
    final sink = _Sink();
    final chunker = Chunker(sink.call);
    for (var i = 0; i < 40; i++) {
      await chunker.add(_frame(20000, i * 20000));
    }
    await chunker.flush();
    expect(sink.seqs, List.generate(sink.chunks.length, (i) => i));
  });

  test('only the flushed chunk is final', () async {
    final sink = _Sink();
    final chunker = Chunker(sink.call);
    for (var i = 0; i < 10; i++) {
      await chunker.add(_frame(50000, i * 50000));
    }
    await chunker.flush();
    final finals = sink.chunks.where((c) => c.$3).toList();
    expect(finals.length, 1);
    expect(finals.single.$1, sink.chunks.last.$1);
  });

  test('flush on an empty buffer still emits a final chunk', () async {
    // Otherwise a recording that ended exactly on a chunk boundary would never
    // be completed: the server assembles on `final=true` and would wait for a
    // terminator that never comes.
    final sink = _Sink();
    final chunker = Chunker(sink.call);
    await chunker.add(_frame(Chunker.chunkBytes, 0));
    await chunker.flush();
    expect(sink.chunks.length, 2);
    expect(sink.chunks.last.$2, isEmpty);
    expect(sink.chunks.last.$3, isTrue);
  });

  test(
    'a recording with no audio at all still emits one final chunk',
    () async {
      final sink = _Sink();
      final chunker = Chunker(sink.call);
      await chunker.flush();
      expect(sink.chunks.length, 1);
      expect(sink.chunks.single.$1, 0);
      expect(sink.chunks.single.$2, isEmpty);
      expect(sink.chunks.single.$3, isTrue);
    },
  );

  test('total bytes in equals total bytes out', () async {
    // The test that catches the real bug class here: a repacking error does not
    // throw and does not sound broken over a few seconds — it drops or
    // duplicates a fraction of a second, and the transcript comes back subtly
    // wrong with nothing pointing at the cause.
    final sink = _Sink();
    final chunker = Chunker(sink.call);
    var written = 0;
    // Deliberately irregular frame sizes, the way a real microphone behaves.
    for (final size in [1, 2, 3, 999, 160001, 7, 320000, 15, 4096, 1]) {
      await chunker.add(_frame(size, written));
      written += size;
    }
    await chunker.flush();
    expect(sink.totalBytes, written);
    expect(chunker.bytesIn, written);
    expect(chunker.bytesOut, written);
  });

  test('the bytes come out in the order they went in', () async {
    // Equal totals are necessary but not sufficient — a swap preserves length.
    final sink = _Sink();
    final chunker = Chunker(sink.call);
    final expected = BytesBuilder();
    var written = 0;
    for (final size in [123, 160000, 45678, 2, 160001]) {
      final f = _frame(size, written);
      expected.add(f);
      await chunker.add(f);
      written += size;
    }
    await chunker.flush();
    expect(sink.concatenated, equals(expected.takeBytes()));
  });

  test('empty frames are ignored, not emitted as chunks', () async {
    final sink = _Sink();
    final chunker = Chunker(sink.call);
    await chunker.add(Uint8List(0));
    await chunker.add(_frame(10, 0));
    await chunker.add(Uint8List(0));
    await chunker.flush();
    expect(sink.chunks.length, 1);
    expect(sink.chunks.single.$2.length, 10);
  });

  test(
    'adding after flush is a programming error, not silent data loss',
    () async {
      final sink = _Sink();
      final chunker = Chunker(sink.call);
      await chunker.flush();
      expect(
        () => chunker.add(_frame(10, 0)),
        throwsA(isA<StateError>()),
        reason: 'audio arriving after the final chunk would never be uploaded',
      );
    },
  );

  test('flush is idempotent', () async {
    final sink = _Sink();
    final chunker = Chunker(sink.call);
    await chunker.add(_frame(100, 0));
    await chunker.flush();
    await chunker.flush();
    expect(sink.chunks.length, 1);
  });

  test('overlapping calls cannot truncate the end of a recording', () async {
    // The real wiring: a stream listener does not await, and the sink is a
    // network call. Without internal serialisation a flush() landing inside an
    // add()'s await window emits a final chunk early, and the bytes the add()
    // was still holding are never sent — the end of the recording silently
    // disappears.
    final sink = _SlowSink();
    final chunker = Chunker(sink.call);

    // Fired the way a listener fires them: not awaited.
    final pending = <Future<void>>[];
    var written = 0;
    for (final size in [90000, 90000, 90000, 90000]) {
      pending.add(chunker.add(_frame(size, written)));
      written += size;
    }
    pending.add(chunker.flush());
    await Future.wait(pending);

    expect(sink.totalBytes, written, reason: 'no bytes may be dropped');
    expect(sink.chunks.where((c) => c.$3).length, 1);
    expect(
      sink.chunks.last.$3,
      isTrue,
      reason: 'the final chunk must be the last one emitted',
    );
    expect(sink.seqs, List.generate(sink.chunks.length, (i) => i));
  });

  test('a slow sink applies backpressure rather than reordering', () async {
    final sink = _SlowSink();
    final chunker = Chunker(sink.call);
    final expected = BytesBuilder();
    final pending = <Future<void>>[];
    var written = 0;
    for (final size in [160001, 5, 320000, 79999]) {
      final f = _frame(size, written);
      expected.add(f);
      pending.add(chunker.add(f));
      written += size;
    }
    pending.add(chunker.flush());
    await Future.wait(pending);
    expect(sink.concatenated, equals(expected.takeBytes()));
  });

  test(
    'one failing chunk does not cancel the calls queued behind it',
    () async {
      // The upload worker retries a failed chunk. A failure must not take the
      // rest of the recording down with it.
      var calls = 0;
      final seen = <int>[];
      final chunker = Chunker((seq, data, isFinal) async {
        calls++;
        if (calls == 1) throw StateError('network went away');
        seen.add(seq);
      });

      final first = chunker.add(_frame(Chunker.chunkBytes, 0));
      final second = chunker.add(
        _frame(Chunker.chunkBytes, Chunker.chunkBytes),
      );
      final third = chunker.flush();

      await expectLater(first, throwsA(isA<StateError>()));
      await second;
      await third;
      expect(seen, [1, 2], reason: 'later chunks still went out');
    },
  );
}

/// A sink that yields, the way a real network call does — which is what makes
/// overlapping calls possible at all.
class _SlowSink {
  final List<(int seq, Uint8List data, bool isFinal)> chunks = [];

  Future<void> call(int seq, Uint8List data, bool isFinal) async {
    await Future<void>.delayed(Duration.zero);
    chunks.add((seq, data, isFinal));
    await Future<void>.delayed(Duration.zero);
  }

  int get totalBytes => chunks.fold(0, (n, c) => n + c.$2.length);
  List<int> get seqs => chunks.map((c) => c.$1).toList();
  Uint8List get concatenated {
    final out = BytesBuilder();
    for (final c in chunks) {
      out.add(c.$2);
    }
    return out.takeBytes();
  }
}
