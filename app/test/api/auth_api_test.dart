import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';
import 'package:pocketscribe/api/auth_api.dart';
import 'package:pocketscribe/api/credentials.dart';
import 'package:pocketscribe/api/dio_client.dart';
import 'package:pocketscribe/api/failures.dart';

Future<(AuthApi, List<RequestOptions>)> _client({
  required int status,
  required Map<String, Object?> body,
}) async {
  const origin = 'http://192.168.1.50:8000';
  final client = await PsApiClient.create(
    origin: origin,
    credentials: InMemoryCredentialStore(),
    cookies: CookieJar(),
  );
  final requests = <RequestOptions>[];
  client.dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) {
        requests.add(options);
        handler.next(options);
      },
    ),
  );
  final adapter = DioAdapter(
    dio: client.dio,
    matcher: const UrlRequestMatcher(),
  );
  adapter.onPost(
    '/api/account/password',
    (server) => server.reply(status, body),
    data: Matchers.any,
  );
  return (AuthApi(client), requests);
}

void main() {
  test('BL-017-T06 AuthApi.changePassword posts the two passwords and surfaces 403 and 400', () async {
    final (api, requests) = await _client(status: 200, body: {'ok': true});
    await api.changePassword(
      currentPassword: 'old-password',
      newPassword: 'longenough1',
    );
    expect(requests.single.method, 'POST');
    expect(requests.single.path, '/api/account/password');
    expect(requests.single.data, {
      'current_password': 'old-password',
      'new_password': 'longenough1',
    });

    final (wrong, _) = await _client(
      status: 403,
      body: {'detail': 'current password is wrong'},
    );
    await expectLater(
      wrong.changePassword(
        currentPassword: 'wrong',
        newPassword: 'longenough1',
      ),
      throwsA(
        isA<UnauthorizedFailure>().having(
          (error) => error.message,
          'message',
          'current password is wrong',
        ),
      ),
    );

    final (weak, _) = await _client(
      status: 400,
      body: {'detail': 'password must be at least 10 characters'},
    );
    await expectLater(
      weak.changePassword(
        currentPassword: 'old-password',
        newPassword: 'short',
      ),
      throwsA(
        isA<ServerFailure>().having(
          (error) => error.message,
          'message',
          'password must be at least 10 characters',
        ),
      ),
    );
  });
}
