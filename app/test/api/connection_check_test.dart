/// MA-27. Four questions whose whole purpose is to fail differently.
///
/// Every one of these failures used to look identical on the phone — a
/// recording that stayed queued — so the tests are mostly about which step
/// reports the problem and what it says, rather than about the happy path.
library;

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pocketscribe/api/connection_check.dart';
import 'package:pocketscribe/api/failures.dart';
import 'package:pocketscribe/api/ingest_api.dart';
import 'package:pocketscribe/db/tables.dart';

class FakeIngest implements IngestApi {
  final List<String> sentTo = [];
  final List<String> discarded = [];
  final List<String> probed = [];

  ApiFailure? probeFailure;
  ApiFailure? sendFailure;
  ApiFailure? discardFailure;

  /// What the server says it holds, after a chunk was sent.
  int landedBytes = ConnectionCheck.probeChunk.length;

  @override
  Future<void> sendChunk({
    required String uid,
    required int seq,
    required Uint8List data,
    required bool isFinal,
    required RecordingMode mode,
    required DateTime startedAt,
    required String deviceId,
    int durationS = 0,
  }) async {
    if (sendFailure != null) throw sendFailure!;
    sentTo.add(uid);
  }

  @override
  Future<ResumePoint> resumePoint(String uid) async {
    probed.add(uid);
    if (probeFailure != null) throw probeFailure!;
    return ResumePoint(
      nextSeq: sentTo.contains(uid) ? 1 : 0,
      bytes: sentTo.contains(uid) ? landedBytes : 0,
      complete: false,
    );
  }

  @override
  Future<void> discardUpload(String uid) async {
    if (discardFailure != null) throw discardFailure!;
    discarded.add(uid);
  }
}

late FakeIngest ingest;

ConnectionCheck check({
  Future<Map<String, dynamic>> Function()? health,
  String? token = 'a-device-token',
}) => ConnectionCheck(
  origin: 'https://scribe.example',
  checkHealth: health ?? () async => {'ok': true, 'transcribe_engine': 'local'},
  deviceToken: () async => token,
  ingest: ingest,
  deviceId: 'phone-1',
  probeUid: () => 'probe-1',
);

void main() {
  setUp(() => ingest = FakeIngest());

  test('a working server passes every step', () async {
    final report = await check().run();

    expect(report.allPassed, isTrue);
    expect(report.steps, hasLength(4));
    expect(report.firstFailure, isNull);
    expect(report.steps.first.detail, contains('local'));
  });

  test('an unreachable server fails first and skips the rest', () async {
    // The point of stopping: the three later steps would all fail too, and
    // three failures read as three problems.
    final report = await check(
      health: () async => throw const UnreachableFailure(),
    ).run();

    expect(report.steps.first.outcome, CheckOutcome.fail);
    expect(report.steps.first.detail, const UnreachableFailure().message);
    expect(
      report.steps.skip(1).map((s) => s.outcome),
      everyElement(CheckOutcome.skipped),
    );
    expect(ingest.probed, isEmpty, reason: 'nothing is asked of a dead server');
  });

  test('something that is not PocketScribe is named as such', () async {
    // A router admin page on the same port answers perfectly well.
    final report = await check(health: () async => {'title': 'Login'}).run();

    expect(report.firstFailure!.detail, contains('not a PocketScribe server'));
  });

  test('an untrusted certificate says so, in its own words', () async {
    final report = await check(
      health: () async => throw const CertificateFailure(
        origin: 'https://scribe.example',
        fingerprint: 'AB:CD',
        isChange: false,
      ),
    ).run();

    expect(report.firstFailure!.name, 'The server answers');
    expect(report.firstFailure!.detail, isNot(contains('network')));
  });

  test(
    'a phone with no token is told to pair, not to check its Wi-Fi',
    () async {
      final report = await check(token: null).run();

      expect(report.steps[1].outcome, CheckOutcome.fail);
      expect(report.steps[1].detail, contains('no device token'));
      expect(report.steps[2].outcome, CheckOutcome.skipped);
    },
  );

  test('a revoked token is reported as a revoked token', () async {
    // The exact failure the upload path used to report as "server
    // unreachable", asked directly.
    ingest.probeFailure = const UnauthorizedFailure('bad pairing token');
    final report = await check().run();

    expect(report.steps[2].outcome, CheckOutcome.fail);
    expect(report.steps[2].detail, contains('revoked'));
    expect(report.steps[3].outcome, CheckOutcome.skipped);
  });

  test('a rejected upload fails the last step only', () async {
    // Everything before this can pass on a server that still will not take a
    // multipart body — a proxy with a small body limit, say.
    ingest.sendFailure = const ServerFailure.withStatus(413, 'body too large');
    final report = await check().run();

    expect(report.steps.take(3).map((s) => s.passed), everyElement(isTrue));
    expect(report.steps[3].outcome, CheckOutcome.fail);
    expect(report.steps[3].detail, 'body too large');
  });

  test('a chunk the server did not count is a failure, not a pass', () async {
    // The case a status code cannot catch: the request succeeded and the audio
    // is not there.
    ingest.landedBytes = 0;
    final report = await check().run();

    expect(report.steps[3].outcome, CheckOutcome.fail);
    expect(report.steps[3].detail, contains('the server counted 0'));
  });

  test(
    'the probe upload is always taken back, including after a failure',
    () async {
      // A check that leaves audio behind on every run is a slow leak, and a
      // failed run is the one somebody repeats.
      ingest.landedBytes = 0;
      await check().run();

      expect(ingest.discarded, ['probe-1']);
    },
  );

  test('a cleanup that fails does not fail the check', () async {
    ingest.discardFailure = const NetworkFailure();
    final report = await check().run();

    expect(report.allPassed, isTrue);
  });

  test('a check that throws still produces a report', () async {
    // A check that vanishes instead of answering is the failure it exists to
    // replace.
    final report = await check(
      health: () async => throw StateError('the platform channel is missing'),
    ).run();

    expect(report.firstFailure, isNotNull);
    expect(report.firstFailure!.detail, contains('platform channel'));
  });

  test('an unmapped failure mid-run still reports', () async {
    ingest.probeFailure = null;
    final failing = ConnectionCheck(
      origin: 'https://scribe.example',
      checkHealth: () async => {'ok': true},
      deviceToken: () async => 'a-device-token',
      ingest: _ThrowingIngest(),
      deviceId: 'phone-1',
      probeUid: () => 'probe-1',
    );

    final report = await failing.run();

    expect(report.steps[2].outcome, CheckOutcome.fail);
    expect(report.steps[2].detail, contains('unmapped'));
  });

  test('the copied report never contains the token', () async {
    final report = await check(token: 'super-secret-token').run();

    expect(report.asText, isNot(contains('super-secret-token')));
    expect(report.asText, contains('https://scribe.example'));
    expect(report.asText, contains('PASS'));
  });
}

/// Everything it is asked, it fails at in a way nothing has mapped.
class _ThrowingIngest extends FakeIngest {
  @override
  Future<ResumePoint> resumePoint(String uid) async =>
      throw StateError('an unmapped failure');
}
