import 'dart:io';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'api/credentials.dart';
import 'api/dio_client.dart';
import 'api/tls_trust.dart';
import 'app.dart';
import 'features/auth/signin_controller.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final credentials = PsCredentialStore();
  final trust = PsTrustStore();
  final certificates = CertificateGate(trust);

  // The cookie jar is persisted and scoped per origin, so a session survives a
  // force-quit and never follows the user to a different server (MA-ADR-09).
  final cookieRoot = await getApplicationSupportDirectory();

  Future<PsApiClient> clientFactory(String origin) async {
    final dir = Directory(p.join(cookieRoot.path, 'cookies', _slug(origin)));
    await dir.create(recursive: true);
    return PsApiClient.create(
      origin: origin,
      credentials: credentials,
      cookies: PersistCookieJar(storage: FileStorage(dir.path)),
      certificates: certificates,
    );
  }

  runApp(
    ProviderScope(
      overrides: [
        credentialStoreProvider.overrideWithValue(credentials),
        clientFactoryProvider.overrideWithValue(clientFactory),
        trustStoreProvider.overrideWithValue(trust),
      ],
      child: const PocketScribeApp(),
    ),
  );
}

/// One directory per origin, so two servers cannot share a cookie jar and
/// nothing the user typed reaches a filesystem path unescaped.
String _slug(String origin) =>
    origin.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
