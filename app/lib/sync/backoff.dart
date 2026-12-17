import 'dart:math' as math;

/// How long to wait before retrying a failed chunk.
///
/// Exponential, and capped: a phone that has been out of signal all afternoon
/// should not be retrying every two seconds when it comes back, and one that
/// has hit a server problem should not hammer it. Five minutes is the ceiling
/// because the worker is also woken by the network coming back
/// (`connectivity.dart`) — the backoff only has to cover the case where the
/// network looks fine and the upload still fails.
///
/// Pure, so the curve is testable without waiting out a single delay.
Duration backoffFor(int attempt) {
  // 2s, 4s, 8s, … then flat at five minutes.
  final seconds = math.min(300, 2 << attempt.clamp(0, 8));
  return Duration(seconds: seconds);
}
