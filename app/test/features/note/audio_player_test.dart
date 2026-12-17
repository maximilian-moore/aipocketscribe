/// MA-21. The control that makes the rest of the app checkable.
///
/// Until it existed there was no way, from the phone, to find out whether a
/// recording held anything: the transcript came back from a server with its
/// own reasons to be empty, so a silent microphone and a broken upload
/// produced the same nothing.
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketscribe/api/audio_api.dart';
import 'package:pocketscribe/api/failures.dart';
import 'package:pocketscribe/audio/playback.dart';
import 'package:pocketscribe/features/note/audio_player.dart';
import 'package:pocketscribe/theme/theme.dart';

class FakePlayback implements AudioPlayback {
  final _positions = StreamController<Duration>.broadcast();
  final _playings = StreamController<bool>.broadcast();
  final _completions = StreamController<void>.broadcast();

  final List<String> loaded = [];
  final List<double> speeds = [];
  final List<Duration> seeks = [];
  int plays = 0;
  int pauses = 0;
  bool disposed = false;

  Object? loadFails;
  Duration loadedDuration = const Duration(seconds: 95);

  @override
  Stream<Duration> get position => _positions.stream;
  @override
  Stream<bool> get playing => _playings.stream;
  @override
  Stream<void> get completed => _completions.stream;
  @override
  Duration? get duration => loaded.isEmpty ? null : loadedDuration;
  @override
  bool get isPlaying => _playing;
  bool _playing = false;

  @override
  Future<Duration?> load(String path) async {
    if (loadFails != null) throw loadFails!;
    loaded.add(path);
    return loadedDuration;
  }

  @override
  Future<void> play() async {
    plays++;
    _playing = true;
    _playings.add(true);
  }

  @override
  Future<void> pause() async {
    pauses++;
    _playing = false;
    _playings.add(false);
  }

  @override
  Future<void> seek(Duration to) async => seeks.add(to);

  @override
  Future<void> setSpeed(double speed) async => speeds.add(speed);

  @override
  Future<void> dispose() async {
    disposed = true;
    await _positions.close();
    await _playings.close();
    await _completions.close();
  }

  void moveTo(Duration at) => _positions.add(at);
  void finish() => _completions.add(null);
}

void main() {
  late FakePlayback player;
  late int sourceCalls;

  Future<void> boot(
    WidgetTester tester, {
    Future<String> Function()? source,
    Duration? total = const Duration(seconds: 95),
  }) async {
    player = FakePlayback();
    sourceCalls = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildPsTheme(),
        home: Scaffold(
          body: RecordingPlayer(
            source:
                source ??
                () async {
                  sourceCalls++;
                  return '/tmp/uid-1.wav';
                },
            player: player,
            totalDuration: total,
          ),
        ),
      ),
    );
  }

  testWidgets('nothing is downloaded until play is pressed', (tester) async {
    // A note sheet opens far more often than its audio is played, and a
    // download per open spends somebody's data on a file they did not ask for.
    await boot(tester);

    expect(sourceCalls, 0);
    expect(player.loaded, isEmpty);
    expect(find.byKey(const Key('note.player')), findsOneWidget);
  });

  testWidgets('the recording loads and plays on the first press', (
    tester,
  ) async {
    await boot(tester);

    await tester.tap(find.byKey(const Key('note.player.toggle')));
    await tester.pumpAndSettle();

    expect(sourceCalls, 1);
    expect(player.loaded, ['/tmp/uid-1.wav']);
    expect(player.plays, 1);
  });

  testWidgets('a second press pauses rather than reloading', (tester) async {
    await boot(tester);
    await tester.tap(find.byKey(const Key('note.player.toggle')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('note.player.toggle')));
    await tester.pumpAndSettle();

    expect(player.pauses, 1);
    expect(sourceCalls, 1, reason: 'the file is already loaded');
  });

  testWidgets('the position advances as it plays', (tester) async {
    await boot(tester);
    await tester.tap(find.byKey(const Key('note.player.toggle')));
    await tester.pumpAndSettle();

    player.moveTo(const Duration(seconds: 42));
    // Twice: a broadcast stream delivers in a microtask, so the first pump
    // renders the state from before the event arrived.
    await tester.pump();
    await tester.pump();

    expect(find.text('00:42 / 01:35'), findsOneWidget);
  });

  testWidgets('the total is shown before anything is loaded', (tester) async {
    // From the row, so the control is not a blank until the first byte lands.
    await boot(tester);

    expect(find.text('00:00 / 01:35'), findsOneWidget);
  });

  testWidgets('reaching the end rewinds rather than sitting at the end', (
    tester,
  ) async {
    // A player parked at the end with a full bar makes the next press look
    // like it did nothing.
    await boot(tester);
    await tester.tap(find.byKey(const Key('note.player.toggle')));
    await tester.pumpAndSettle();

    player.finish();
    await tester.pumpAndSettle();

    expect(player.seeks, [Duration.zero]);
    expect(player.pauses, 1);
  });

  testWidgets('speed cycles through the three the design offers', (
    tester,
  ) async {
    await boot(tester);

    await tester.tap(find.byKey(const Key('note.player.speed')));
    await tester.pumpAndSettle();
    expect(find.text('1.5×'), findsOneWidget);

    await tester.tap(find.byKey(const Key('note.player.speed')));
    await tester.pumpAndSettle();
    expect(find.text('2.0×'), findsOneWidget);

    await tester.tap(find.byKey(const Key('note.player.speed')));
    await tester.pumpAndSettle();
    expect(find.text('1.0×'), findsOneWidget);
    expect(player.speeds, [1.5, 2.0, 1.0]);
  });

  testWidgets('a download failure says why, and offers to try again', (
    tester,
  ) async {
    // An unreachable server and a certificate this phone will not trust have
    // completely different fixes, and neither is "press it again and hope".
    var attempts = 0;
    await boot(
      tester,
      source: () async {
        attempts++;
        if (attempts == 1) throw const UnreachableFailure();
        return '/tmp/uid-1.wav';
      },
    );

    await tester.tap(find.byKey(const Key('note.player.toggle')));
    await tester.pumpAndSettle();

    expect(find.text(const UnreachableFailure().message), findsOneWidget);

    await tester.tap(find.byKey(const Key('note.player.retry')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('note.player.error')), findsNothing);
    expect(player.loaded, ['/tmp/uid-1.wav']);
  });

  testWidgets('a missing local file says so in its own words', (tester) async {
    await boot(tester, source: () async => throw const AudioMissing());

    await tester.tap(find.byKey(const Key('note.player.toggle')));
    await tester.pumpAndSettle();

    expect(find.text(AudioMissing.message), findsOneWidget);
  });

  testWidgets('audio the server no longer holds is a different sentence', (
    tester,
  ) async {
    // Retention pruned it, most likely. The note and its transcript are fine,
    // and saying "not on this phone any more" would point at the wrong thing.
    await boot(tester, source: () async => throw const AudioMissing.onServer());

    await tester.tap(find.byKey(const Key('note.player.toggle')));
    await tester.pumpAndSettle();

    expect(find.text(AudioMissing.serverMessage), findsOneWidget);
    expect(find.textContaining('transcript are unaffected'), findsOneWidget);
  });

  testWidgets('the player is disposed with the sheet that owns it', (
    tester,
  ) async {
    await boot(tester);
    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));

    expect(player.disposed, isTrue);
  });

  testWidgets(
    'BL-015-T02 RecordingPlayer shows one seek bar and no linear progress',
    (tester) async {
      await boot(tester);
      expect(find.byKey(const Key('note.player.scrub')), findsOneWidget);
      expect(find.byType(Slider), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);

      await tester.tap(find.byKey(const Key('note.player.toggle')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('note.player.scrub')), findsOneWidget);
      expect(find.byType(Slider), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
    },
  );

  testWidgets(
    'BL-015-T03 the seek bar is disabled until audio loads, on phone and iPad',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      for (final size in const [Size(390, 844), Size(768, 1024)]) {
        tester.view.physicalSize = size;
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
        await boot(tester);

        final before = tester.widget<Slider>(
          find.byKey(const Key('note.player.scrub')),
        );
        expect(before.onChanged, isNull, reason: '$size before load');
        expect(before.value, 0);
        await tester.drag(
          find.byKey(const Key('note.player.scrub')),
          const Offset(40, 0),
        );
        await tester.pump();
        expect(player.seeks, isEmpty, reason: '$size drag before load');

        await tester.tap(find.byKey(const Key('note.player.toggle')));
        await tester.pumpAndSettle();
        final after = tester.widget<Slider>(
          find.byKey(const Key('note.player.scrub')),
        );
        expect(after.onChanged, isNotNull, reason: '$size after load');
        await tester.drag(
          find.byKey(const Key('note.player.scrub')),
          const Offset(80, 0),
        );
        await tester.pump();
        expect(player.seeks, isNotEmpty, reason: '$size drag seeks');
      }

      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    },
  );
}
