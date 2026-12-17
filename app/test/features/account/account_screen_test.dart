import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketscribe/api/credentials.dart';
import 'package:pocketscribe/api/failures.dart';
import 'package:pocketscribe/api/device_api.dart';
import 'package:pocketscribe/api/connection_check.dart';
import 'package:pocketscribe/audio/mic_check.dart';
import 'package:pocketscribe/db/database.dart';
import 'package:pocketscribe/db/tables.dart';
import 'package:pocketscribe/features/account/account_screen.dart';
import 'package:pocketscribe/features/account/sign_out.dart';
import 'package:pocketscribe/theme/theme.dart';
import 'package:pocketscribe/theme/tokens.dart';

PsDevice _device({int id = 1, String name = 'Max phone'}) =>
    PsDevice(id: id, name: name, tokenPrefix: 'ps_liv');

void main() {
  group('AccountScreen', () {
    late List<String> changedTo;
    late int signOuts;
    late List<bool> simpleChanges;

    Future<void> boot(
      WidgetTester tester, {
      String origin = 'https://scribe.example',
      int pending = 0,
      List<PsDevice> devices = const [],
      bool simpleControls = false,
      bool screenReader = false,
      MicCheckRunner? micCheck,
      Future<CheckReport> Function()? connectionCheck,
      Future<void> Function({
        required String currentPassword,
        required String newPassword,
      })?
      onChangePassword,
      Future<bool> Function(String url)? onOpenExternalUrl,
    }) async {
      changedTo = [];
      signOuts = 0;
      simpleChanges = [];
      final screen = AccountScreen(
        email: 'max@example.com',
        origin: origin,
        devices: () async => devices,
        pendingCount: () async => pending,
        simpleControls: simpleControls,
        onSimpleControlsChanged: simpleChanges.add,
        onMicCheck: micCheck,
        onConnectionCheck: connectionCheck,
        onChangeServer: (next) async => changedTo.add(next),
        onSignOut: () async {
          signOuts++;
          return const [];
        },
        onChangePassword: onChangePassword,
        onOpenExternalUrl: onOpenExternalUrl,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: buildPsTheme(),
          home: screenReader
              ? MediaQuery(
                  data: const MediaQueryData(accessibleNavigation: true),
                  child: screen,
                )
              : screen,
        ),
      );
      await tester.pump();
      await tester.pump();
    }

    testWidgets('changing the server ends the session', (tester) async {
      // Not a settings tweak. A session cookie and a device token issued by
      // one server mean nothing to another.
      await boot(tester);
      await tester.enterText(
        find.byKey(const Key('account.serverField')),
        'https://newbox.example',
      );
      await tester.tap(find.byKey(const Key('account.changeServer')));
      await tester.pumpAndSettle();

      expect(
        find.byKey(const Key('account.confirm')),
        findsOneWidget,
        reason: 'being signed out is worth warning about first',
      );
      expect(find.textContaining('signed out'), findsOneWidget);

      await tester.tap(find.byKey(const Key('account.confirm.ok')));
      await tester.pumpAndSettle();

      expect(changedTo, ['https://newbox.example']);
    });

    testWidgets('cancelling the server change does nothing', (tester) async {
      await boot(tester);
      await tester.enterText(
        find.byKey(const Key('account.serverField')),
        'https://newbox.example',
      );
      await tester.tap(find.byKey(const Key('account.changeServer')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('account.confirm.cancel')));
      await tester.pumpAndSettle();

      expect(changedTo, isEmpty);
    });

    testWidgets('a malformed address is refused before anything is sent', (
      tester,
    ) async {
      await boot(tester);
      await tester.enterText(
        find.byKey(const Key('account.serverField')),
        'ftp://nope',
      );
      await tester.tap(find.byKey(const Key('account.changeServer')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('account.serverError')), findsOneWidget);
      expect(changedTo, isEmpty);
      expect(find.byKey(const Key('account.confirm')), findsNothing);
    });

    testWidgets('changing the server warns that queued recordings are lost', (
      tester,
    ) async {
      // They were captured for the old server and cannot follow the phone to
      // a new one. Somebody told the number can choose to wait for the upload
      // instead, which is the point of asking rather than acting.
      await boot(tester, pending: 2);
      await tester.enterText(
        find.byKey(const Key('account.serverField')),
        'https://newbox.example',
      );
      await tester.tap(find.byKey(const Key('account.changeServer')));
      await tester.pumpAndSettle();

      expect(find.textContaining('2 recordings'), findsWidgets);
      expect(find.textContaining('deletes them from this phone'), findsWidgets);
      expect(
        find.textContaining('wait for the upload'),
        findsWidgets,
        reason: 'the way out has to be on the screen, not inferred',
      );
    });

    testWidgets('cancelling that warning keeps the server and the queue', (
      tester,
    ) async {
      await boot(tester, pending: 2);
      await tester.enterText(
        find.byKey(const Key('account.serverField')),
        'https://newbox.example',
      );
      await tester.tap(find.byKey(const Key('account.changeServer')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('account.confirm.cancel')));
      await tester.pumpAndSettle();

      expect(changedTo, isEmpty);
    });

    testWidgets('an empty outbox is not warned about', (tester) async {
      // Threatening somebody with the loss of nothing trains them to click
      // through the dialog that matters.
      await boot(tester, pending: 0);
      await tester.enterText(
        find.byKey(const Key('account.serverField')),
        'https://newbox.example',
      );
      await tester.tap(find.byKey(const Key('account.changeServer')));
      await tester.pumpAndSettle();

      expect(find.textContaining('deletes'), findsNothing);
      await tester.tap(find.byKey(const Key('account.confirm.ok')));
      await tester.pumpAndSettle();
      expect(changedTo, ['https://newbox.example']);
    });

    testWidgets('shows an insecure marker for an http origin', (tester) async {
      await boot(tester, origin: 'http://192.168.1.20:8000');

      final marker = tester.widget<Text>(
        find.byKey(const Key('account.insecureMarker')),
      );
      expect(marker.data, contains('unencrypted'));
      expect(marker.style!.color, PsColors.danger);
    });

    testWidgets('an https origin is not marked insecure', (tester) async {
      await boot(tester, origin: 'https://scribe.example');
      final marker = tester.widget<Text>(
        find.byKey(const Key('account.insecureMarker')),
      );
      expect(marker.data, 'encrypted');
    });

    testWidgets('sign out warns when the outbox is not empty', (tester) async {
      // "Some data may be lost" is a sentence people click through. These are
      // recordings that exist nowhere else, so they are counted and named.
      await boot(tester, pending: 2);
      await _tapSignOut(tester);
      await tester.pumpAndSettle();

      expect(find.textContaining('2 recordings'), findsWidgets);
      expect(find.textContaining('not stored anywhere else'), findsOneWidget);
    });

    testWidgets('cancelling that warning does not sign out', (tester) async {
      await boot(tester, pending: 2);
      await _tapSignOut(tester);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('account.confirm.cancel')));
      await tester.pumpAndSettle();

      expect(signOuts, 0);
    });

    testWidgets('confirming signs out', (tester) async {
      await boot(tester, pending: 1);
      await _tapSignOut(tester);
      await tester.pumpAndSettle();
      expect(
        find.textContaining('1 recording has'),
        findsWidgets,
        reason: 'one recording, not "1 recordings"',
      );
      await tester.tap(find.byKey(const Key('account.confirm.ok')));
      await tester.pumpAndSettle();

      expect(signOuts, 1);
    });

    testWidgets('the simple recording controls setting can be turned on', (
      tester,
    ) async {
      await boot(tester);
      final toggle = find.byKey(const Key('account.simpleControls'));

      expect(tester.widget<Switch>(toggle).value, isFalse);
      await tester.tap(toggle);
      await tester.pumpAndSettle();

      expect(simpleChanges, [true]);
      expect(tester.widget<Switch>(toggle).value, isTrue);
    });

    testWidgets('a screen reader forces it on and says why', (tester) async {
      // The gesture cannot be operated with a screen reader at all, so this is
      // not a preference while one is running. A switch that sat there
      // apparently disobeying the user would be worse than no switch.
      await boot(tester, screenReader: true);
      final toggle = find.byKey(const Key('account.simpleControls'));

      expect(tester.widget<Switch>(toggle).value, isTrue);
      expect(tester.widget<Switch>(toggle).onChanged, isNull);
      expect(
        find.textContaining('on automatically while a screen reader'),
        findsOneWidget,
      );
    });

    /// The check that ends the guessing.
    ///
    /// Recording failed on a real phone for weeks while every test agreed it
    /// worked, because "nothing was recorded" is what the app said whether
    /// the system was muting it, the capture had been routed to a Bluetooth
    /// accessory, or the audio plugin was wedged. Those have different fixes
    /// and only some of them are ours, so the app has to be able to say which.
    group('the microphone check', () {
      MicCheckReport working() => const MicCheckReport({
        'device': 'Test Phone',
        'peakSample': 8123,
        'bytesCaptured': 64000,
        'inputs': ['builtinMic · Built-in microphone'],
        'verdict': 'working — captured 64000 bytes, peak 8123 of 32767',
      });

      MicCheckReport silentWithBluetooth() => const MicCheckReport({
        'device': 'Test Phone',
        'peakSample': 0,
        'bytesCaptured': 0,
        'inputs': ['builtinMic · Built-in microphone', 'bluetoothSco · Watch'],
        'verdict': 'no audio at all — the microphone delivered nothing',
      });

      /// The card sits below the fold on a test-sized screen, so the button
      /// has to be scrolled to before it can be pressed.
      Future<void> runCheck(WidgetTester tester) async {
        final button = find.byKey(const Key('account.micCheck'));
        await tester.ensureVisible(button);
        await tester.pumpAndSettle();
        await tester.tap(button);
        await tester.pump();
        await tester.pump();
      }

      testWidgets('is not offered where there is nothing to run', (
        tester,
      ) async {
        await boot(tester);
        expect(find.byKey(const Key('account.micCheck')), findsNothing);
      });

      testWidgets('reports a microphone that works', (tester) async {
        await boot(tester, micCheck: () async => working());

        await runCheck(tester);

        expect(
          find.byKey(const Key('account.micCheckVerdict')),
          findsOneWidget,
        );
        expect(find.textContaining('peak 8123'), findsWidgets);
        expect(
          find.byKey(const Key('account.micCheckBluetooth')),
          findsNothing,
          reason: 'nothing was wrong, so nothing is blamed',
        );
      });

      testWidgets('names Bluetooth when the capture was silent', (
        tester,
      ) async {
        // The most likely cause of a silent capture, and the one a user can
        // rule out in five seconds without touching a setting.
        await boot(tester, micCheck: () async => silentWithBluetooth());

        await runCheck(tester);

        expect(
          find.byKey(const Key('account.micCheckBluetooth')),
          findsOneWidget,
        );
      });

      testWidgets('a check that throws becomes the finding', (tester) async {
        // A diagnostic that crashes tells the user less than one that says
        // what went wrong.
        await boot(
          tester,
          micCheck: () async => throw StateError('channel is missing'),
        );

        await runCheck(tester);

        expect(find.textContaining('channel is missing'), findsWidgets);
      });
    });

    testWidgets('the device list is shown', (tester) async {
      await boot(tester, devices: [_device(id: 4, name: 'Kitchen scribe')]);
      // Scrolled to, because the card sits below the connection and
      // microphone checks and a `ListView` has not built what is off screen.
      await tester.scrollUntilVisible(
        find.text('Kitchen scribe'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Kitchen scribe'), findsOneWidget);
    });
    testWidgets('the connection check is hidden when there is none', (
      tester,
    ) async {
      // A button that can only fail is worse than no button.
      await boot(tester);

      expect(find.byKey(const Key('account.connectionCheck')), findsNothing);
    });

    testWidgets('the connection check names the step that failed', (
      tester,
    ) async {
      // The whole reason the check exists: four failures that used to look
      // identical, told apart on the phone.
      await boot(
        tester,
        connectionCheck: () async =>
            const CheckReport('https://scribe.example', [
              CheckStep('The server answers', CheckOutcome.pass, 'reachable'),
              CheckStep(
                'This phone is paired',
                CheckOutcome.fail,
                'no device token on this phone',
              ),
              CheckStep.skipped('The server accepts this phone'),
              CheckStep.skipped('An upload arrives'),
            ]),
      );
      await tester.scrollUntilVisible(
        find.byKey(const Key('account.connectionCheck')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(
        find.byKey(const Key('account.connectionCheck')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('account.connectionCheck')));
      await tester.pumpAndSettle();

      expect(find.text('no device token on this phone'), findsOneWidget);
      expect(find.text('not checked'), findsNWidgets(2));
      expect(
        find.byKey(const Key('account.connectionReport')),
        findsOneWidget,
        reason: 'and there is something to copy into a bug report',
      );
    });

    testWidgets('BL-015-T05 the version footer names AI PocketScribe', (
      tester,
    ) async {
      await boot(tester);
      await tester.scrollUntilVisible(
        find.byKey(const Key('account.version')),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('AI PocketScribe · Version 0.1.0+1'), findsOneWidget);
    });

    testWidgets(
      'BL-017-T07 Change password validates locally, submits, and shows a 403 inline',
      (tester) async {
        final calls = <(String, String)>[];
        Object? failure;
        await boot(
          tester,
          onChangePassword:
              ({
                required String currentPassword,
                required String newPassword,
              }) async {
                calls.add((currentPassword, newPassword));
                final error = failure;
                if (error != null) throw error;
              },
        );
        await tester.scrollUntilVisible(
          find.byKey(const Key('account.passwordCard')),
          300,
          scrollable: find.byType(Scrollable).first,
        );

        Future<void> fill({
          required String current,
          required String next,
          required String confirm,
        }) async {
          await tester.enterText(
            find.byKey(const Key('account.password.current')),
            current,
          );
          await tester.enterText(
            find.byKey(const Key('account.password.new')),
            next,
          );
          await tester.enterText(
            find.byKey(const Key('account.password.confirm')),
            confirm,
          );
        }

        await fill(current: '', next: 'longenough1', confirm: 'longenough1');
        await tester.tap(find.byKey(const Key('account.password.submit')));
        await tester.pump();
        expect(find.text('Enter your current password.'), findsOneWidget);
        expect(calls, isEmpty);

        await fill(current: 'old-password', next: 'short', confirm: 'short');
        await tester.tap(find.byKey(const Key('account.password.submit')));
        await tester.pump();
        expect(
          find.text('New password must be at least 10 characters.'),
          findsOneWidget,
        );
        expect(calls, isEmpty);

        await fill(
          current: 'old-password',
          next: 'longenough1',
          confirm: 'longenough2',
        );
        await tester.tap(find.byKey(const Key('account.password.submit')));
        await tester.pump();
        expect(
          find.text('New password and confirmation do not match.'),
          findsOneWidget,
        );
        expect(calls, isEmpty);

        await fill(
          current: 'old-password',
          next: 'longenough1',
          confirm: 'longenough1',
        );
        await tester.ensureVisible(
          find.byKey(const Key('account.password.submit')),
        );
        await tester.tap(find.byKey(const Key('account.password.submit')));
        await tester.pump();
        expect(calls, [('old-password', 'longenough1')]);
        expect(
          find.text('Password updated — other browsers were signed out'),
          findsOneWidget,
        );
        expect(
          tester
              .widget<TextField>(
                find.byKey(const Key('account.password.current')),
              )
              .controller!
              .text,
          isEmpty,
        );
        expect(signOuts, 0);

        failure = const UnauthorizedFailure('current password is wrong');
        await fill(
          current: 'wrong-password',
          next: 'longenough1',
          confirm: 'longenough1',
        );
        await tester.ensureVisible(
          find.byKey(const Key('account.password.submit')),
        );
        await tester.tap(find.byKey(const Key('account.password.submit')));
        await tester.pump();
        expect(find.text('current password is wrong'), findsOneWidget);
        expect(signOuts, 0);
        expect(find.byType(AccountScreen), findsOneWidget);
      },
    );

    testWidgets(
      'BL-017-T08 the Web dashboard card opens and copies the server origin',
      (tester) async {
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.binding.setSurfaceSize(const Size(800, 1600));
        const origin = 'https://scribe.example';
        String? opened;
        await boot(
          tester,
          origin: origin,
          onOpenExternalUrl: (url) async {
            opened = url;
            return true;
          },
        );
        await tester.scrollUntilVisible(
          find.byKey(const Key('account.webCard')),
          300,
          scrollable: find.byType(Scrollable).first,
        );

        expect(find.text(origin), findsWidgets);
        expect(find.textContaining('hardware recorder'), findsOneWidget);
        expect(find.textContaining('MCP'), findsOneWidget);
        expect(find.textContaining('API keys'), findsOneWidget);

        await tester.ensureVisible(find.byKey(const Key('account.openWeb')));
        await tester.tap(find.byKey(const Key('account.openWeb')));
        await tester.pump();
        expect(opened, origin);

        String? copiedText;
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'Clipboard.setData') {
              final args = call.arguments;
              if (args is Map) copiedText = args['text'] as String?;
              return null;
            }
            if (call.method == 'Clipboard.getData') {
              return {'text': copiedText};
            }
            return null;
          },
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          ),
        );
        await tester.ensureVisible(find.byKey(const Key('account.copyWeb')));
        await tester.tap(find.byKey(const Key('account.copyWeb')));
        await tester.pump();
        await tester.pump();
        expect(find.text('Link copied'), findsOneWidget);
        expect(copiedText, origin);
      },
    );

    testWidgets('BL-017-T08 a failed browser open says to copy the link', (
      tester,
    ) async {
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.binding.setSurfaceSize(const Size(800, 1600));
      await boot(tester, onOpenExternalUrl: (url) async => false);
      await tester.ensureVisible(find.byKey(const Key('account.openWeb')));
      await tester.tap(find.byKey(const Key('account.openWeb')));
      await tester.pump();
      await tester.pump();
      expect(
        find.text('Could not open the browser. Use Copy link instead.'),
        findsOneWidget,
      );
    });
  });

  group('SignOut', () {
    late PsDatabase db;
    late Directory dir;
    late InMemoryCredentialStore credentials;

    setUp(() async {
      db = PsDatabase.memory();
      dir = await Directory.systemTemp.createTemp('ps-signout-');
      credentials = InMemoryCredentialStore();
      await credentials.setOrigin('https://scribe.example');
      await credentials.setDeviceToken('https://scribe.example', 'ps_live_abc');
    });

    tearDown(() async {
      await db.close();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    Future<void> seed() async {
      await db.localRecordingsDao.enqueue(
        LocalRecordingsCompanion.insert(
          uid: 'uid-1',
          mode: RecordingMode.quicknote,
          startedAt: DateTime.utc(2026, 9, 4),
          filePath: '${dir.path}/uid-1.pcm',
        ),
      );
      File('${dir.path}/uid-1.pcm').writeAsBytesSync([1, 2, 3]);
    }

    test('sign out deletes the local database and audio files', () async {
      // A phone is lent, sold and stolen. Recordings of meetings somebody
      // agreed to under one assumption must not stay on it under another.
      await seed();
      expect(await db.localRecordingsDao.pendingCount(), 1);
      expect(dir.listSync(), isNotEmpty);

      final devices = _FakeDevices();
      final problems = await SignOut(
        revokeDevice: devices.revokeThisDevice,
        endSession: () async {},
        credentials: credentials,
        database: db,
        recordingsDir: dir,
      )();

      expect(problems, isEmpty);
      expect(await db.localRecordingsDao.pendingCount(), 0);
      expect(dir.existsSync(), isFalse);
      expect(await credentials.origin(), isNull);
      expect(await credentials.deviceToken('https://scribe.example'), isNull);
    });

    test('sign out deletes cached audio too', () async {
      // MA-21 caches downloaded recordings so a second play costs nothing.
      // That cache holds other people's voices as much as this user's — a
      // meeting downloaded to listen to lives there — so a signed-out phone
      // retaining nothing has to mean this as well.
      final cache = await Directory.systemTemp.createTemp('ps-audio-cache-');
      addTearDown(() async {
        if (cache.existsSync()) await cache.delete(recursive: true);
      });
      await File('${cache.path}/uid-1.wav').writeAsBytes([1, 2, 3]);

      final problems = await SignOut(
        revokeDevice: _FakeDevices().revokeThisDevice,
        endSession: () async {},
        credentials: credentials,
        database: db,
        recordingsDir: dir,
        audioCacheDir: cache,
      )();

      expect(problems, isEmpty);
      expect(cache.existsSync(), isFalse);
    });

    test('sign out revokes the device token', () async {
      final devices = _FakeDevices();
      await SignOut(
        revokeDevice: devices.revokeThisDevice,
        endSession: () async {},
        credentials: credentials,
        database: db,
        recordingsDir: dir,
      )();

      expect(devices.revoked, 1);
    });

    test('a failed revoke still wipes the phone', () async {
      // The local wipe is the part this phone controls. Leaving notes and
      // audio behind because the network was down would be the worse failure.
      await seed();
      final problems = await SignOut(
        revokeDevice: _FakeDevices(throws: true).revokeThisDevice,
        endSession: () async {},
        credentials: credentials,
        database: db,
        recordingsDir: dir,
      )();

      expect(problems, hasLength(1));
      expect(problems.single, contains('un-paired'));
      expect(await db.localRecordingsDao.pendingCount(), 0);
      expect(dir.existsSync(), isFalse);
      expect(await credentials.origin(), isNull);
    });

    test('one failing step does not stop the others', () async {
      await seed();
      final problems = await SignOut(
        revokeDevice: _FakeDevices().revokeThisDevice,
        endSession: () async => throw StateError('offline'),
        credentials: credentials,
        database: db,
        recordingsDir: dir,
      )();

      expect(problems, hasLength(1));
      expect(await db.localRecordingsDao.pendingCount(), 0);
      expect(dir.existsSync(), isFalse);
      expect(await credentials.origin(), isNull);
    });
  });
}

class _FakeDevices {
  _FakeDevices({this.throws = false});

  final bool throws;
  int revoked = 0;

  Future<void> revokeThisDevice() async {
    if (throws) throw StateError('offline');
    revoked++;
  }
}

/// Sign out sits at the bottom of a lazily built list, and MA-17's
/// recording-controls card pushed it off the first screenful — where a
/// `ListView` has not built it at all, so no finder can reach it.
Future<void> _tapSignOut(WidgetTester tester) async {
  await tester.scrollUntilVisible(
    find.byKey(const Key('account.signOut')),
    200,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.tap(find.byKey(const Key('account.signOut')));
}
