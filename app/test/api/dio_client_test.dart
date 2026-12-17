import 'dart:convert';

import 'dart:io';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';
import 'package:pocketscribe/api/credentials.dart';
import 'package:pocketscribe/api/dio_client.dart';
import 'package:pocketscribe/api/failures.dart';

const originA = 'http://192.168.1.50:8000';
const originB = 'https://scribe.example.com';

/// A client wired to a mock adapter. Nothing in this file touches the network.
Future<(PsApiClient, DioAdapter, InMemoryCredentialStore, CookieJar)> _client({
  String origin = originA,
  Map<String, String>? tokens,
}) async {
  final credentials = InMemoryCredentialStore(tokens: tokens);
  final cookies = CookieJar();
  final client = await PsApiClient.create(
    origin: origin,
    credentials: credentials,
    cookies: cookies,
  );
  final adapter = DioAdapter(
    dio: client.dio,
    matcher: const UrlRequestMatcher(),
  );
  return (client, adapter, credentials, cookies);
}

void main() {
  group('failure mapping', () {
    test('maps 401 to UnauthorizedFailure', () async {
      final (client, adapter, _, _) = await _client();
      adapter.onPost(
        '/api/login',
        (server) => server.reply(401, {'detail': 'wrong email or password'}),
        data: Matchers.any,
      );
      expect(
        () => client.send(
          (dio) => dio.post('/api/login', data: const {}),
          decode: (b) => b,
        ),
        throwsA(isA<UnauthorizedFailure>()),
      );
    });

    test(
      'an error body that arrives as bytes still says what went wrong',
      () async {
        // Audio downloads are made with `ResponseType.bytes`, so the server's
        // own words came back as a byte list and were thrown away: a 404 "no
        // audio" surfaced as "the server had a problem handling that", and a
        // revoked device token as "wrong email or password" — under a play
        // button, where neither means anything.
        final (client, adapter, _, _) = await _client();
        adapter.onGet(
          '/device/recordings/uid-1/audio',
          (server) => server.reply(
            404,
            utf8.encode(jsonEncode({'detail': 'no audio'})),
          ),
        );

        await expectLater(
          () => client.send(
            (dio) => dio.get<List<int>>(
              '/device/recordings/uid-1/audio',
              options: Options(responseType: ResponseType.bytes),
            ),
            decode: (b) => b,
          ),
          throwsA(
            isA<ServerFailure>().having(
              (f) => f.message,
              'message',
              'no audio',
            ),
          ),
        );
      },
    );

    test('bytes that are not JSON do not become a message', () async {
      // Audio itself, or an HTML error page from something in front of the
      // server. Neither is a sentence worth showing anybody.
      final (client, adapter, _, _) = await _client();
      adapter.onGet(
        '/device/recordings/uid-2/audio',
        (server) => server.reply(500, utf8.encode('<html>oops</html>')),
      );

      await expectLater(
        () => client.send(
          (dio) => dio.get<List<int>>(
            '/device/recordings/uid-2/audio',
            options: Options(responseType: ResponseType.bytes),
          ),
          decode: (b) => b,
        ),
        throwsA(
          isA<ServerFailure>().having(
            (f) => f.message,
            'message',
            'The server had a problem handling that.',
          ),
        ),
      );
    });

    test('maps timeout to NetworkFailure', () {
      final failure = PsApiClient.failureFor(
        DioException(
          requestOptions: RequestOptions(path: '/api/session'),
          type: DioExceptionType.receiveTimeout,
        ),
      );
      expect(failure, isA<NetworkFailure>());
    });

    test('surfaces the backend detail string', () async {
      // The backend writes `detail` for people. Replacing it with our own text
      // throws away the only explanation the user is going to get.
      final (client, adapter, _, _) = await _client();
      adapter.onPost(
        '/api/register',
        (server) => server.reply(403, {
          'detail': 'registration is closed on this server',
        }),
        data: Matchers.any,
      );
      await expectLater(
        () => client.send(
          (dio) => dio.post('/api/register', data: const {}),
          decode: (b) => b,
        ),
        throwsA(
          isA<ApiFailure>().having(
            (e) => e.message,
            'message',
            'registration is closed on this server',
          ),
        ),
      );
    });

    test('an unreachable server is not reported as bad credentials', () {
      // The single most important distinction in this file. Guessing wrong
      // between these two costs somebody an evening of retyping a password
      // that was right the whole time.
      for (final type in [
        DioExceptionType.connectionError,
        DioExceptionType.connectionTimeout,
      ]) {
        final failure = PsApiClient.failureFor(
          DioException(
            requestOptions: RequestOptions(path: '/api/login'),
            type: type,
          ),
        );
        expect(failure, isA<UnreachableFailure>(), reason: '$type');
        expect(failure, isNot(isA<UnauthorizedFailure>()), reason: '$type');
      }

      final socketFailure = PsApiClient.failureFor(
        DioException(
          requestOptions: RequestOptions(path: '/api/login'),
          type: DioExceptionType.unknown,
          error: const SocketException('no route to host'),
        ),
      );
      expect(socketFailure, isA<UnreachableFailure>());
    });

    test('a 5xx is a server problem, not a credentials problem', () async {
      final (client, adapter, _, _) = await _client();
      adapter.onGet('/api/notes', (server) => server.reply(500, {}));
      await expectLater(
        () => client.send((dio) => dio.get('/api/notes'), decode: (b) => b),
        throwsA(isA<ServerFailure>()),
      );
    });

    test('no failure message leaks internal detail', () async {
      final failures = <ApiFailure>[
        const UnreachableFailure(),
        const NetworkFailure(),
        const UnauthorizedFailure(),
        const ServerFailure(),
      ];
      for (final f in failures) {
        expect(f.message, isNotEmpty);
        expect(f.message, isNot(contains('DioException')));
        expect(f.message, isNot(contains('#0')));
      }
    });
  });

  group('the device token goes to the upload endpoints and nowhere else', () {
    test('attaches X-Device-Token to /ingest only', () async {
      final (client, adapter, _, _) = await _client(
        tokens: {originA: 'ps_secret_token'},
      );
      String? seen;
      adapter.onPost(
        '/ingest',
        (server) => server.reply(200, {'ok': true}),
        data: Matchers.any,
      );
      client.dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            seen = options.headers['X-Device-Token'] as String?;
            handler.next(options);
          },
        ),
      );
      await client.send(
        (dio) => dio.post('/ingest', data: const {}),
        decode: (b) => b,
      );
      expect(seen, 'ps_secret_token');
    });

    test('does not attach X-Device-Token to /api/notes', () async {
      // Sending it on a dashboard call would widen where a stolen token is
      // useful, for no benefit at all.
      final (client, adapter, _, _) = await _client(
        tokens: {originA: 'ps_secret_token'},
      );
      String? seen = 'unset';
      adapter.onGet('/api/notes', (server) => server.reply(200, const []));
      client.dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            seen = options.headers['X-Device-Token'] as String?;
            handler.next(options);
          },
        ),
      );
      await client.send((dio) => dio.get('/api/notes'), decode: (b) => b);
      expect(seen, isNull);
    });

    test('the device paths are exactly /ingest and /device/*', () async {
      expect(PsApiClient.wantsDeviceToken('/ingest'), isTrue);
      expect(PsApiClient.wantsDeviceToken('/device/uploads/abc'), isTrue);
      expect(PsApiClient.wantsDeviceToken('/device/state'), isTrue);
      expect(PsApiClient.wantsDeviceToken('/api/notes'), isFalse);
      expect(PsApiClient.wantsDeviceToken('/api/devices'), isFalse);
      expect(PsApiClient.wantsDeviceToken('/health'), isFalse);
      // Not a prefix match on the string: `/api/devices` starts with neither,
      // and something like `/ingested` is not the upload endpoint.
      expect(PsApiClient.wantsDeviceToken('/ingested'), isFalse);
    });

    test(
      'a missing token triggers re-registration rather than a failed upload',
      () async {
        // The user has already made the recording. Failing the upload because a
        // token was revoked would be the app losing their audio over
        // bookkeeping.
        final (client, adapter, _, _) = await _client();
        var registered = 0;
        client.onMissingDeviceToken = () async {
          registered++;
          return 'freshly_minted';
        };
        String? seen;
        adapter.onPost(
          '/ingest',
          (server) => server.reply(200, {'ok': true}),
          data: Matchers.any,
        );
        client.dio.interceptors.add(
          InterceptorsWrapper(
            onRequest: (options, handler) {
              seen = options.headers['X-Device-Token'] as String?;
              handler.next(options);
            },
          ),
        );
        await client.send(
          (dio) => dio.post('/ingest', data: const {}),
          decode: (b) => b,
        );
        expect(registered, 1);
        expect(seen, 'freshly_minted');
      },
    );
  });

  group('origins are isolated from each other', () {
    test('switching origin clears the previous session cookie', () async {
      final (client, _, _, cookies) = await _client();
      await cookies.saveFromResponse(Uri.parse(originA), [
        Cookie('ps_session', 'signed-in-on-A'),
      ]);
      expect(await cookies.loadForRequest(Uri.parse(originA)), isNotEmpty);

      await client.clearSession();
      expect(await cookies.loadForRequest(Uri.parse(originA)), isEmpty);
    });

    test('a token stored for one origin is never sent to another', () async {
      // Not merely a failed request: it would hand a working credential for
      // the user's home server to an unrelated host.
      final tokens = {originA: 'token_for_A'};
      final (clientB, adapterB, _, _) = await _client(
        origin: originB,
        tokens: tokens,
      );
      String? seen = 'unset';
      adapterB.onPost(
        '/ingest',
        (server) => server.reply(200, {'ok': true}),
        data: Matchers.any,
      );
      clientB.dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            seen = options.headers['X-Device-Token'] as String?;
            handler.next(options);
          },
        ),
      );
      await clientB.send(
        (dio) => dio.post('/ingest', data: const {}),
        decode: (b) => b,
      );
      expect(
        seen,
        isNull,
        reason: 'origin B must not receive origin A\'s token',
      );
    });
  });
}
