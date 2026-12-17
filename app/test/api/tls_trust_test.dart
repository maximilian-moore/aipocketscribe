/// Trust on first use, and the part that matters: what happens the *second*
/// time.
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketscribe/api/tls_trust.dart';

const originA = 'https://scribe.example.com';
const originB = 'https://other.example.com';

const fpA = 'AA:BB:CC:DD';
const fpB = '11:22:33:44';

void main() {
  test('an unknown certificate is refused until accepted', () async {
    final gate = CertificateGate(InMemoryTrustStore());
    expect(await gate.check(originA, fpA), TrustDecision.unknown);

    await gate.store.accept(originA, fpA);
    expect(await gate.check(originA, fpA), TrustDecision.trusted);
  });

  test('an accepted fingerprint is pinned to its origin', () async {
    // A certificate accepted for the box at home says nothing about a host on
    // the internet. Without per-origin scoping, accepting one self-signed
    // server would quietly accept an attacker's certificate on another.
    final gate = CertificateGate(InMemoryTrustStore());
    await gate.store.accept(originA, fpA);
    expect(await gate.check(originA, fpA), TrustDecision.trusted);
    expect(await gate.check(originB, fpA), TrustDecision.unknown);
  });

  test('a changed fingerprint fails and does not re-prompt', () async {
    // The one case that actually indicates an attack. Offering "trust this
    // too" here would train people to click through it.
    final gate = CertificateGate(InMemoryTrustStore());
    await gate.store.accept(originA, fpA);
    expect(await gate.check(originA, fpB), TrustDecision.changed);
  });

  test('nothing is trusted before it is primed', () async {
    // `badCertificateCallback` is synchronous, so the pinned value has to be in
    // memory before the handshake. A gate that has not been primed must refuse,
    // not accept — failing closed is the only safe default here.
    final gate = CertificateGate(InMemoryTrustStore({originA: fpA}));
    expect(await gate.check(originA, fpA), TrustDecision.trusted);
    expect(gate.allowsFingerprint(originA, fpA), isFalse);

    await gate.prime(originA);
    expect(gate.allowsFingerprint(originA, fpA), isTrue);
    expect(gate.allowsFingerprint(originA, fpB), isFalse);
    expect(gate.allowsFingerprint(originB, fpA), isFalse);
  });

  test('priming an origin with nothing pinned drops any stale value', () async {
    // Changing servers away and back must not leave the old pin live in
    // memory after it has been forgotten on disk.
    final store = InMemoryTrustStore({originA: fpA});
    final gate = CertificateGate(store);
    await gate.prime(originA);
    expect(gate.allowsFingerprint(originA, fpA), isTrue);

    await store.forget(originA);
    await gate.prime(originA);
    expect(gate.allowsFingerprint(originA, fpA), isFalse);
  });

  test('forgetting an origin returns it to unknown, not to trusted', () async {
    final gate = CertificateGate(InMemoryTrustStore({originA: fpA}));
    await gate.store.forget(originA);
    expect(await gate.check(originA, fpA), TrustDecision.unknown);
  });

  group('fingerprintOf', () {
    test('is the same form openssl prints', () {
      // So a user can compare what the app shows against what their own server
      // tells them, without reformatting either.
      final fp = fingerprintOf(List<int>.filled(10, 0));
      expect(fp, matches(RegExp(r'^([0-9A-F]{2}:){31}[0-9A-F]{2}$')));
    });

    test('different certificates give different fingerprints', () {
      expect(fingerprintOf([1, 2, 3]), isNot(fingerprintOf([1, 2, 4])));
    });

    test('the same certificate always gives the same fingerprint', () {
      expect(fingerprintOf([9, 8, 7]), fingerprintOf([9, 8, 7]));
    });
  });

  group('what the gate remembers is what the user gets shown', () {
    // The certificate bytes exist only inside `badCertificateCallback`. If the
    // gate does not keep the fingerprint there, the refusal still works but
    // nothing can ever show the user what they would be trusting — which makes
    // trust on first use unreachable rather than merely strict.

    test('nothing is offered before a handshake has been seen', () async {
      final gate = CertificateGate(InMemoryTrustStore());
      expect(gate.lastSeen(originA), isNull);
      expect(await gate.failureFor(originA), isNull);
    });

    test('an unknown certificate becomes an acceptable prompt', () async {
      final gate = CertificateGate(InMemoryTrustStore());
      gate.remember(originA, fpA);
      final failure = await gate.failureFor(originA);
      expect(failure, isNotNull);
      expect(failure!.fingerprint, fpA);
      expect(failure.origin, originA);
      expect(
        failure.isChange,
        isFalse,
        reason: 'a first sighting is something the user may accept',
      );
    });

    test('a changed certificate becomes a refusal, not a prompt', () async {
      final store = InMemoryTrustStore({originA: fpA});
      final gate = CertificateGate(store);
      gate.remember(originA, fpB);
      final failure = await gate.failureFor(originA);
      expect(failure!.isChange, isTrue);
      expect(failure.fingerprint, fpB);
      expect(
        failure.message.toLowerCase(),
        contains('changed'),
        reason: 'the message has to say what actually happened',
      );
    });

    test('what is remembered is per origin', () async {
      final gate = CertificateGate(InMemoryTrustStore());
      gate.remember(originA, fpA);
      expect(await gate.failureFor(originB), isNull);
    });
  });
}
