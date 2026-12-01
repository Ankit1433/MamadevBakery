import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_bakery/app.dart';
import 'package:smart_bakery/core/models.dart';
import 'package:smart_bakery/core/providers.dart';
import 'package:smart_bakery/core/routes.dart';
import 'package:smart_bakery/data/demo_repository.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('sign in, find a product, place and track a pickup order', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final repository = DemoBakeryRepository(
      await SharedPreferences.getInstance(),
    );
    final product = (await repository.products()).firstWhere((entry) {
      return entry.stock > 0;
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [repositoryProvider.overrideWithValue(repository)],
        child: const SmartBakeryApp(),
      ),
    );
    await tester.pumpAndSettle();

    final router = GoRouter.of(tester.element(find.byType(Scaffold).first));
    router.go(BakeryRoutes.profile);
    await tester.pumpAndSettle();
    await _tapVisible(tester, find.byKey(const ValueKey('demo-customer')));
    expect(repository.currentUser?.isAdmin, isFalse);

    router.go(BakeryRoutes.categories);
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('catalogue-search')),
      product.name,
    );
    await tester.pumpAndSettle();
    await _tapVisible(
      tester,
      find.byKey(ValueKey('add-product-${product.id}')),
    );

    router.go(BakeryRoutes.cart);
    await tester.pumpAndSettle();
    expect(find.text(product.name), findsWidgets);
    await _tapVisible(tester, find.byKey(const ValueKey('cart-checkout')));
    await _tapVisible(tester, find.byKey(const ValueKey('checkout-pickup')));
    await _tapVisible(tester, find.byKey(const ValueKey('place-order')));

    expect(find.text('Track order'), findsOneWidget);
    expect(find.text(OrderStatus.placed.label), findsWidgets);
    final order = (await repository.watchOrders().first).single;
    expect(order.fulfillment, Fulfillment.pickup);
    expect(order.lines.single.productId, product.id);
    expect(order.quote.total, product.price);
  });
}

Future<void> _tapVisible(WidgetTester tester, Finder target) async {
  expect(target, findsOneWidget);
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pumpAndSettle();
}
