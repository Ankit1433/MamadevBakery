import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import '../test/support/pickup_flow.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('sign in, find a product, place and track a pickup order', (
    tester,
  ) {
    return exercisePickupFlow(tester);
  });
}
