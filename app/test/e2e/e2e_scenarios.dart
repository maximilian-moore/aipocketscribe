import 'dart:async';
import 'dart:io';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:dio_cookie_manager/dio_cookie_manager.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketscribe/api/credentials.dart';
import 'package:pocketscribe/api/dio_client.dart';
import 'package:pocketscribe/app.dart';
import 'package:pocketscribe/audio/chunker.dart';
import 'package:pocketscribe/db/database.dart';
import 'package:pocketscribe/db/tables.dart';
import 'package:pocketscribe/features/auth/signin_controller.dart';
import 'package:pocketscribe/features/library/library_providers.dart';
import 'package:pocketscribe/features/record/record_button.dart';
import 'package:pocketscribe/features/record/record_providers.dart';
import 'package:pocketscribe/settings/app_settings.dart';

import 'synthetic_recorder.dart';

/// Example account phrase for the live-backend suite. Not a credential.
const _signInPhrase = 'E2eTestPass!1234'; // example

const _phrases = ['quarterly report to Sarah', 'Rechnung bezahlen'];

var _accounts = 0;

/// The live-backend scenarios, shared by the host VM and device entries.
void registerE2eScenarios({required String origin, String? skipReason}) {
  final skip = skipReason != null;

  setUp(() {
    HttpOverrides.global = LiveHttp();
  });

  testWidgets(
    'BL-003-T01 sign in registers a device against the live backend',
    (tester) async {
      await _requireOrigin(origin);
      final world = await E2eWorld.open(origin: origin);
      addTearDown(() => world.close(tester));
      await world.show(tester);
      await world.signIn(tester, scenario: 't01');

      expect(find.byKey(const Key('shell.record')), findsOneWidget);
      final token = await world.credentials.deviceToken(origin);
      expect(token, isNotNull);
      expect(world.credentials.tokens.containsKey(origin), isTrue);

      final devices = await world.getJson('/api/devices');
      final active = [
        for (final device in devices as List)
          if (device is Map && device['revoked'] != true) device,
      ];
      expect(active, hasLength(1));
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 2)),
  );

  testWidgets(
    'BL-003-T02 hold to record uploads a quick note and shows it in the library',
    (tester) async {
      await _requireOrigin(origin);
      final world = await E2eWorld.open(origin: origin);
      addTearDown(() => world.close(tester));
      await world.show(tester);
      await world.signIn(tester, scenario: 't02');
      await world.holdRecord(tester);
      final note = await world.waitForNote(tester, mode: 'quicknote');
      expect(note['enrich_status'], 'ok');
      final raw = note['raw_transcript'] as String;
      for (final phrase in _phrases) {
        expect(raw, contains(phrase));
      }
      await world.backToLibrary(tester);
      expect(_noteCard(), findsOneWidget);
      expect(find.text('quicknote'), findsWidgets);
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 3)),
  );

  testWidgets(
    'BL-003-T03 meeting consent gates capture and the note keeps the transcript',
    (tester) async {
      await _requireOrigin(origin);
      final world = await E2eWorld.open(origin: origin);
      addTearDown(() => world.close(tester));
      await world.show(tester);
      await world.signIn(tester, scenario: 't03');

      await world.tapRecord(tester);
      expect(find.byKey(const Key('consent.cancel')), findsOneWidget);
      await tester.tap(find.byKey(const Key('consent.cancel')));
      await tester.pump();
      await world.until(tester, () async {
        final rows = await world.db.select(world.db.localRecordings).get();
        final files = world.pcmFiles();
        return rows.isEmpty && files.isEmpty;
      });
      expect(await world.db.select(world.db.localRecordings).get(), isEmpty);
      expect(world.pcmFiles(), isEmpty);

      await world.tapRecord(tester);
      expect(find.text("I've told them — start recording"), findsOneWidget);
      await tester.tap(find.byKey(const Key('consent.agree')));
      await tester.pump();
      await world.until(
        tester,
        () async => find.text('Stop').evaluate().isNotEmpty,
      );
      await tester.tap(find.text('Stop'));
      await tester.pump();

      final note = await world.waitForNote(tester, mode: 'meeting');
      expect(note['enrich_status'], 'no_engine');
      final raw = note['raw_transcript'] as String;
      for (final phrase in _phrases) {
        expect(raw, contains(phrase));
      }

      await world.backToLibrary(tester);
      await tester.tap(_noteCard());
      await tester.pump();
      await world.settle(tester);
      expect(find.text('No meeting summary'), findsOneWidget);
      await tester.tap(find.byKey(const Key('note.segment.transcript')));
      await tester.pump();
      await tester.ensureVisible(find.byKey(const Key('note.finalTranscript')));
      final shown = tester.widget<Text>(
        find.descendant(
          of: find.byKey(const Key('note.finalTranscript')),
          matching: find.byType(Text),
        ),
      );
      expect(shown.data, raw);
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 3)),
  );

  testWidgets(
    'BL-003-T04 a dropped chunk resumes without resending seq 0 or losing bytes',
    (tester) async {
      await _requireOrigin(origin);
      final world = await E2eWorld.open(origin: origin, totalBytes: 350000);
      addTearDown(() => world.close(tester));
      await world.show(tester);
      await world.signIn(tester, scenario: 't04');
      world.drop.failSeq1 = true;
      await world.holdRecord(tester);

      late LocalRecording row;
      await world.until(tester, () async {
        final rows = await world.db.select(world.db.localRecordings).get();
        if (rows.isEmpty) return false;
        row = rows.single;
        return row.chunksAcked == 1 && row.state == RecordingState.retryPending;
      });
      expect(row.chunksAcked, 1);
      expect(row.state, RecordingState.retryPending);
      expect(File(row.filePath).lengthSync(), 350000);
      expect(world.drop.seqs.where((seq) => seq == '0'), hasLength(1));

      final progress = await world.getJson(
        '/device/uploads/${row.uid}',
        deviceToken: await world.credentials.deviceToken(origin),
      );
      expect(progress['next_seq'], 1);
      expect(progress['bytes'], Chunker.chunkBytes);

      final seq0Before = world.drop.seqs.where((seq) => seq == '0').length;
      world.drop.failSeq1 = false;
      // The failed chunk's backoff is still running. Let it finish, then one
      // kick starts the resume from the acknowledged chunk.
      await tester.pump(const Duration(seconds: 3));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(seconds: 3)),
      );
      final sync = world.container.read(syncServiceProvider(origin));
      expect(sync, isNotNull);
      await world.until(tester, () async {
        await sync!.kick();
        final audio = await world.getBytes('/api/audio/${row.uid}');
        return audio != null && audio.length == 350044;
      });
      expect(world.drop.seqs.where((seq) => seq == '0'), hasLength(seq0Before));
      expect(world.drop.sent(seq: '1', length: 160000), isTrue);
      expect(
        world.drop.sent(seq: '2', length: 30000, finalFlag: 'true'),
        isTrue,
      );
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 3)),
  );

  testWidgets(
    'BUG-001 deleting before the final ACK removes an already published note',
    (tester) async {
      await _requireOrigin(origin);
      final world = await E2eWorld.open(origin: origin);
      addTearDown(() => world.close(tester));
      await world.show(tester);
      await world.signIn(tester, scenario: 'cancel-upload');
      final finalAck = Completer<void>();
      world.drop.finalAck = finalAck.future;
      try {
        await world.holdRecord(tester);
        await world.until(tester, () async {
          final notes = await world.getJson('/api/notes') as List;
          return world.drop.finalAckHeld && notes.isNotEmpty;
        });

        await world.backToLibrary(tester);
        final row =
            (await world.db.select(world.db.localRecordings).get()).single;
        final pending = find.byKey(Key('library.pending.${row.uid}'));
        await tester.tap(pending);
        await tester.pumpAndSettle();
        final delete = find.byKey(const Key('pending.delete'));
        await tester.scrollUntilVisible(
          delete,
          200,
          scrollable: find.byType(Scrollable).last,
        );
        await tester.tap(delete);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('pending.confirmDelete.ok')));
        await world.until(tester, () async {
          return await world.db.localRecordingsDao.byUid(row.uid) == null &&
              (await world.getJson('/api/notes') as List).isEmpty;
        });
        expect(await world.getBytes('/api/audio/${row.uid}'), isNull);
        expect(world.pcmFiles(), isEmpty);
        finalAck.complete();
        await world.settle(tester);
        expect(await world.db.localRecordingsDao.byUid(row.uid), isNull);
      } finally {
        if (!finalAck.isCompleted) finalAck.complete();
      }
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 2)),
  );

  testWidgets(
    'BL-003-T05 ticking a to-do persists it and offers UNDO',
    (tester) async {
      await _requireOrigin(origin);
      final world = await E2eWorld.open(origin: origin);
      addTearDown(() => world.close(tester));
      await world.show(tester);
      await world.signIn(tester, scenario: 't05');
      await world.holdRecord(tester);
      await world.waitForNote(tester, mode: 'quicknote');
      await world.backToLibrary(tester);

      await tester.tap(find.byKey(const Key('shell.tab.todos')));
      await tester.pump(const Duration(milliseconds: 400));
      await world.until(
        tester,
        () async => find.byWidgetPredicate(_isTodoCheck).evaluate().isNotEmpty,
      );
      final firstCheck = find.byWidgetPredicate(_isTodoCheck).first;
      final tappedKey = tester.widget(firstCheck).key as ValueKey<String>;
      final tappedId = int.parse(
        tappedKey.value.substring('todos.check.'.length),
      );
      await tester.tap(firstCheck);
      await tester.pump();
      await world.settle(tester);
      expect(find.byKey(const Key('todos.undoBar')), findsOneWidget);
      expect(find.text('UNDO'), findsOneWidget);

      final done = await world.getJson('/api/todos?status=done');
      expect(done, isA<List>());
      final doneIds = (done as List)
          .cast<Map<String, dynamic>>()
          .map((item) => item['id'] as int)
          .toList();
      expect(doneIds, contains(tappedId));
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 3)),
  );

  testWidgets(
    'BL-003-T06 sign-out revokes the device and wipes the phone',
    (tester) async {
      await _requireOrigin(origin);
      final world = await E2eWorld.open(origin: origin);
      addTearDown(() => world.close(tester));
      await world.show(tester);
      await world.signIn(tester, scenario: 't06');

      final token = await world.credentials.deviceToken(origin);
      expect(token, isNotNull);
      final savedCookies = CookieJar();
      await savedCookies.saveFromResponse(
        Uri.parse(origin),
        await world.cookies.loadForRequest(Uri.parse(origin)),
      );

      await tester.tap(find.byKey(const Key('library.account')));
      await tester.pump();
      await world.settle(tester);
      await tester.scrollUntilVisible(
        find.byKey(const Key('account.signOut')),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.byKey(const Key('account.signOut')));
      await tester.pump();
      await world.settle(tester);
      await tester.tap(find.byKey(const Key('account.confirm.ok')));
      await tester.pump();
      await world.until(
        tester,
        () async => find.byKey(const Key('signin.email')).evaluate().isNotEmpty,
      );

      expect(await world.credentials.deviceToken(origin), isNull);
      expect(await world.db.select(world.db.localRecordings).get(), isEmpty);
      expect(await world.db.select(world.db.localNotes).get(), isEmpty);
      expect(await world.db.select(world.db.localTodos).get(), isEmpty);
      expect(
        await world.db.select(world.db.localTodoCategories).get(),
        isEmpty,
      );
      expect(await world.db.select(world.db.localNoteDrafts).get(), isEmpty);
      expect(world.recordingsDir.existsSync(), isFalse);
      expect(
        !world.audioCacheDir.existsSync() ||
            world.audioCacheDir.listSync().isEmpty,
        isTrue,
      );

      final ingest = await world.postIngest(token: token!);
      expect(ingest, 401);
      final devices = await world.getJson(
        '/api/devices',
        cookies: savedCookies,
      );
      final rows = devices as List;
      // DELETE /api/devices/{id} removes the row. A revoked pairing is either
      // gone or still listed with revoked=true. Neither is an active device.
      expect(
        rows.where((device) => device is Map && device['revoked'] != true),
        isEmpty,
      );
    },
    skip: skip,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}

var _inRealAsync = false;

class LiveHttp extends HttpOverrides {}

void allowLiveHttp() {
  HttpOverrides.global = LiveHttp();
}

/// Runs [fn] on the real event loop. Widget tests freeze timers and sockets
/// until this yields; nesting is just a direct call.
Future<T> io<T>(Future<T> Function() fn) async {
  if (_inRealAsync) return fn();
  _inRealAsync = true;
  try {
    Object? error;
    StackTrace? stack;
    final value = await TestWidgetsFlutterBinding.instance.runAsync(() async {
      try {
        return await fn();
      } catch (caught, trace) {
        error = caught;
        stack = trace;
        return null;
      }
    });
    if (error != null) {
      Error.throwWithStackTrace(error!, stack!);
    }
    return value as T;
  } finally {
    _inRealAsync = false;
  }
}

Future<void> _requireOrigin(String origin) async {
  HttpOverrides.global = LiveHttp();
  if (origin.isEmpty) {
    fail(
      'Unreachable origin (PS_E2E_ORIGIN is empty). '
      'Set --dart-define=PS_E2E_ORIGIN=http://127.0.0.1:<port> or run scripts/run-flutter-e2e.sh',
    );
  }
  try {
    final response = await io(
      () => Dio(
        BaseOptions(
          connectTimeout: const Duration(seconds: 5),
          receiveTimeout: const Duration(seconds: 5),
          validateStatus: (_) => true,
        ),
      ).get('$origin/health'),
    );
    if (response.statusCode != 200) {
      fail('Unreachable origin $origin (HTTP ${response.statusCode})');
    }
  } catch (error) {
    fail('Unreachable origin $origin ($error)');
  }
}

Finder _noteCard() => find.byWidgetPredicate((widget) {
  final key = widget.key;
  return key is ValueKey<String> &&
      RegExp(r'^library\.note\.\d+$').hasMatch(key.value);
});

bool _isTodoCheck(Widget widget) {
  final key = widget.key;
  return key is ValueKey<String> && key.value.startsWith('todos.check.');
}

/// One scenario's phone: its own database, cookies, token, and temp audio.
class E2eWorld {
  E2eWorld._({
    required this.origin,
    required this.db,
    required this.credentials,
    required this.cookies,
    required this.recordingsDir,
    required this.audioCacheDir,
    required this.container,
    required this.drop,
  });

  final String origin;
  final PsDatabase db;
  final InMemoryCredentialStore credentials;
  final CookieJar cookies;
  final Directory recordingsDir;
  final Directory audioCacheDir;
  final ProviderContainer container;
  final IngestDrop drop;

  static Future<E2eWorld> open({
    required String origin,
    int totalBytes = 3200,
  }) {
    return io(() async {
      HttpOverrides.global = LiveHttp();
      final db = PsDatabase.memory();
      final credentials = InMemoryCredentialStore();
      final cookies = CookieJar();
      final recordingsDir = await Directory.systemTemp.createTemp(
        'ps-e2e-rec-',
      );
      final audioCacheDir = await Directory.systemTemp.createTemp(
        'ps-e2e-cache-',
      );
      final drop = IngestDrop();
      final container = ProviderContainer(
        overrides: [
          credentialStoreProvider.overrideWithValue(credentials),
          clientFactoryProvider.overrideWithValue((server) async {
            final client = await PsApiClient.create(
              origin: server,
              credentials: credentials,
              cookies: cookies,
            );
            client.dio.interceptors.add(drop.interceptor);
            return client;
          }),
          deviceNamerProvider.overrideWithValue(() async => 'E2E phone'),
          databaseProvider.overrideWithValue(db),
          recordingsDirProvider.overrideWith((ref) async => recordingsDir.path),
          audioCacheDirProvider.overrideWith((ref) async => audioCacheDir),
          installIdProvider.overrideWith((ref) async => 'e2e-phone'),
          recorderFactoryProvider.overrideWithValue(
            () => SyntheticRecorder(totalBytes: totalBytes),
          ),
          appSettingsProvider.overrideWith((ref) {
            final controller = AppSettingsController(
              store: InMemorySettingsStore(simple: false),
            );
            unawaited(controller.setSimpleRecordingControls(false));
            return controller;
          }),
        ],
      );
      return E2eWorld._(
        origin: origin,
        db: db,
        credentials: credentials,
        cookies: cookies,
        recordingsDir: recordingsDir,
        audioCacheDir: audioCacheDir,
        container: container,
        drop: drop,
      );
    });
  }

  Future<void> show(WidgetTester tester) async {
    HttpOverrides.global = LiveHttp();
    await tester.binding.setSurfaceSize(const Size(900, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const PocketScribeApp(),
      ),
    );
    await tester.pump();
    await settle(tester);
  }

  Future<void> signIn(WidgetTester tester, {required String scenario}) async {
    HttpOverrides.global = LiveHttp();
    final clock = await tester.runAsync(
      () async => DateTime.now().microsecondsSinceEpoch,
    );
    final email = 'e2e-$scenario-${clock ?? _accounts}@example.test';
    _accounts += 1;
    await tester.enterText(find.byKey(const Key('signin.server')), origin);
    await tester.enterText(find.byKey(const Key('signin.email')), email);
    await tester.enterText(
      find.byKey(const Key('signin.password')),
      _signInPhrase,
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('signin.toggleMode')));
    await tester.pump();
    await tester.ensureVisible(find.text('Create account'));
    await tester.tap(find.text('Create account'));
    await tester.pump();
    await until(tester, () async {
      final formError = find.byKey(const Key('signin.formError'));
      if (formError.evaluate().isNotEmpty) {
        fail(tester.widget<Text>(formError).data ?? 'sign-in failed');
      }
      final serverError = find.byKey(const Key('signin.serverError'));
      if (serverError.evaluate().isNotEmpty) {
        fail(tester.widget<Text>(serverError).data ?? 'server unreachable');
      }
      return find.byKey(const Key('shell.record')).evaluate().isNotEmpty;
    });
    expect(find.byKey(const Key('shell.record')), findsOneWidget);
  }

  Future<void> tapRecord(WidgetTester tester) async {
    final button = find.byType(RecordButton);
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pump();
    await settle(tester);
  }

  Future<void> holdRecord(WidgetTester tester) async {
    final button = find.byType(RecordButton);
    await tester.ensureVisible(button);
    final gesture = await tester.startGesture(tester.getCenter(button));
    await tester.pump(const Duration(milliseconds: 1200));
    await gesture.up();
    await tester.pump();
    await settle(tester);
  }

  Future<Map<String, dynamic>> waitForNote(
    WidgetTester tester, {
    required String mode,
  }) async {
    Map<String, dynamic>? found;
    await until(tester, () async {
      await container.read(syncServiceProvider(origin))?.kick();
      await container.read(libraryControllerProvider(origin))?.refresh();
      final listed = await getJson('/api/notes');
      if (listed is! List) return false;
      for (final item in listed) {
        if (item is! Map || item['mode'] != mode) continue;
        final detail = await getJson('/api/notes/${item['id']}');
        if (detail is Map &&
            (detail['raw_transcript'] as String?)?.isNotEmpty == true) {
          found = detail.cast<String, dynamic>();
          return true;
        }
      }
      return false;
    });
    return found!;
  }

  Future<void> backToLibrary(WidgetTester tester) async {
    final back = find.byKey(const Key('processing.back'));
    if (back.evaluate().isNotEmpty) {
      await tester.ensureVisible(back);
      await tester.tap(back);
      await tester.pump();
      await settle(tester);
    }
    await container.read(libraryControllerProvider(origin))?.refresh();
    await tester.pump();
    await until(tester, () async => _noteCard().evaluate().isNotEmpty);
  }

  List<File> pcmFiles() {
    if (!recordingsDir.existsSync()) return const [];
    return [
      for (final entity in recordingsDir.listSync(followLinks: false))
        if (entity is File && entity.path.endsWith('.pcm')) entity,
    ];
  }

  Future<dynamic> getJson(
    String path, {
    String? deviceToken,
    CookieJar? cookies,
  }) {
    return _send(
      (dio) => dio.get(path),
      deviceToken: deviceToken,
      cookies: cookies,
      decode: (response) => response.data,
    );
  }

  Future<List<int>?> getBytes(String path) {
    return _send(
      (dio) => dio.get<List<int>>(
        path,
        options: Options(responseType: ResponseType.bytes),
      ),
      cookies: cookies,
      decode: (response) => response.statusCode == 200 ? response.data : null,
    );
  }

  Future<int> postIngest({required String token}) {
    return _send(
      (dio) => dio.post(
        '/ingest',
        data: FormData.fromMap({
          'device_id': 'e2e-phone',
          'recording_uid': 'revoked-probe',
          'seq': 0,
          'final': 'false',
          'audio_ext': 'pcm',
          'chunk': MultipartFile.fromBytes([0, 1], filename: 'probe.pcm'),
        }),
      ),
      deviceToken: token,
      decode: (response) => response.statusCode ?? 0,
    );
  }

  Future<T> _send<T>(
    Future<Response<dynamic>> Function(Dio dio) request, {
    required T Function(Response<dynamic> response) decode,
    String? deviceToken,
    CookieJar? cookies,
  }) async {
    HttpOverrides.global = LiveHttp();
    return io(() async {
      final dio = Dio(
        BaseOptions(
          baseUrl: origin,
          connectTimeout: const Duration(seconds: 20),
          receiveTimeout: const Duration(seconds: 30),
          validateStatus: (_) => true,
        ),
      );
      dio.interceptors.add(CookieManager(cookies ?? this.cookies));
      if (deviceToken != null) {
        dio.options.headers['X-Device-Token'] = deviceToken;
      }
      final response = await request(dio);
      return decode(response);
    });
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 400)),
    );
    await tester.pump();
  }

  Future<void> until(
    WidgetTester tester,
    Future<bool> Function() ready, {
    int attempts = 80,
  }) async {
    for (var i = 0; i < attempts; i++) {
      HttpOverrides.global = LiveHttp();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 250)),
      );
      await tester.pump();
      if (await io(ready)) return;
    }
    fail('timed out waiting for the live backend');
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(Duration.zero);
    container.dispose();
    await io(() async {
      await db.close();
      if (recordingsDir.existsSync()) {
        await recordingsDir.delete(recursive: true);
      }
      if (audioCacheDir.existsSync()) {
        await audioCacheDir.delete(recursive: true);
      }
    });
  }
}

/// Records `/ingest` chunks and can fail `seq == 1` once the gate is on.
class IngestDrop {
  bool failSeq1 = false;
  Future<void>? finalAck;
  bool finalAckHeld = false;
  final List<String> seqs = [];
  final List<String> finals = [];
  final List<int> lengths = [];

  bool sent({required String seq, required int length, String? finalFlag}) {
    for (var i = 0; i < seqs.length; i++) {
      if (seqs[i] != seq || lengths[i] != length) continue;
      if (finalFlag != null && finals[i] != finalFlag) continue;
      return true;
    }
    return false;
  }

  Interceptor get interceptor => InterceptorsWrapper(
    onRequest: (options, handler) {
      final path = options.uri.path;
      if (!path.endsWith('/ingest') || options.data is! FormData) {
        handler.next(options);
        return;
      }
      final form = options.data as FormData;
      final seq = _field(form, 'seq');
      if (seq == null) {
        handler.next(options);
        return;
      }
      seqs.add(seq);
      finals.add(_field(form, 'final') ?? '');
      lengths.add(_chunkLength(form));
      if (failSeq1 && seq == '1') {
        handler.reject(
          DioException(
            requestOptions: options,
            type: DioExceptionType.connectionError,
            message: 'e2e dropped seq 1',
          ),
        );
        return;
      }
      handler.next(options);
    },
    onResponse: (response, handler) async {
      final options = response.requestOptions;
      final form = options.data;
      if (options.uri.path == '/ingest' &&
          form is FormData &&
          _field(form, 'final') == 'true' &&
          finalAck != null) {
        finalAckHeld = true;
        await finalAck;
      }
      handler.next(response);
    },
  );

  static String? _field(FormData form, String key) {
    for (final field in form.fields) {
      if (field.key == key) return field.value;
    }
    return null;
  }

  static int _chunkLength(FormData form) {
    for (final file in form.files) {
      if (file.key == 'chunk') return file.value.length;
    }
    return -1;
  }
}
