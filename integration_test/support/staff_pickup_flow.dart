import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_bakery/core/models.dart';
import 'package:smart_bakery/core/routes.dart';

import 'demo_app.dart';

Future<void> exerciseStaffPickupFlow(WidgetTester tester, {Size? size}) async {
  final repository = await mountDemoApp(tester, size: size, customer: true);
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
}
