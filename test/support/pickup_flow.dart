import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_bakery/core/models.dart';
import 'package:smart_bakery/core/routes.dart';

import 'demo_app.dart';

Future<void> exercisePickupFlow(WidgetTester tester, {Size? size}) async {
  final repository = await mountDemoApp(tester, size: size);
  final product = (await repository.products()).firstWhere((entry) {
    return entry.stock > 0;
  });

  await goTo(tester, BakeryRoutes.profile);
  await tapVisible(tester, find.byKey(const ValueKey('demo-customer')));
  expect(repository.currentUser?.isAdmin, isFalse);

  await goTo(tester, BakeryRoutes.categories);
  await tester.enterText(
    find.byKey(const ValueKey('catalogue-search')),
    product.name,
  );
  await tester.pumpAndSettle();
  await tapVisible(tester, find.byKey(ValueKey('add-product-${product.id}')));

  await goTo(tester, BakeryRoutes.cart);
  expect(find.text(product.name), findsWidgets);
  await tapVisible(tester, find.byKey(const ValueKey('cart-checkout')));
  await tapVisible(tester, find.byKey(const ValueKey('checkout-pickup')));
  await tapVisible(tester, find.byKey(const ValueKey('place-order')));

  expect(find.text('Track order'), findsOneWidget);
  expect(find.text(OrderStatus.placed.label), findsWidgets);
  final order = (await repository.watchOrders().first).single;
  expect(order.fulfillment, Fulfillment.pickup);
  expect(order.lines.single.productId, product.id);
  expect(order.quote.total, product.price);
}
