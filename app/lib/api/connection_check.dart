import 'dart:typed_data';

import 'failures.dart';
import 'ingest_api.dart';
import '../db/tables.dart';

/// Four questions, asked in order, that between them say why a recording is
/// not reaching the server (MA-27).
///
/// **This exists because every upload failure looked the same.** A phone with
/// no device token, a phone pointed at the wrong address, a phone refusing a
/// self-signed certificate and a server returning 500 all produced the same
/// thing on screen — a recording that stayed queued — and there was no way,
/// from the phone, to tell which. Each step here fails differently, and the
/// first one that fails is the answer.
///
/// It asks in the order the upload path itself depends on things, so the first
/// failure is the root cause rather than a symptom of an earlier one: an
/// address that answers, a token in the keystore, a token the server accepts,
/// and finally a real chunk making the whole round trip.
enum CheckOutcome {
  pass,

  fail,

  /// Not asked, because an earlier step failed. Answering it would be
  /// meaningless and its failure would read as a second problem.
  skipped,
}

class CheckStep {
  const CheckStep(this.name, this.outcome, this.detail);

  const CheckStep.skipped(this.name)
    : outcome = CheckOutcome.skipped,
      detail = 'not checked';

  /// What was asked, in the user's terms.
  final String name;

  final CheckOutcome outcome;

  /// What came back. Shown as-is, so it is written for a person — and for a
  /// failure it is the server's or the platform's own words rather than a
  /// paraphrase, because the paraphrase is what lost the diagnosis in the
  /// first place.
  final String detail;

  bool get passed => outcome == CheckOutcome.pass;
}

/// The result of a whole run, ready to be read out or copied into a report.
class CheckReport {
  const CheckReport(this.origin, this.steps);

  final String origin;
  final List<CheckStep> steps;

  bool get allPassed => steps.every((s) => s.passed);

  /// The first thing that went wrong, which is the one worth acting on.
  CheckStep? get firstFailure {
    for (final step in steps) {
      if (step.outcome == CheckOutcome.fail) return step;
    }
    return null;
  }

  /// Plain text, for the copy button. No token, ever — the whole point of the
  /// token check is that it never reveals the token itself.
  String get asText => [
    'PocketScribe connection check',
    origin,
    for (final step in steps)
      '${switch (step.outcome) {
        CheckOutcome.pass => 'PASS',
        CheckOutcome.fail => 'FAIL',
        CheckOutcome.skipped => 'SKIP',
      }}  ${step.name}: ${step.detail}',
  ].join('\n');
}

typedef HealthProbe = Future<Map<String, dynamic>> Function();
typedef TokenLookup = Future<String?> Function();

class ConnectionCheck {
  ConnectionCheck({
    required this.origin,
    required this.checkHealth,
    required this.deviceToken,
    required this.ingest,
    required this.deviceId,
    String Function()? probeUid,
  }) : probeUid = probeUid ?? _defaultProbeUid;

  /// Only ever shown, never sent — the requests carry it as their base URL.
  final String origin;

  final HealthProbe checkHealth;
  final TokenLookup deviceToken;
  final IngestApi ingest;
  final String deviceId;

  /// The throwaway id the round trip is made under.
  ///
  /// **Never a real recording's uid.** The last step deletes what it uploaded,
  /// and pointing that at a uid the phone actually cares about would be a
  /// check that destroys the thing it was checking.
  final String Function() probeUid;

  /// A tenth of a second of PCM16 silence. Big enough to be a real multipart
  /// upload and small enough to send on any connection that works at all.
  static final Uint8List probeChunk = Uint8List(3200);

  static String _defaultProbeUid() =>
      'connection-check-${DateTime.now().toUtc().microsecondsSinceEpoch}';

  Future<CheckReport> run() async {
    final steps = <CheckStep>[];

    steps.add(await _reachable());
    if (!steps.last.passed) {
      return CheckReport(origin, [
        ...steps,
        const CheckStep.skipped('This phone is paired'),
        const CheckStep.skipped('The server accepts this phone'),
        const CheckStep.skipped('An upload arrives'),
      ]);
    }

    steps.add(await _paired());
    if (!steps.last.passed) {
      return CheckReport(origin, [
        ...steps,
        const CheckStep.skipped('The server accepts this phone'),
        const CheckStep.skipped('An upload arrives'),
      ]);
    }

    steps.add(await _tokenAccepted());
    if (!steps.last.passed) {
      return CheckReport(origin, [
        ...steps,
        const CheckStep.skipped('An upload arrives'),
      ]);
    }

    steps.add(await _roundTrip());
    return CheckReport(origin, steps);
  }

  /// Is anything there, and is it this backend? Answers the wrong address, the
  /// wrong network, and a certificate this phone will not trust.
  Future<CheckStep> _reachable() async {
    const name = 'The server answers';
    try {
      final body = await checkHealth();
      if (body['ok'] != true) {
        return const CheckStep(
          name,
          CheckOutcome.fail,
          'something answered, but it is not a PocketScribe server',
        );
      }
      final engine = body['transcribe_engine'];
      return CheckStep(
        name,
        CheckOutcome.pass,
        engine == null ? 'reachable' : 'reachable · transcribing with $engine',
      );
    } on ApiFailure catch (e) {
      return CheckStep(name, CheckOutcome.fail, e.message);
    } catch (e) {
      return CheckStep(name, CheckOutcome.fail, '$e');
    }
  }

  /// Is there a device token at all? Distinct from the next step, because a
  /// phone that never registered and a phone whose registration was revoked
  /// need different things done about them.
  Future<CheckStep> _paired() async {
    const name = 'This phone is paired';
    try {
      final token = await deviceToken();
      if (token == null || token.isEmpty) {
        return const CheckStep(
          name,
          CheckOutcome.fail,
          'no device token on this phone · sign out and in again to pair it',
        );
      }
      // Its length and nothing else. A token in a report is a token in a
      // screenshot.
      return CheckStep(name, CheckOutcome.pass, 'a token is stored');
    } catch (e) {
      return CheckStep(name, CheckOutcome.fail, 'the keystore refused: $e');
    }
  }

  /// Does the server still accept it? This is the 401 that used to be reported
  /// as an unreachable server, asked directly.
  Future<CheckStep> _tokenAccepted() async {
    const name = 'The server accepts this phone';
    try {
      await ingest.resumePoint(probeUid());
      return const CheckStep(name, CheckOutcome.pass, 'accepted');
    } on UnauthorizedFailure catch (e) {
      return CheckStep(
        name,
        CheckOutcome.fail,
        '${e.message} · this phone was probably revoked in the dashboard',
      );
    } on ApiFailure catch (e) {
      return CheckStep(name, CheckOutcome.fail, e.message);
    } catch (e) {
      // A check that throws instead of reporting is the failure it exists to
      // replace. Anything unmapped — a body that would not decode, a platform
      // error — is still an answer.
      return CheckStep(name, CheckOutcome.fail, '$e');
    }
  }

  /// The whole upload path, for real: one chunk in, confirmed by the server's
  /// own resume point, then taken back.
  ///
  /// Everything before this can pass on a server that still cannot accept a
  /// multipart body — a proxy with a small body limit, a misconfigured upload
  /// directory — so the check is not finished until an actual chunk has landed
  /// and been counted.
  Future<CheckStep> _roundTrip() async {
    const name = 'An upload arrives';
    final uid = probeUid();
    try {
      await ingest.sendChunk(
        uid: uid,
        seq: 0,
        data: probeChunk,
        isFinal: false,
        mode: RecordingMode.quicknote,
        startedAt: DateTime.now().toUtc(),
        deviceId: deviceId,
      );
      final landed = await ingest.resumePoint(uid);
      if (landed.bytes != probeChunk.length) {
        return CheckStep(
          name,
          CheckOutcome.fail,
          'sent ${probeChunk.length} bytes, the server counted ${landed.bytes}',
        );
      }
      return CheckStep(
        name,
        CheckOutcome.pass,
        '${probeChunk.length} bytes arrived and were counted',
      );
    } on ApiFailure catch (e) {
      return CheckStep(name, CheckOutcome.fail, e.message);
    } catch (e) {
      return CheckStep(name, CheckOutcome.fail, '$e');
    } finally {
      // **Always, including after a failure.** A check that leaves a few
      // seconds of audio in the server's incoming directory on every run is a
      // slow leak, and a failed run is the one somebody repeats.
      try {
        await ingest.discardUpload(uid);
      } catch (_) {
        // Nothing to tell the user: the check's own tidying is not the thing
        // they asked about, and a cleanup failure must not turn a passing
        // check into a failing one.
      }
    }
  }
}
