import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:smart_bakery/core/routes.dart';

import 'support/delivery_flow.dart';
import 'support/demo_app.dart';
import 'support/pickup_flow.dart';
import 'support/staff_pickup_flow.dart';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const capture = kIsWeb && bool.fromEnvironment('BAKERY_QA_CAPTURE_DEMO');

  Future<void> withEvidence(String name, Future<void> Function() test) async {
    try {
      await test();
    } catch (_) {
      if (capture) {
        try {
          await binding.takeScreenshot('$name-failure');
        } catch (_) {
          // Preserve the test failure if Chromium cannot capture its page.
        }
      }
      rethrow;
    }
    if (capture) await binding.takeScreenshot(name);
  }

  testWidgets('sign in, find a product, place and track a pickup order', (
    tester,
  ) {
    return withEvidence('pickup-order', () => exercisePickupFlow(tester));
  });
  testWidgets('sign in during checkout and pay cash on delivery', (tester) {
    return exerciseDeliveryFlow(tester);
  });
  testWidgets('staff fulfill and settle a cash pickup order', (tester) {
    return withEvidence('staff-pickup', () => exerciseStaffPickupFlow(tester));
  });
  testWidgets(
    'profile language switches and storefront navigation remains usable',
    (tester) async {
      await mountDemoApp(tester);
      await goTo(tester, BakeryRoutes.profile);
      for (final (code, heading) in [
        ('gu', 'તમારી પ્રોફાઇલ'),
        ('hi', 'आपकी प्रोफ़ाइल'),
        ('en', 'Your profile'),
      ]) {
        await withEvidence('profile-$code', () async {
          await tapVisible(
            tester,
            find.byKey(ValueKey('customer-language-$code')),
          );
          expect(find.text(heading), findsOneWidget);
          expect(tester.takeException(), isNull);
        });
      }
      await goTo(tester, BakeryRoutes.categories);
      expect(find.byKey(const ValueKey('catalogue-search')), findsOneWidget);
    },
  );
}
