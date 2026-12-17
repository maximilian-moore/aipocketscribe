import 'package:flutter_test/flutter_test.dart';

import 'e2e_scenarios.dart';

/// Host Dart VM entry. Skipped unless the runner passed an origin, so
/// `flutter test` stays offline.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  allowLiveHttp();

  const origin = String.fromEnvironment('PS_E2E_ORIGIN');
  registerE2eScenarios(
    origin: origin,
    skipReason: origin.isEmpty
        ? 'Set --dart-define=PS_E2E_ORIGIN=http://127.0.0.1:<port> or run scripts/run-flutter-e2e.sh'
        : null,
  );
}
