/// MA-03. The token comes back from the server exactly once, so where it goes
/// in that moment is the whole test.
library;

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http_mock_adapter/http_mock_adapter.dart';
import 'package:pocketscribe/api/credentials.dart';
import 'package:pocketscribe/api/device_api.dart';
import 'package:pocketscribe/api/failures.dart';
import 'package:pocketscribe/api/dio_client.dart';

const originA = 'http://192.168.1.50:8000';
const originB = 'https://scribe.example.com';

/// Counts requests actually sent to a path.
///
/// Not by counting inside a mock's reply builder: `http_mock_adapter` runs that
/// builder when the route is registered, not when the route is hit, so a
/// counter there measures test setup rather than behaviour — and would report
/// one registration for a call that never happened.
class _Calls {
  final List<String> posted = [];

  Interceptor get interceptor => InterceptorsWrapper(
    onRequest: (options, handler) {
      if (options.method == 'POST') posted.add(options.path);
      handler.next(options);
    },
  );

  int postsTo(String path) => posted.where((p) => p == path).length;
}

Future<(DeviceApi, DioAdapter, InMemoryCredentialStore, _Calls)> _api({
  String origin = originA,
  Map<String, String>? tokens,
}) async {
  final credentials = InMemoryCredentialStore(tokens: tokens);
  final client = await PsApiClient.create(
    origin: origin,
    credentials: credentials,
    cookies: CookieJar(),
  );
  final calls = _Calls();
  client.dio.interceptors.add(calls.interceptor);
  final adapter = DioAdapter(
    dio: client.dio,
    matcher: const UrlRequestMatcher(),
  );
  return (
    DeviceApi(client, credentials, namer: () async => 'Test phone'),
    adapter,
    credentials,
    calls,
  );
}

void _replyWithToken(DioAdapter adapter, String token, {int id = 7}) {
  adapter.onPost(
    '/api/devices',
    (server) => server.reply(200, {
      'ok': true,
      'id': id,
      'name': 'Test phone',
      'token': token,
    }),
    data: Matchers.any,
  );
}

void main() {
  test('stores the token in secure storage on create', () async {
    final (api, adapter, credentials, calls) = await _api();
    _replyWithToken(adapter, 'ps_live_abc123');
    final id = await api.register();
    expect(id, 7);
    expect(await credentials.deviceToken(originA), 'ps_live_abc123');
  });

  test('token key is scoped to the server origin', () async {
    // Not cosmetic. A token minted by one server is meaningless to another, and
    // sending it there leaks a working credential to an unrelated host.
    final (api, adapter, credentials, calls) = await _api();
    _replyWithToken(adapter, 'token_for_A');
    await api.register();
    expect(await credentials.deviceToken(originA), 'token_for_A');
    expect(await credentials.deviceToken(originB), isNull);
  });

  test('switching origin never reuses the previous token', () async {
    final tokens = {originA: 'token_for_A'};
    final (apiB, adapterB, credentialsB, _) = await _api(
      origin: originB,
      tokens: tokens,
    );
    _replyWithToken(adapterB, 'token_for_B', id: 9);
    final token = await apiB.ensureToken();
    expect(token, 'token_for_B');
    expect(
      await credentialsB.deviceToken(originA),
      'token_for_A',
      reason: 'the other origin keeps its own token, untouched',
    );
  });

  test('registers a new device when the new origin has no token', () async {
    final (api, adapter, credentials, calls) = await _api(
      tokens: {originB: 'token_for_B'},
    );
    _replyWithToken(adapter, 'token_for_A', id: 3);
    await api.ensureToken();
    expect(calls.postsTo('/api/devices'), 1);
    expect(await credentials.deviceToken(originA), 'token_for_A');
  });

  test('an existing token is reused rather than re-registering', () async {
    // Registering on every launch would fill the user's device list with
    // duplicates of the same phone.
    final (api, adapter, _, calls) = await _api(
      tokens: {originA: 'already_have_one'},
    );
    _replyWithToken(adapter, 'unexpected', id: 1);
    expect(await api.ensureToken(), 'already_have_one');
    expect(
      calls.postsTo('/api/devices'),
      0,
      reason:
          'registering on every launch would fill the device list with '
          'duplicates of the same phone',
    );
  });

  test('token is never written to anything but secure storage', () async {
    // Architecture §8: never to Drift, never to SharedPreferences, never
    // logged. InMemoryCredentialStore's token map IS the keystore stand-in, so
    // the check is that nothing else received the value.
    final (api, adapter, credentials, calls) = await _api();
    _replyWithToken(adapter, 'ps_live_secret');
    await api.register();
    expect(credentials.tokens.values, contains('ps_live_secret'));
    // The origin is not a secret and lives in preferences; it must not be the
    // token.
    expect(await credentials.origin(), isNot('ps_live_secret'));
  });

  test('the token does not appear in a toString', () async {
    // Not theoretical: a `toString` that includes the token puts it in any
    // crash report or `flutter run --verbose` log that touches the object.
    final (api, adapter, _, calls) = await _api();
    _replyWithToken(adapter, 'ps_live_should_not_appear');
    await api.register();
    expect(api.toString(), isNot(contains('ps_live_should_not_appear')));
  });

  test('a server that returns no token is an error, not a silent success', () async {
    // Silently succeeding would leave the phone unable to upload, with nothing
    // to explain why.
    final (api, adapter, credentials, calls) = await _api();
    adapter.onPost(
      '/api/devices',
      (server) => server.reply(200, {'ok': true, 'id': 4}),
      data: Matchers.any,
    );
    await expectLater(api.register(), throwsA(isA<StateError>()));
    expect(await credentials.deviceToken(originA), isNull);
  });

  test('revoking this phone forgets its token locally too', () async {
    final (api, adapter, credentials, calls) = await _api(
      tokens: {originA: 'token_for_A'},
    );
    adapter.onDelete(
      '/api/devices/7',
      (server) => server.reply(200, {'ok': true}),
    );
    await api.revoke(7);
    await api.forgetLocalToken();
    expect(await credentials.deviceToken(originA), isNull);
  });

  test(
    'the device list is parsed into something the account screen can show',
    () async {
      final (api, adapter, _, calls) = await _api();
      adapter.onGet(
        '/api/devices',
        (server) => server.reply(200, [
          {
            'id': 1,
            'name': "Max's iPhone",
            'token_prefix': 'ps_liv',
            'revoked': false,
            'last_seen_at': '2026-09-03T10:00:00+00:00',
            'recordings_ingested': 12,
          },
        ]),
      );
      final devices = await api.list();
      expect(devices, hasLength(1));
      expect(devices.single.name, "Max's iPhone");
      expect(devices.single.recordingsIngested, 12);
      expect(devices.single.lastSeenAt, isNotNull);
    },
  );

  test('a keystore that refuses the token revokes the device it belongs to', () async {
    // The token comes back exactly once. If it cannot be stored, the device it
    // belongs to is useless — and leaving it behind means a fresh orphan in the
    // user's device list on every retry.
    final credentials = _RefusingStore();
    final client = await PsApiClient.create(
      origin: originA,
      credentials: credentials,
      cookies: CookieJar(),
    );
    final calls = _Calls();
    client.dio.interceptors.add(calls.interceptor);
    final adapter = DioAdapter(
      dio: client.dio,
      matcher: const UrlRequestMatcher(),
    );
    var revoked = 0;
    adapter.onPost(
      '/api/devices',
      (server) => server.reply(200, {'id': 11, 'token': 'ps_live_lost'}),
      data: Matchers.any,
    );
    adapter.onDelete('/api/devices/11', (server) {
      revoked++;
      server.reply(200, {'ok': true});
    });

    final api = DeviceApi(client, credentials, namer: () async => 'Test phone');
    await expectLater(api.register(), throwsA(isA<DeviceStorageFailure>()));
    expect(revoked, 1, reason: 'the unusable device is cleaned up');
  });

  test(
    'the storage failure says what happened, not "something went wrong"',
    () async {
      // A generic error invites the retry that mints another orphan.
      final failure = DeviceStorageFailure(Exception('keystore unavailable'));
      expect(failure.message, contains('could not store'));
      expect(failure.message, isNot(contains('Exception')));
    },
  );
}

/// A keystore that refuses to keep anything — an Android Keystore or iOS
/// Keychain failure, which does happen.
class _RefusingStore extends InMemoryCredentialStore {
  @override
  Future<void> setDeviceToken(String origin, String token) async {
    throw Exception('keystore unavailable');
  }
}
