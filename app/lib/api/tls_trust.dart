import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'failures.dart';

/// Trust on first use for self-signed certificates (architecture §8).
///
/// Many self-hosters run HTTPS with a self-signed or private-CA certificate,
/// which Dio rejects by default. The tempting fix is a
/// `badCertificateCallback` that returns `true`; that accepts **any**
/// certificate from **anyone** on **every** network, forever, and it is the
/// single worst line of code that could be written in this file. It is not
/// here, and not behind a debug flag either.
///
/// Instead, SSH's model: on the first rejection show the certificate's SHA-256
/// fingerprint and let the user accept it explicitly; pin that fingerprint to
/// that origin; and if it ever changes afterwards, fail hard rather than
/// re-prompting. Re-prompting on change would train people to click through
/// the one case that actually indicates an attack.
///
/// Fingerprints are stored per origin, not globally. A certificate accepted for
/// the box at home says nothing about a host on the internet.
abstract interface class TrustStore {
  /// The fingerprint accepted for this origin, or null.
  Future<String?> accepted(String origin);

  /// Pin [fingerprint] to [origin]. Replaces any previous value — this is only
  /// called after a person has looked at it and said yes.
  Future<void> accept(String origin, String fingerprint);

  /// Forget this origin's certificate. Used when the user changes servers.
  Future<void> forget(String origin);
}

/// In-memory, for tests and for a session that has not persisted anything yet.
class InMemoryTrustStore implements TrustStore {
  InMemoryTrustStore([Map<String, String>? seed]) : _pins = {...?seed};

  final Map<String, String> _pins;

  @override
  Future<String?> accepted(String origin) async => _pins[origin];

  @override
  Future<void> accept(String origin, String fingerprint) async {
    _pins[origin] = fingerprint;
  }

  @override
  Future<void> forget(String origin) async {
    _pins.remove(origin);
  }
}

/// SHA-256 of a certificate's DER bytes, as uppercase colon-separated hex.
///
/// The same form `openssl x509 -fingerprint -sha256` prints, so a user can
/// compare what the app shows against what their own server tells them without
/// having to reformat either.
String fingerprintOf(List<int> der) {
  final digest = sha256.convert(der);
  return digest.bytes
      .map((b) => b.toRadixString(16).padLeft(2, '0').toUpperCase())
      .join(':');
}

/// The outcome of checking one certificate.
enum TrustDecision {
  /// Pinned, and it matches. Proceed.
  trusted,

  /// Nothing pinned for this origin yet. Ask the user.
  unknown,

  /// Something else is pinned. Refuse, and do not ask again.
  changed,
}

/// Decide what to do about a certificate the platform already rejected.
///
/// Deliberately separated from the HTTP client so the rule is testable without
/// a TLS handshake, and so there is exactly one place the decision is made.
class CertificateGate {
  CertificateGate(this.store);

  final TrustStore store;

  Future<TrustDecision> check(String origin, String fingerprint) async {
    final pinned = await store.accepted(origin);
    if (pinned == null) return TrustDecision.unknown;
    if (pinned == fingerprint) return TrustDecision.trusted;
    return TrustDecision.changed;
  }

  /// Does [origin] have exactly this fingerprint pinned?
  ///
  /// Synchronous because `badCertificateCallback` is, so the pinned value has
  /// to be in memory before the handshake — see [prime]. **An unprimed origin
  /// returns false**: failing closed is the only safe default when the answer
  /// is not known yet.
  bool allowsFingerprint(String origin, String fingerprint) =>
      _primed[origin] == fingerprint;

  /// Wire this into an [HttpClient]. Returns true **only** for a fingerprint
  /// already pinned to this origin.
  ///
  /// Also records what it saw. `badCertificateCallback` is the one and only
  /// moment the certificate bytes exist — by the time the failure surfaces as
  /// an exception they are gone — so the fingerprint is kept here for the
  /// error path to show the user. Without this the whole trust-on-first-use
  /// flow is unreachable: the refusal works, but nobody can ever see what they
  /// would be trusting.
  bool allows(String origin, X509Certificate cert) {
    final fingerprint = fingerprintOf(_derOf(cert));
    remember(origin, fingerprint);
    return allowsFingerprint(origin, fingerprint);
  }

  /// Note the fingerprint this origin just offered.
  ///
  /// Separate from [allows] so the rule is testable without standing up a TLS
  /// handshake to get an [X509Certificate].
  void remember(String origin, String fingerprint) {
    _lastSeen[origin] = fingerprint;
  }

  final Map<String, String> _lastSeen = {};

  /// The fingerprint most recently offered by [origin] and refused.
  String? lastSeen(String origin) => _lastSeen[origin];

  /// The failure to show for a refused certificate, or null if nothing was
  /// seen — in which case the refusal came from somewhere other than pinning.
  Future<CertificateFailure?> failureFor(String origin) async {
    final fingerprint = _lastSeen[origin];
    if (fingerprint == null) return null;
    final decision = await check(origin, fingerprint);
    return CertificateFailure(
      origin: origin,
      fingerprint: fingerprint,
      // A *changed* certificate is a refusal, not a prompt. The distinction is
      // made here so that only one place decides it.
      isChange: decision == TrustDecision.changed,
    );
  }

  final Map<String, String> _primed = {};

  /// Load this origin's pinned fingerprint into memory, so [allows] can answer
  /// synchronously during a handshake.
  Future<void> prime(String origin) async {
    final pinned = await store.accepted(origin);
    if (pinned == null) {
      _primed.remove(origin);
    } else {
      _primed[origin] = pinned;
    }
  }

  static List<int> _derOf(X509Certificate cert) {
    // `der` is the raw certificate. Fall back to decoding the PEM body if a
    // platform ever hands over only that.
    try {
      return cert.der;
    } on UnsupportedError {
      final body = cert.pem
          .replaceAll(RegExp(r'-----(BEGIN|END) CERTIFICATE-----'), '')
          .replaceAll(RegExp(r'\s'), '');
      return base64.decode(body);
    }
  }
}
