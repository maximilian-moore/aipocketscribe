/// MA-21. Getting a recording's audio onto the phone, from either place.
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketscribe/api/audio_api.dart';
import 'package:pocketscribe/audio/wav.dart';

late Directory cache;
late Directory recordings;

Future<File> _rawCapture(String uid, int bytes) async {
  final file = File('${recordings.path}/$uid.pcm');
  await file.writeAsBytes(Uint8List(bytes));
  return file;
}

void main() {
  setUp(() async {
    cache = await Directory.systemTemp.createTemp('ps-audio-cache-');
    recordings = await Directory.systemTemp.createTemp('ps-audio-rec-');
  });

  tearDown(() async {
    for (final dir in [cache, recordings]) {
      if (dir.existsSync()) await dir.delete(recursive: true);
    }
  });

  group('a recording still on this phone', () {
    test('is made playable without being modified', () async {
      // The capture is the durable copy and is still waiting to upload.
      // Rewriting it in place to add 44 bytes would change the file the upload
      // worker is about to read and the byte count the outbox row recorded.
      final raw = await _rawCapture('uid-1', 3200);
      final local = LocalAudio(cacheDir: cache);

      final path = await local.playableCopy('uid-1', raw.path);

      expect(path, isNot(raw.path));
      expect(raw.lengthSync(), 3200, reason: 'the original is untouched');
      expect(File(path).lengthSync(), 3200 + Wav.headerBytes);
      final head = await File(path).openRead(0, 12).expand((c) => c).toList();
      expect(Wav.hasHeader(head), isTrue);
    });

    test('plays with no network at all', () async {
      // The criterion that makes this a validation tool rather than a
      // convenience: a queued recording is on this phone and nowhere else.
      final raw = await _rawCapture('uid-2', 1600);
      final local = LocalAudio(cacheDir: cache);

      final path = await local.playableCopy('uid-2', raw.path);

      expect(File(path).existsSync(), isTrue);
    });

    test('an empty capture still produces a playable file', () async {
      // MA-23 keeps these deliberately. It should open and be silent, which is
      // the answer somebody is looking for.
      final raw = await _rawCapture('uid-3', 0);
      final local = LocalAudio(cacheDir: cache);

      final path = await local.playableCopy('uid-3', raw.path);

      expect(File(path).lengthSync(), Wav.headerBytes);
    });

    test('a second play reuses the converted copy', () async {
      final raw = await _rawCapture('uid-4', 3200);
      final local = LocalAudio(cacheDir: cache);

      final first = await local.playableCopy('uid-4', raw.path);
      final stamp = File(first).lastModifiedSync();
      final second = await local.playableCopy('uid-4', raw.path);

      expect(second, first);
      expect(File(second).lastModifiedSync(), stamp);
    });

    test('a recording that grew is converted again', () async {
      // The cached copy of a shorter state would play as a truncated
      // recording, which is the failure that looks like lost audio.
      final raw = await _rawCapture('uid-5', 1600);
      final local = LocalAudio(cacheDir: cache);
      await local.playableCopy('uid-5', raw.path);

      await raw.writeAsBytes(Uint8List(6400));
      final path = await local.playableCopy('uid-5', raw.path);

      expect(File(path).lengthSync(), 6400 + Wav.headerBytes);
    });

    test('a file that already has a header is played as it is', () async {
      final file = File('${recordings.path}/wrapped.wav');
      await file.writeAsBytes([...Wav.header(320), ...Uint8List(320)]);
      final local = LocalAudio(cacheDir: cache);

      final path = await local.playableCopy('uid-6', file.path);

      expect(
        path,
        file.path,
        reason: 'a second header would be 44 bytes of noise',
      );
    });

    test(
      'BUG-002 a playback copy in flight is discarded after deletion',
      () async {
        final raw = await _rawCapture('uid-7', 3200);
        final local = LocalAudio(cacheDir: cache);
        final readyToPublish = Completer<void>();
        final deletionCommitted = Completer<void>();
        var reads = 0;
        final preparing = local.playableCopy(
          'uid-7',
          raw.path,
          mayRead: () async {
            if (++reads == 1) return true;
            readyToPublish.complete();
            await deletionCommitted.future;
            return false;
          },
        );
        final discarded = expectLater(preparing, throwsA(isA<AudioMissing>()));
        await readyToPublish.future;
        expect(
          File('${local.fileFor('uid-7').path}.part').existsSync(),
          isTrue,
        );
        // The row is marked deleted, but a failed unlink has left the PCM.
        deletionCommitted.complete();
        await discarded;
        expect(raw.existsSync(), isTrue);
        expect(cache.listSync(), isEmpty);
      },
    );

    test('a missing file says so, rather than failing obscurely', () async {
      final local = LocalAudio(cacheDir: cache);

      expect(
        () => local.playableCopy('uid-7', '${recordings.path}/gone.pcm'),
        throwsA(isA<AudioMissing>()),
      );
    });
  });
}
