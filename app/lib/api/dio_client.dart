import 'dart:convert';
import 'dart:io';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:dio_cookie_manager/dio_cookie_manager.dart';

import 'credentials.dart';
import 'failures.dart';
import 'tls_trust.dart';

/// The one HTTP client, built for a given server origin.
///
/// Three things it does that a bare client would not:
///
/// 1. **Maps every transport outcome to a typed failure.** The UI has to be
///    able to say "cannot reach that server" rather than "wrong password" —
///    guessing wrong between those two is the mistake that costs a user an
///    evening.
/// 2. **Attaches the device token to the upload endpoints and nowhere else.**
///    `X-Device-Token` is for `/ingest` and `/device/*`; sending it on a
///    dashboard call would widen where a stolen token is useful for no benefit.
/// 3. **Refuses an unknown certificate** rather than accepting any (see
///    [CertificateGate]).
class PsApiClient {
  /// Private and positional: only [create] builds one, and a named parameter
  /// cannot carry a private field's name.
  PsApiClient._(
    this.origin,
    this._dio,
    this._credentials,
    this._cookies,
    this._certificates,
  );

  /// Build a client for [origin], with a persisted per-origin cookie jar.
  static Future<PsApiClient> create({
    required String origin,
    required CredentialStore credentials,
    required CookieJar cookies,
    CertificateGate? certificates,
  }) async {
    final dio = Dio(
      BaseOptions(
        baseUrl: origin,
        // Generous, because the common case is a small box at home that may be
        // waking a disk or a container.
        connectTimeout: const Duration(seconds: 30),
        receiveTimeout: const Duration(seconds: 60),
        // Non-2xx is handled by the interceptor below, not by Dio throwing on
        // a status we want to read the body of.
        validateStatus: (_) => true,
        headers: const {'Accept': 'application/json'},
      ),
    );

    if (certificates != null) {
      await certificates.prime(origin);
      dio.httpClientAdapter = IOHttpClientAdapter(
        createHttpClient: () {
          final client = HttpClient();
          // NEVER `=> true`. Only a fingerprint already pinned to this exact
          // origin passes, and only for this origin.
          client.badCertificateCallback = (cert, host, port) =>
              certificates.allows(origin, cert);
          return client;
        },
      );
    }

    final client = PsApiClient._(
      origin,
      dio,
      credentials,
      cookies,
      certificates,
    );
    dio.interceptors.add(CookieManager(cookies));
    dio.interceptors.add(client._deviceTokenInterceptor());
    return client;
  }

  /// Paths that carry `X-Device-Token`, and no others.
  static bool wantsDeviceToken(String path) {
    final p = Uri.parse(path).path;
    return p == '/ingest' || p.startsWith('/device/');
  }

  final String origin;
  final Dio _dio;
  final CredentialStore _credentials;
  final CookieJar? _cookies;
  final CertificateGate? _certificates;

  Dio get dio => _dio;

  /// Called when an upload finds no token. Lets the upload re-register the
  /// device transparently rather than failing (MA-03).
  Future<String?> Function()? onMissingDeviceToken;

  Interceptor _deviceTokenInterceptor() {
    return InterceptorsWrapper(
      onRequest: (options, handler) async {
        if (wantsDeviceToken(options.path)) {
          var token = await _credentials.deviceToken(origin);
          token ??= await onMissingDeviceToken?.call();
          if (token != null) {
            options.headers['X-Device-Token'] = token;
          }
        }
        handler.next(options);
      },
    );
  }

  /// Send a request and get back either a decoded body or an [ApiFailure].
  ///
  /// Everything goes through here so there is one place that decides what a
  /// failure means, and one place that guarantees a raw exception never reaches
  /// a screen.
  Future<T> send<T>(
    Future<Response<dynamic>> Function(Dio dio) request, {
    required T Function(dynamic body) decode,
  }) async {
    final Response<dynamic> response;
    try {
      response = await request(_dio);
    } on DioException catch (e) {
      throw await failureForOn(e);
    }
    final status = response.statusCode ?? 0;
    if (status >= 200 && status < 300) {
      return decode(response.data);
    }
    if (status == 401 || status == 403) {
      throw UnauthorizedFailure(
        _detail(response.data) ?? 'Wrong email or password.',
      );
    }
    final detail = _detail(response.data);
    throw ServerFailure.withStatus(
      status,
      detail ?? 'The server had a problem handling that.',
    );
  }

  /// As [failureFor], but able to name the certificate that was refused.
  ///
  /// The generic version cannot: it is static, and the fingerprint lives on the
  /// [CertificateGate] that saw the handshake. Without this the app refuses an
  /// unknown certificate correctly and then has nothing to show the user, which
  /// makes trust-on-first-use unreachable rather than merely strict.
  Future<ApiFailure> failureForOn(DioException e) async {
    final generic = failureFor(e);
    if (!_isCertificateFailure(e)) return generic;
    final certificate = await _certificates?.failureFor(origin);
    return certificate ?? generic;
  }

  static bool _isCertificateFailure(DioException e) =>
      e.type == DioExceptionType.badCertificate ||
      e.error is HandshakeException ||
      e.error is CertificateException;

  /// Turn a transport-level exception into something a person can act on.
  static ApiFailure failureFor(DioException e) {
    final status = e.response?.statusCode;
    if (status == 401 || status == 403) {
      return UnauthorizedFailure(
        _detail(e.response?.data) ?? 'Wrong email or password.',
      );
    }
    if (status == 409) {
      final current = _current(e.response?.data);
      if (current != null) {
        return ConflictFailure(
          current,
          _detail(e.response?.data) ??
              'This note was updated on another device.',
        );
      }
    }
    if (status != null && status >= 400) {
      return ServerFailure.withStatus(
        status,
        _detail(e.response?.data) ?? 'The server had a problem handling that.',
      );
    }

    switch (e.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.connectionError:
        // No answer at all: the address, the network, or the server being down.
        // Explicitly NOT a credentials problem, which is the whole reason these
        // are separate types.
        return const UnreachableFailure();
      case DioExceptionType.badCertificate:
        // The origin and fingerprint are filled in by whoever has the
        // certificate in hand; this is the fallback when it is not available.
        return const ServerFailure(
          'That server\'s security certificate was refused.',
        );
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.transformTimeout:
      case DioExceptionType.cancel:
        return const NetworkFailure();
      case DioExceptionType.badResponse:
      case DioExceptionType.unknown:
        final inner = e.error;
        if (inner is SocketException || inner is HttpException) {
          return const UnreachableFailure();
        }
        if (inner is HandshakeException) {
          return const ServerFailure(
            'That server\'s security certificate was refused.',
          );
        }
        return const NetworkFailure();
    }
  }

  /// The note the other device saved, when a 409 carried one.
  static Map<String, dynamic>? _current(dynamic body) {
    final map = _map(body);
    final current = map?['current'];
    if (current is Map) return Map<String, dynamic>.from(current);
    return null;
  }

  static Map? _map(dynamic body) {
    if (body is Map) return body;
    if (body is List<int>) {
      if (body.isEmpty || body.length > 8192) return null;
      try {
        final decoded = jsonDecode(utf8.decode(body));
        return decoded is Map ? decoded : null;
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  /// The backend puts user-facing text in `detail`; it is written for people,
  /// so it is shown rather than replaced.
  static String? _detail(dynamic body) {
    if (body is Map && body['detail'] is String) {
      final detail = body['detail'] as String;
      return detail.isEmpty ? null : detail;
    }
    // A request made with `ResponseType.bytes` — audio downloads — gets its
    // error body as raw bytes rather than a decoded map, and the server's own
    // words were being thrown away with it: a 404 "no audio" came out as "the
    // server had a problem handling that", and a revoked device token as
    // "wrong email or password" under a play button.
    if (body is List<int>) {
      if (body.isEmpty || body.length > 8192) return null;
      try {
        return _detail(jsonDecode(utf8.decode(body)));
      } catch (_) {
        // Not JSON. Audio, most likely, or an HTML error page from something
        // in front of the server; neither is a sentence worth showing.
        return null;
      }
    }
    return null;
  }

  /// End the session for this origin. Changing servers must not carry a cookie
  /// across (MA-ADR-09).
  Future<void> clearSession() async {
    await _cookies?.deleteAll();
  }

  void close() => _dio.close(force: true);
}
