import 'package:flutter_test/flutter_test.dart';
import 'package:pocketscribe/sync/backoff.dart';

void main() {
  test('caps at five minutes', () {
    // A phone that has been out of signal all afternoon must not come back
    // retrying every two seconds, and a server having a bad day must not be
    // hammered by every phone at once.
    for (var attempt = 0; attempt < 100; attempt++) {
      expect(
        backoffFor(attempt),
        lessThanOrEqualTo(const Duration(minutes: 5)),
        reason: 'attempt $attempt',
      );
    }
    expect(backoffFor(50), const Duration(minutes: 5));
  });

  test('grows, then stops growing', () {
    expect(backoffFor(0), const Duration(seconds: 2));
    expect(backoffFor(1), const Duration(seconds: 4));
    expect(backoffFor(2), const Duration(seconds: 8));
    expect(backoffFor(3), const Duration(seconds: 16));
  });

  test('never returns zero, and never goes backwards', () {
    var previous = Duration.zero;
    for (var attempt = 0; attempt < 20; attempt++) {
      final delay = backoffFor(attempt);
      expect(delay, greaterThan(Duration.zero), reason: 'attempt $attempt');
      expect(delay, greaterThanOrEqualTo(previous), reason: 'attempt $attempt');
      previous = delay;
    }
  });

  test('a negative attempt count is treated as the first', () {
    // Defensive: the count comes from a database column, and a first retry is
    // a far better answer than a negative shift.
    expect(backoffFor(-5), const Duration(seconds: 2));
  });
}
