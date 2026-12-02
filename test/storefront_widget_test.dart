import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_bakery/core/models.dart';
import 'package:smart_bakery/core/routes.dart';

import '../integration_test/support/demo_app.dart';
import '../integration_test/support/pickup_flow.dart';

void main() {
  for (final size in [const Size(390, 844), const Size(1440, 1000)]) {
    testWidgets('catalogue search works at ${size.width.toInt()} px', (
      tester,
    ) async {
      final repository = await mountDemoApp(tester, size: size);
      final product = (await repository.products()).firstWhere((entry) {
        return entry.stock > 0;
      });

      await goTo(tester, BakeryRoutes.categories);
      await tester.enterText(
        find.byKey(const ValueKey('catalogue-search')),
        product.name,
      );
      await tester.pumpAndSettle();

      expect(find.text(product.name), findsWidgets);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('desktop navigation is exposed to assistive technology', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      await mountDemoApp(tester, size: const Size(1440, 1000));

      expect(find.bySemanticsLabel('Cart'), findsOneWidget);
      await goTo(tester, BakeryRoutes.categories);
      expect(find.bySemanticsLabel('Cart'), findsOneWidget);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('customers can switch to Gujarati, Hindi and back to English', (
    tester,
  ) async {
    await mountDemoApp(tester, size: const Size(390, 844));
    await goTo(tester, BakeryRoutes.profile);

    for (final (code, heading) in [
      ('gu', 'તમારી પ્રોફાઇલ'),
      ('hi', 'आपकी प्रोफ़ाइल'),
      ('en', 'Your profile'),
    ]) {
      await tapVisible(tester, find.byKey(ValueKey('customer-language-$code')));
      expect(find.text(heading), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('mobile checkout places and tracks a pickup order', (tester) {
    return exercisePickupFlow(tester, size: const Size(390, 844));
  });

  testWidgets('admin offers staff sign-in and then opens the dashboard', (
    tester,
  ) async {
    final repository = await mountDemoApp(tester, size: const Size(1180, 900));
    await goTo(tester, BakeryRoutes.admin);

    expect(
      find.text('Sign in with a staff account to manage the bakery.'),
      findsOneWidget,
    );
    await tester.tap(find.text('Open staff demo'));
    await tester.pumpAndSettle();

    expect(repository.currentUser?.isAdmin, isTrue);
    expect(find.text('Today at the bakery'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('staff accept, prepare and complete a cash pickup order', (
    tester,
  ) async {
    final repository = await mountDemoApp(
      tester,
      size: const Size(1180, 900),
      customer: true,
    );
    final product = (await repository.products()).firstWhere((entry) {
      return entry.stock > 0;
    });
    final order = await repository.placeOrder(
      CheckoutRequest(
        items: {product.id: 1},
        fulfillment: Fulfillment.pickup,
        requestId: 'qa-staff-widget',
      ),
    );
    await goTo(tester, BakeryRoutes.admin);
    await tapVisible(tester, find.text('Open staff demo'));
    await tapVisible(tester, find.text('Orders').first);
    await tapVisible(tester, find.byKey(ValueKey('admin-order-${order.id}')));

    const steps = [
      OrderStatus.confirmed,
      OrderStatus.preparing,
      OrderStatus.packed,
      OrderStatus.readyForPickup,
      OrderStatus.delivered,
    ];
    for (final status in steps) {
      await tapVisible(
        tester,
        find.byKey(ValueKey('admin-status-${status.name}')),
      );
    }
    await tapVisible(tester, find.text('Mark as paid'));
    await tapVisible(tester, find.text('Confirm payment').last);

    final receipt = (await repository.watchOrders(all: true).first).single;
    expect(receipt.status, OrderStatus.delivered);
    expect(receipt.paid, isTrue);
    expect(receipt.history.map((event) => event.status), [
      OrderStatus.placed,
      ...steps,
    ]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a signed-in customer cannot see the admin dashboard', (
    tester,
  ) async {
    await mountDemoApp(tester, size: const Size(390, 844), customer: true);
    await goTo(tester, BakeryRoutes.admin);

    expect(
      find.text('This account does not have staff access.'),
      findsOneWidget,
    );
    expect(find.text('Today at the bakery'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
