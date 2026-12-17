import 'package:integration_test/integration_test.dart';

import '../test/e2e/e2e_scenarios.dart';

/// Device, simulator, and emulator entry. The origin comes from
/// `--dart-define=PS_E2E_ORIGIN=...`.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const origin = String.fromEnvironment('PS_E2E_ORIGIN');
  registerE2eScenarios(origin: origin);
}
