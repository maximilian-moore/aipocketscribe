import 'dart:io';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';

import 'dio_client.dart';
import 'failures.dart';
import 'tls_trust.dart';

/// Whether a server is there, checked before any credentials are sent.
///
/// This exists to separate the two failures users constantly confuse:
/// *"can't reach that server"* is a different message from *"wrong email or
/// password"*, and guessing wrongly between them costs somebody an evening of
/// retyping a password that was right the whole time. `GET /health` already
/// exists on the backend and reports configuration rather than data, so it is
/// exactly the right thing to ask.
enum ProbeStatus {
  /// Not asked yet, or the field is empty.
  idle,

  /// Asking. The field stays editable — see below.
  checking,

  /// Answered, and it is a PocketScribe server.
  reachable,

  /// Answered, but not with something that looks like this backend. Usually a
  /// router's admin page or an unrelated service on the same port.
  notPocketScribe,

  /// No answer.
  unreachable,

  /// Reached, but its certificate is not trusted yet.
  untrustedCertificate,
}

class ProbeResult {
  const ProbeResult(this.status, {this.detail, this.failure});

  final ProbeStatus status;

  /// A line to show under the field, already written for a person.
  final String? detail;

  /// Set for [ProbeStatus.untrustedCertificate], so the UI can offer the
  /// fingerprint.
  final ApiFailure? failure;

  bool get isReachable => status == ProbeStatus.reachable;
}

/// Ask [origin] whether it is a PocketScribe backend.
///
/// Runs when the server field loses focus, on a short timeout. **A probe never
/// blocks typing and never blocks sign-in**: it is advice about which error to
/// show, not a gate. A user on a flaky network must still be able to press
/// Sign in.
/// [certificates] is what lets the probe report a *specific* untrusted
/// certificate rather than a generic failure. Without it the fingerprint is
/// gone by the time the exception surfaces, and the user has nothing to
/// compare against their own server.
Future<ProbeResult> probe(
  String origin, {
  Dio? dio,
  CertificateGate? certificates,
  Duration timeout = const Duration(seconds: 5),
}) async {
  final Dio client;
  if (dio != null) {
    client = dio;
  } else {
    client = Dio(
      BaseOptions(
        connectTimeout: timeout,
        receiveTimeout: timeout,
        validateStatus: (_) => true,
      ),
    );
    if (certificates != null) {
      await certificates.prime(origin);
      client.httpClientAdapter = IOHttpClientAdapter(
        createHttpClient: () {
          final http = HttpClient();
          // Never `=> true`. Only a fingerprint already pinned to this exact
          // origin passes; everything else is refused, and the gate records
          // what it saw so the UI can offer it.
          http.badCertificateCallback = (cert, host, port) =>
              certificates.allows(origin, cert);
          return http;
        },
      );
    }
  }
  try {
    final response = await client.getUri(Uri.parse('$origin/health'));
    final status = response.statusCode ?? 0;
    if (status < 200 || status >= 300) {
      return const ProbeResult(
        ProbeStatus.notPocketScribe,
        detail: 'Something answered, but it is not a PocketScribe server.',
      );
    }
    final body = response.data;
    // /health always reports `ok` plus which engines are configured. Checking
    // for it is what tells a real backend apart from a router's login page
    // that happily returns 200 for any path.
    if (body is Map && body['ok'] == true) {
      return const ProbeResult(ProbeStatus.reachable, detail: 'Server found.');
    }
    return const ProbeResult(
      ProbeStatus.notPocketScribe,
      detail: 'Something answered, but it is not a PocketScribe server.',
    );
  } on DioException catch (e) {
    final failure = PsApiClient.failureFor(e);
    final certificate = await certificates?.failureFor(origin);
    if (certificate != null || e.type == DioExceptionType.badCertificate) {
      return ProbeResult(
        ProbeStatus.untrustedCertificate,
        detail: certificate?.isChange == true
            ? "This server's certificate has changed since it was trusted."
            : 'Reached the server, but its certificate is not trusted yet.',
        failure: certificate ?? failure,
      );
    }
    return ProbeResult(
      ProbeStatus.unreachable,
      detail: failure.message,
      failure: failure,
    );
  } catch (_) {
    // Anything else is still just "no answer" as far as the user is concerned,
    // and a probe must never be the thing that throws into a build.
    return const ProbeResult(
      ProbeStatus.unreachable,
      detail: 'Cannot reach that server.',
    );
  }
}
