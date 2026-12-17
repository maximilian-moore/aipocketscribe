import 'dart:async';
import 'dart:typed_data';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';
import 'package:pocketscribe/api/credentials.dart';
import 'package:pocketscribe/api/dio_client.dart';
import 'package:pocketscribe/api/failures.dart';
import 'package:pocketscribe/api/server_probe.dart';
import 'package:pocketscribe/api/tls_trust.dart';
import 'package:pocketscribe/features/auth/signin_controller.dart';
import 'package:pocketscribe/app.dart';
import 'package:pocketscribe/api/notes_api.dart';

import '../../support/fake_notes_api.dart';

import 'package:pocketscribe/audio/recorder.dart';
import 'package:pocketscribe/capture/capture_controller.dart';
import 'package:pocketscribe/features/record/record_providers.dart';
import 'package:pocketscribe/db/database.dart';
import 'package:pocketscribe/features/library/library_controller.dart';
import 'package:pocketscribe/features/library/library_providers.dart';
import 'package:pocketscribe/features/library/library_screen.dart';

const originA = 'http://192.168.1.50:8000';

/// Builds the screen with everything faked. No test here touches the network.
class _Harness {
  _Harness({
    String? savedOrigin,
    Map<String, String>? tokens,
    this.probeResult = const ProbeResult(
      ProbeStatus.reachable,
      detail: 'Server found.',
    ),
    this.trustStore,
  }) : credentials = InMemoryCredentialStore(
         origin: savedOrigin,
         tokens: tokens,
       );

  final InMemoryCredentialStore credentials;

  /// What the stubbed probe answers. Mutable so a test can set it with `..`
  /// alongside the other fake-server knobs.
  ProbeResult probeResult;
  final TrustStore? trustStore;

  final List<String> probedOrigins = [];

  /// Paths actually POSTed to. Counted with an interceptor rather than inside a
  /// mock reply builder: `http_mock_adapter` runs that builder when the route
  /// is registered, so a counter there would report a call that never happened.
  final List<String> posted = [];

  int get loginCalls => posted.where((p) => p == '/api/login').length;
  int get deviceRegistrations =>
      posted.where((p) => p == '/api/devices').length;

  /// What the fake server does when asked to sign in.
  int loginStatus = 200;
  Map<String, dynamic> loginBody = const {
    'user': {'id': 1, 'email': 'max@example.com'},
  };
  DioException? loginThrows;

  /// What `/api/session` answers. 401 is an expired or signed-out session,
  /// which is the ordinary case on a fresh install.
  int sessionStatus = 401;

  /// Closed by [_pump]'s tear-down. The library opens the outbox as soon as it
  /// is on screen, and the real provider would go to the filesystem for it.
  final db = PsDatabase.memory();

  Future<PsApiClient> _factory(String origin) async {
    final client = await PsApiClient.create(
      origin: origin,
      credentials: credentials,
      cookies: CookieJar(),
    );
    client.dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          if (options.method == 'POST') posted.add(options.path);
          handler.next(options);
        },
      ),
    );
    final adapter = DioAdapter(
      dio: client.dio,
      matcher: const UrlRequestMatcher(),
    );
    adapter.onPost('/api/login', (server) {
      if (loginThrows != null) {
        server.throws(0, loginThrows!);
      } else {
        server.reply(loginStatus, loginBody);
      }
    }, data: Matchers.any);
    adapter.onPost(
      '/api/register',
      (server) => server.reply(loginStatus, loginBody),
      data: Matchers.any,
    );
    adapter.onPost(
      '/api/devices',
      (server) => server.reply(200, {'id': 5, 'token': 'ps_live_token'}),
      data: Matchers.any,
    );
    adapter.onGet(
      '/api/session',
      (server) => sessionStatus == 200
          ? server.reply(200, loginBody)
          : server.reply(sessionStatus, {'detail': 'login required'}),
    );
    return client;
  }

  Widget build() => ProviderScope(
    overrides: [
      credentialStoreProvider.overrideWithValue(credentials),
      clientFactoryProvider.overrideWithValue(_factory),
      proberProvider.overrideWithValue((origin) async {
        probedOrigins.add(origin);
        return probeResult;
      }),
      trustStoreProvider.overrideWithValue(trustStore),
      // The real one asks the platform for the phone's name, which no widget
      // test should have to stand up a channel for.
      deviceNamerProvider.overrideWithValue(() async => 'Test phone'),
      // Signing in now lands on the library, which opens the outbox. The real
      // provider goes to the filesystem for it.
      databaseProvider.overrideWithValue(db),
      // The library's own networking is tested in its own file. Here it is
      // stubbed so that these tests assert one thing — that a signed-in app
      // reaches the library — rather than also holding a `/api/notes` request
      // open past the end of the test.
      // The shell also owns the microphone. The real provider opens one.
      captureControllerProvider.overrideWithValue(
        CaptureController(
          recorder: _SilentRecorder(),
          outbox: db.localRecordingsDao,
          newUid: () => 'uid-test',
          pathFor: (uid) => '/tmp/$uid.pcm',
        ),
      ),
      libraryControllerProvider.overrideWith(
        (ref, origin) => LibraryController(
          api: _SilentNotesApi(),
          outbox: db.localRecordingsDao,
        ),
      ),
    ],
    // The whole app, not just the screen: restoring a session replaces the
    // sign-in screen, and that transition is part of what is under test.
    child: const PocketScribeApp(),
  );
}

/// A recorder that never opens a microphone. The shell builds a capture
/// controller whether or not anything is recording, and a widget test has no
/// platform channel to answer one.
class _SilentRecorder implements Recorder {
  final _frames = StreamController<Uint8List>.broadcast();

  @override
  Stream<Uint8List> get frames => _frames.stream;
  @override
  bool get isRecording => false;
  @override
  int get bytesWritten => 0;

  @override
  CaptureDiagnostics get diagnostics => CaptureDiagnostics.none;
  @override
  Future<bool> hasPermission() async => false;
  @override
  Future<void> start(String filePath) async {}
  @override
  Future<String?> stop() async => null;
  @override
  Future<void> pause() async {}
  @override
  Future<void> resume() async {}
  @override
  Future<void> cancel() async {}
  @override
  Future<void> dispose() async => _frames.close();
}

/// Answers every library query with nothing, without touching the network.
class _SilentNotesApi extends FakeNotesApiBase {
  @override
  Future<List<NoteCard>> list({
    String? query,
    NoteFilter filter = NoteFilter.all,
    String? tag,
    bool hasOpenTodos = false,
    NoteSort sort = NoteSort.newest,
  }) async => const [];
}

Future<void> _pump(WidgetTester tester, _Harness harness) async {
  // Taller than the 800x600 default: the card does not fit a 600px viewport,
  // which is true of a real phone in landscape too. It lives in a
  // SingleChildScrollView for exactly that reason, and _tap scrolls to what it
  // is about to press rather than assuming everything is on screen.
  tester.view.physicalSize = const Size(1000, 1800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(harness.db.close);
  await tester.pumpWidget(harness.build());
  await tester.pumpAndSettle();
}

/// Scroll to a control, then press it.
Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

/// Fill the form and submit. Every sign-in test needs the same three fields.
Future<void> _signIn(
  WidgetTester tester, {
  String server = originA,
  String email = 'max@example.com',
  String password = 'correct-horse',
}) async {
  await tester.enterText(find.byKey(const Key('signin.server')), server);
  await tester.enterText(find.byKey(const Key('signin.email')), email);
  await tester.enterText(find.byKey(const Key('signin.password')), password);
  await _tap(tester, find.text('Sign in'));
}

void main() {
  testWidgets('the server address is the first field', (tester) async {
    // Above email and password, because there is no default server and a good
    // share of installs are LAN-only. Connecting is the true first-run step.
    final harness = _Harness();
    await _pump(tester, harness);

    final server = tester.getTopLeft(find.byKey(const Key('signin.server')));
    final email = tester.getTopLeft(find.byKey(const Key('signin.email')));
    final password = tester.getTopLeft(
      find.byKey(const Key('signin.password')),
    );
    expect(server.dy, lessThan(email.dy));
    expect(email.dy, lessThan(password.dy));
  });

  testWidgets('server field is pre-filled on second launch', (tester) async {
    // Typed exactly once for the life of the install.
    final harness = _Harness(savedOrigin: originA);
    await _pump(tester, harness);
    expect(find.text('192.168.1.50:8000'), findsOneWidget);
  });

  testWidgets('a fresh install has an empty server field and a hint', (
    tester,
  ) async {
    final harness = _Harness();
    await _pump(tester, harness);
    expect(
      find.text('pocketscribe.local or 192.168.1.50:8000'),
      findsOneWidget,
    );
  });

  testWidgets('shows the unencrypted warning for an http origin', (
    tester,
  ) async {
    // Plain HTTP is allowed — refusing it would lock out the LAN deployment
    // this product exists for — but it never looks safe.
    final harness = _Harness(savedOrigin: originA);
    await _pump(tester, harness);
    expect(find.byKey(const Key('signin.insecureWarning')), findsOneWidget);
  });

  testWidgets('no unencrypted warning for an https origin', (tester) async {
    final harness = _Harness(savedOrigin: 'https://scribe.example.com');
    await _pump(tester, harness);
    expect(find.byKey(const Key('signin.insecureWarning')), findsNothing);
  });

  testWidgets('shows the error text on bad credentials', (tester) async {
    final harness = _Harness()
      ..loginStatus = 401
      ..loginBody = const {'detail': 'wrong email or password'};
    await _pump(tester, harness);

    await _signIn(tester, password: 'nope');

    expect(find.byKey(const Key('signin.formError')), findsOneWidget);
    expect(find.text('wrong email or password'), findsOneWidget);
  });

  testWidgets('an unreachable server is not reported as bad credentials', (
    tester,
  ) async {
    // The acceptance criterion MA-02 singles out. Told the wrong thing here,
    // the user retypes a correct password all evening.
    final harness = _Harness()
      ..loginThrows = DioException(
        requestOptions: RequestOptions(path: '/api/login'),
        type: DioExceptionType.connectionError,
      );
    await _pump(tester, harness);

    await _signIn(tester);

    expect(find.byKey(const Key('signin.formError')), findsNothing);
    final serverError = tester.widget<Text>(
      find.byKey(const Key('signin.serverError')),
    );
    expect(serverError.data, contains('Cannot reach that server'));
  });

  testWidgets('a bad address is rejected before anything is sent', (
    tester,
  ) async {
    final harness = _Harness();
    await _pump(tester, harness);

    await _signIn(
      tester,
      server: 'https://scribe.example.com/dashboard',
      password: 'pw',
    );

    expect(
      tester.widget<Text>(find.byKey(const Key('signin.serverError'))).data,
      'Enter just the address, without a path',
    );
    expect(harness.loginCalls, 0);
  });

  testWidgets('signing in registers this phone as a device', (tester) async {
    // MA-03: the phone becomes a first-class Device so the upload path needs
    // no backend change and the user can revoke it if the phone is lost.
    final harness = _Harness();
    await _pump(tester, harness);

    await _signIn(tester);

    expect(harness.deviceRegistrations, 1);
    expect(await harness.credentials.deviceToken(originA), 'ps_live_token');
    expect(await harness.credentials.origin(), originA);
  });

  testWidgets('a failed sign-in does not remember the server', (tester) async {
    // An origin that could not be signed in to is not the server to remember,
    // or a typo becomes the address the app pre-fills forever.
    final harness = _Harness()..loginStatus = 401;
    await _pump(tester, harness);

    await _signIn(tester, password: 'nope');

    expect(await harness.credentials.origin(), isNull);
    expect(harness.deviceRegistrations, 0);
  });

  testWidgets('the status line reports a server that was found', (
    tester,
  ) async {
    final harness = _Harness(savedOrigin: originA);
    await _pump(tester, harness);
    expect(find.text('Server found.'), findsOneWidget);
    expect(harness.probedOrigins, [originA]);
  });

  testWidgets('a probe result does not survive editing the address', (
    tester,
  ) async {
    // "Server found." under an address that has not been tried is worse than
    // no status at all.
    final harness = _Harness(savedOrigin: originA);
    await _pump(tester, harness);
    expect(find.text('Server found.'), findsOneWidget);

    await tester.enterText(
      find.byKey(const Key('signin.server')),
      '192.168.1.99',
    );
    await tester.pump();
    expect(find.text('Server found.'), findsNothing);
  });

  testWidgets('an untrusted certificate offers its fingerprint', (
    tester,
  ) async {
    final harness = _Harness(
      trustStore: InMemoryTrustStore(),
      probeResult: const ProbeResult(
        ProbeStatus.untrustedCertificate,
        detail: 'Reached the server, but its certificate is not trusted yet.',
        failure: CertificateFailure(
          origin: 'https://scribe.example.com',
          fingerprint: 'AA:BB:CC:DD',
          isChange: false,
        ),
      ),
    );
    await _pump(tester, harness);
    await tester.enterText(
      find.byKey(const Key('signin.server')),
      'scribe.example.com',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('signin.certificate')), findsOneWidget);
    expect(find.text('AA:BB:CC:DD'), findsOneWidget);
    expect(find.text('This matches my server — trust it'), findsOneWidget);
  });

  testWidgets('a CHANGED certificate is refused with no way to accept it', (
    tester,
  ) async {
    // The one case that actually indicates an attack. A button here would
    // train people to click through it.
    final harness = _Harness(
      trustStore: InMemoryTrustStore(),
      probeResult: const ProbeResult(
        ProbeStatus.untrustedCertificate,
        detail: 'Certificate changed.',
        failure: CertificateFailure(
          origin: 'https://scribe.example.com',
          fingerprint: '11:22:33:44',
          isChange: true,
        ),
      ),
    );
    await _pump(tester, harness);
    await tester.enterText(
      find.byKey(const Key('signin.server')),
      'scribe.example.com',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('signin.certificate')), findsOneWidget);
    expect(find.text('This matches my server — trust it'), findsNothing);
  });

  testWidgets('the create-account link switches the form', (tester) async {
    final harness = _Harness();
    await _pump(tester, harness);
    expect(find.text('Sign in'), findsOneWidget);
    await _tap(tester, find.byKey(const Key('signin.toggleMode')));
    expect(find.text('Create account'), findsOneWidget);
    expect(find.text('I already have an account'), findsOneWidget);
  });

  testWidgets('a valid session survives a relaunch, with no password retyped', (
    tester,
  ) async {
    // MA-02 acceptance 4. The cookie jar is persisted, so the session is
    // already there — it just has to be asked about. Without this the app
    // shows sign-in on every launch and makes the user retype a password that
    // was never wrong.
    final harness = _Harness(savedOrigin: originA)..sessionStatus = 200;
    await _pump(tester, harness);
    expect(
      harness.credentials.origin(),
      completion(originA),
      reason: 'and the server is still remembered',
    );
    expect(find.byKey(const Key('signin.password')), findsNothing);
    expect(
      find.byType(LibraryScreen),
      findsOneWidget,
      reason: 'a restored session lands on the library, not on sign-in',
    );
    expect(harness.loginCalls, 0, reason: 'no credentials were sent');
  });

  testWidgets('an expired session falls back to sign-in, server pre-filled', (
    tester,
  ) async {
    final harness = _Harness(savedOrigin: originA)..sessionStatus = 401;
    await _pump(tester, harness);
    expect(find.byKey(const Key('signin.password')), findsOneWidget);
    expect(find.text('192.168.1.50:8000'), findsOneWidget);
  });

  testWidgets('an unreachable server on relaunch does not force a sign-out', (
    tester,
  ) async {
    // Being briefly off the network is not a reason to throw away a session
    // that may still be perfectly good.
    final harness = _Harness(savedOrigin: originA)
      ..sessionStatus = 503
      ..probeResult = const ProbeResult(
        ProbeStatus.unreachable,
        detail: 'Cannot reach that server.',
      );
    await _pump(tester, harness);
    expect(find.byKey(const Key('signin.password')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a 200 with no account is not a successful sign-in', (
    tester,
  ) async {
    // Otherwise the app reports itself signed in as nobody, and every screen
    // after this assumes there is an account.
    final harness = _Harness()..loginBody = const {'ok': true};
    await _pump(tester, harness);
    await _signIn(tester);
    expect(find.byKey(const Key('signin.formError')), findsOneWidget);
    expect(find.byType(LibraryScreen), findsNothing);
    expect(await harness.credentials.origin(), isNull);
  });

  testWidgets('BL-015-T05 the sign-in header reads AI PocketScribe', (
    tester,
  ) async {
    await _pump(tester, _Harness());
    expect(find.text('AI PocketScribe'), findsOneWidget);
    expect(find.text('PocketScribe'), findsNothing);
  });
}
