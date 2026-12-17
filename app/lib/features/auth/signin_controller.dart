import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/auth_api.dart';
import '../../api/credentials.dart';
import '../../api/device_api.dart';
import '../../api/dio_client.dart';
import '../../api/failures.dart';
import '../../api/server_probe.dart';
import '../../api/server_url.dart';
import '../../api/tls_trust.dart';

/// What the sign-in screen shows.
@immutable
class SigninState {
  const SigninState({
    this.serverText = '',
    this.origin,
    this.probe = ProbeStatus.idle,
    this.probeDetail,
    this.serverError,
    this.formError,
    this.certificate,
    this.submitting = false,
    this.user,
    this.restored = false,
  });

  /// Exactly what the user typed, unnormalised. The field shows this — quietly
  /// rewriting somebody's text while they are still editing it is hostile.
  final String serverText;

  /// The normalised origin, once the text parses.
  final String? origin;

  final ProbeStatus probe;
  final String? probeDetail;

  /// A problem with the address itself, shown under the server field.
  final String? serverError;

  /// A problem with signing in, shown under the button. Kept separate from
  /// [serverError] on purpose: "cannot reach that server" and "wrong password"
  /// belong in different places as well as saying different things.
  final String? formError;

  /// Set when the server's certificate needs a decision.
  final CertificateFailure? certificate;

  final bool submitting;
  final PsUser? user;

  /// Has the saved server and session been read back yet? Until it has, the
  /// app must not decide the user is signed out.
  final bool restored;

  bool get isInsecure => origin != null && isInsecureOrigin(origin!);
  bool get canSubmit => restored && !submitting && serverText.trim().isNotEmpty;

  SigninState copyWith({
    String? serverText,
    String? origin,
    bool clearOrigin = false,
    ProbeStatus? probe,
    String? probeDetail,
    bool clearProbeDetail = false,
    String? serverError,
    bool clearServerError = false,
    String? formError,
    bool clearFormError = false,
    CertificateFailure? certificate,
    bool clearCertificate = false,
    bool? submitting,
    PsUser? user,
    bool? restored,
  }) {
    return SigninState(
      serverText: serverText ?? this.serverText,
      origin: clearOrigin ? null : (origin ?? this.origin),
      probe: probe ?? this.probe,
      probeDetail: clearProbeDetail ? null : (probeDetail ?? this.probeDetail),
      serverError: clearServerError ? null : (serverError ?? this.serverError),
      formError: clearFormError ? null : (formError ?? this.formError),
      certificate: clearCertificate ? null : (certificate ?? this.certificate),
      submitting: submitting ?? this.submitting,
      user: user ?? this.user,
      restored: restored ?? this.restored,
    );
  }
}

typedef Prober = Future<ProbeResult> Function(String origin);
typedef ClientFactory = Future<PsApiClient> Function(String origin);

/// Drives the sign-in screen.
///
/// Separated from the widget so the rules — which are the interesting part —
/// are testable without pumping a tree, and so the screen has no logic to get
/// wrong.
class SigninController extends StateNotifier<SigninState> {
  SigninController({
    required this.credentials,
    required this.clientFactory,
    required this.prober,
    this.trustStore,
    this.deviceNamer = defaultDeviceName,
  }) : super(const SigninState());

  final CredentialStore credentials;
  final ClientFactory clientFactory;
  final Prober prober;
  final TrustStore? trustStore;

  /// How the phone names itself when it registers. Injectable because the
  /// default asks the platform, and a platform channel is not something a test
  /// should have to stand up — nor something sign-in should wait on
  /// indefinitely.
  final DeviceNamer deviceNamer;

  /// Come back up as the user left it: the server pre-filled, and still signed
  /// in if the session cookie is good.
  ///
  /// The cookie jar is persisted, so a valid session survives a force-quit —
  /// but only if somebody asks. Without this the app would show the sign-in
  /// screen on every launch and make the user retype a password that was never
  /// wrong, which is MA-02's fourth acceptance criterion.
  /// Drops the signed-in session and returns to sign-in (MA-16).
  ///
  /// The saved origin is kept: somebody signing out of their own server almost
  /// always signs back into the same one, and making them retype an address
  /// they have not changed is a small cruelty. The credential store has
  /// already been cleared by the sign-out sequence — this only moves the app's
  /// screen state, and never does the deleting itself.
  void forgetSession() {
    state = SigninState(
      serverText: state.origin == null ? '' : displayHost(state.origin!),
      origin: state.origin,
      restored: true,
    );
  }

  /// Points the phone at a different server (MA-16).
  ///
  /// Home servers move, and the address is not a preference: switching ends
  /// the session, because a session cookie and a device token issued by one
  /// server mean nothing to another. Carrying either across is how a phone
  /// ends up presenting a credential to a host that never issued it.
  ///
  /// The new address is probed the same way MA-02 probes it, so a typo is
  /// caught here rather than becoming a sign-in screen that cannot connect.
  Future<void> switchServer(String origin) async {
    final normalised = normaliseOrigin(origin);
    await prober(normalised);
    await credentials.setOrigin(normalised);
    state = SigninState(
      serverText: displayHost(normalised),
      origin: normalised,
      restored: true,
    );
  }

  Future<void> restore() async {
    final saved = await credentials.origin();
    if (saved == null) {
      state = state.copyWith(restored: true);
      return;
    }
    state = state.copyWith(serverText: displayHost(saved), origin: saved);

    await _resumeSession(saved);
    if (!mounted) return;
    state = state.copyWith(restored: true);
    await checkServer();
  }

  Future<void> _resumeSession(String origin) async {
    try {
      final client = await clientFactory(origin);
      final user = await AuthApi(client).session();
      if (!mounted) return;
      state = state.copyWith(user: user);
    } on UnauthorizedFailure {
      // The session expired or was signed out elsewhere. Perfectly ordinary:
      // show the sign-in screen with the server already filled in.
    } on ApiFailure {
      // The server is unreachable right now. That is not a reason to make
      // somebody sign in again — the probe will say so, and a later attempt
      // may still find a valid cookie.
    } catch (_) {
      // Nothing here may stop the app coming up.
    }
  }

  void serverTextChanged(String text) {
    // The probe result belongs to the old text. Keeping it visible while
    // somebody edits would show "Server found." under an address that has not
    // been tried.
    state = state.copyWith(
      serverText: text,
      probe: ProbeStatus.idle,
      clearProbeDetail: true,
      clearServerError: true,
      clearOrigin: true,
      clearCertificate: true,
      clearFormError: true,
    );
  }

  /// Normalise and probe. Called when the server field loses focus.
  ///
  /// Never blocks typing, and never blocks [submit]: this decides which error
  /// to show, it is not a gate.
  Future<void> checkServer() async {
    final text = state.serverText.trim();
    if (text.isEmpty) {
      state = state.copyWith(probe: ProbeStatus.idle, clearProbeDetail: true);
      return;
    }

    final String origin;
    try {
      origin = normaliseOrigin(text);
    } on FormatException catch (e) {
      state = state.copyWith(
        serverError: e.message,
        probe: ProbeStatus.idle,
        clearProbeDetail: true,
        clearOrigin: true,
      );
      return;
    }

    state = state.copyWith(
      origin: origin,
      clearServerError: true,
      probe: ProbeStatus.checking,
      probeDetail: 'Looking for a server…',
    );

    final result = await prober(origin);
    if (!mounted) return;
    state = state.copyWith(
      probe: result.status,
      probeDetail: result.detail,
      certificate: result.failure is CertificateFailure
          ? result.failure as CertificateFailure
          : null,
    );
  }

  /// Trust the certificate the user has just been shown, then re-probe.
  Future<void> acceptCertificate() async {
    final cert = state.certificate;
    final store = trustStore;
    if (cert == null || store == null) return;
    // A changed certificate is a refusal, not a prompt. Accepting one here
    // would defeat the entire point of pinning.
    if (cert.isChange) return;
    await store.accept(cert.origin, cert.fingerprint);
    state = state.copyWith(clearCertificate: true);
    await checkServer();
  }

  /// Sign in, or create an account, and register this phone as a device.
  Future<bool> submit({
    required String email,
    required String password,
    bool createAccount = false,
  }) async {
    final text = state.serverText.trim();
    final String origin;
    try {
      origin = normaliseOrigin(text);
    } on FormatException catch (e) {
      state = state.copyWith(serverError: e.message, clearOrigin: true);
      return false;
    }

    state = state.copyWith(
      origin: origin,
      submitting: true,
      clearFormError: true,
      clearServerError: true,
    );

    try {
      final previous = await credentials.origin();
      final client = await clientFactory(origin);
      // Changing servers ends the old session rather than carrying a cookie
      // somewhere it means nothing (MA-ADR-09).
      if (previous != null && previous != origin) {
        await client.clearSession();
      }

      final auth = AuthApi(client);
      final user = createAccount
          ? await auth.register(email: email, password: password)
          : await auth.login(email: email, password: password);

      // Only now: an origin that could not be signed in to is not the server
      // to remember.
      await credentials.setOrigin(origin);

      // MA-03. A token from another origin is never reused — the store is
      // keyed by origin, so this either finds this server's own token or mints
      // one.
      await DeviceApi(client, credentials, namer: deviceNamer).ensureToken();

      if (!mounted) return true;
      state = state.copyWith(submitting: false, user: user);
      return true;
    } on ApiFailure catch (e) {
      if (!mounted) return false;
      // An unreachable server is reported as such and never as bad
      // credentials. This is the single most important line on the screen.
      final isServerProblem =
          e is UnreachableFailure || e is CertificateFailure;
      state = state.copyWith(
        submitting: false,
        serverError: isServerProblem ? e.message : null,
        formError: isServerProblem ? null : e.message,
        probe: isServerProblem ? ProbeStatus.unreachable : state.probe,
        certificate: e is CertificateFailure ? e : null,
      );
      return false;
    } catch (e) {
      if (!mounted) return false;
      state = state.copyWith(
        submitting: false,
        formError: 'Something went wrong signing in.',
      );
      return false;
    }
  }
}

/// Overridden in tests and at app start.
final credentialStoreProvider = Provider<CredentialStore>(
  (ref) =>
      throw UnimplementedError('credentialStoreProvider must be overridden'),
);

final clientFactoryProvider = Provider<ClientFactory>(
  (ref) => throw UnimplementedError('clientFactoryProvider must be overridden'),
);

final proberProvider = Provider<Prober>(
  (ref) =>
      (origin) => probe(origin),
);

final trustStoreProvider = Provider<TrustStore?>((ref) => null);

final deviceNamerProvider = Provider<DeviceNamer>((ref) => defaultDeviceName);

final signinControllerProvider =
    StateNotifierProvider<SigninController, SigninState>((ref) {
      return SigninController(
        credentials: ref.watch(credentialStoreProvider),
        clientFactory: ref.watch(clientFactoryProvider),
        prober: ref.watch(proberProvider),
        trustStore: ref.watch(trustStoreProvider),
        deviceNamer: ref.watch(deviceNamerProvider),
      );
    });
