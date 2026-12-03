import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'support/delivery_flow.dart';
import 'support/pickup_flow.dart';
import 'support/staff_pickup_flow.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('sign in, find a product, place and track a pickup order', (
    tester,
  ) {
    return exercisePickupFlow(tester);
  });
  testWidgets('sign in during checkout and pay cash on delivery', (tester) {
    return exerciseDeliveryFlow(tester);
  });
  testWidgets('staff fulfill and settle a cash pickup order', (tester) {
    return exerciseStaffPickupFlow(tester);
  });
}
