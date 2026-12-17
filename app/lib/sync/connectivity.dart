import 'dart:async';
import 'dart:io';

/// Wakes the upload worker when the network comes back.
///
/// Deliberately small, and deliberately not a `connectivity_plus` dependency:
/// that package reports what the *radio* is doing, which is not the question.
/// A phone can be firmly attached to a Wi-Fi network with no route to the
/// user's server — a captive portal, a guest VLAN, a home server that is
/// simply off. The only answer worth having is whether this particular server
/// answers, and the upload attempt itself is what establishes that.
///
/// So this is a nudge, not an oracle. It shortens the wait after a real
/// reconnection; the backoff still covers everything it gets wrong.
class NetworkWatcher {
  NetworkWatcher({
    required this.onBack,
    this.probe = _hasAnyRoute,
    this.interval = const Duration(seconds: 20),
  });

  /// Called when the network appears to have returned.
  final Future<void> Function() onBack;

  /// How "is there any network at all" is answered.
  final Future<bool> Function() probe;

  final Duration interval;

  Timer? _timer;
  bool _lastSeen = true;

  void start() {
    _timer ??= Timer.periodic(interval, (_) => _tick());
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  Future<void> _tick() async {
    final up = await probe();
    // Only the *transition* matters. Firing on every tick while the network is
    // up would turn this into a polling loop, which is exactly the battery
    // cost the architecture rules out.
    if (up && !_lastSeen) {
      await onBack();
    }
    _lastSeen = up;
  }

  static Future<bool> _hasAnyRoute() async {
    try {
      final interfaces = await NetworkInterface.list(
        includeLoopback: false,
        includeLinkLocal: false,
      );
      return interfaces.any((i) => i.addresses.isNotEmpty);
    } catch (_) {
      // If the question cannot be answered, assume yes: a false negative here
      // would stop the worker from ever trying, and trying is cheap.
      return true;
    }
  }
}
