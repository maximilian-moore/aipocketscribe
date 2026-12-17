import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';
import 'package:pocketscribe/api/server_probe.dart';

const origin = 'http://192.168.1.50:8000';

(Dio, DioAdapter) _dio() {
  final dio = Dio(BaseOptions(validateStatus: (_) => true));
  return (dio, DioAdapter(dio: dio, matcher: const UrlRequestMatcher()));
}

void main() {
  test('reports reachable on 200 from /health', () async {
    final (dio, adapter) = _dio();
    adapter.onGet(
      '$origin/health',
      (server) => server.reply(200, {
        'ok': true,
        'transcribe_engine': 'local',
        'llm_engine': 'local',
      }),
    );
    final result = await probe(origin, dio: dio);
    expect(result.status, ProbeStatus.reachable);
    expect(result.isReachable, isTrue);
  });

  test('reports unreachable on timeout', () async {
    final (dio, adapter) = _dio();
    adapter.onGet(
      '$origin/health',
      (server) => server.throws(
        0,
        DioException(
          requestOptions: RequestOptions(path: '/health'),
          type: DioExceptionType.connectionTimeout,
        ),
      ),
    );
    final result = await probe(origin, dio: dio);
    expect(result.status, ProbeStatus.unreachable);
    expect(result.detail, isNotEmpty);
  });

  test('something that is not PocketScribe is said to be that', () async {
    // A router's admin page happily returns 200 for any path. Reporting it as
    // "server found" and then failing at sign-in is the confusing outcome.
    final (dio, adapter) = _dio();
    adapter.onGet('$origin/health', (server) => server.reply(200, '<html>'));
    final result = await probe(origin, dio: dio);
    expect(result.status, ProbeStatus.notPocketScribe);
    expect(result.isReachable, isFalse);
  });

  test('a non-2xx answer is not "reachable"', () async {
    final (dio, adapter) = _dio();
    adapter.onGet('$origin/health', (server) => server.reply(404, {}));
    final result = await probe(origin, dio: dio);
    expect(result.status, ProbeStatus.notPocketScribe);
  });

  test('probe failure never blocks typing', () async {
    // A probe is advice about which error to show, not a gate. It must resolve
    // rather than throw, whatever comes back — the user has to be able to keep
    // typing and to press Sign in on a flaky network.
    final (dio, adapter) = _dio();
    adapter.onGet(
      '$origin/health',
      (server) => server.throws(
        0,
        DioException(
          requestOptions: RequestOptions(path: '/health'),
          type: DioExceptionType.unknown,
          error: StateError('something entirely unexpected'),
        ),
      ),
    );
    final result = await probe(origin, dio: dio);
    expect(result.status, isNot(ProbeStatus.reachable));
    expect(result.detail, isNotEmpty);
  });

  test('an untrusted certificate is reported as such, not as unreachable', () async {
    // Different problem, different fix: the server is there and the user needs
    // to look at a fingerprint, not check the address.
    final (dio, adapter) = _dio();
    adapter.onGet(
      '$origin/health',
      (server) => server.throws(
        0,
        DioException(
          requestOptions: RequestOptions(path: '/health'),
          type: DioExceptionType.badCertificate,
        ),
      ),
    );
    final result = await probe(origin, dio: dio);
    expect(result.status, ProbeStatus.untrustedCertificate);
  });
}
