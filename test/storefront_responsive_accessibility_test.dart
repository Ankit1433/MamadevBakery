import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_bakery/app.dart';
import 'package:smart_bakery/core/models.dart';
import 'package:smart_bakery/core/providers.dart';
import 'package:smart_bakery/core/routes.dart';
import 'package:smart_bakery/features/customer/shell.dart';

import '../integration_test/support/demo_app.dart';

void main() {
  testWidgets('long store details leave desktop search and cart usable', (
    tester,
  ) async {
    final repository = await mountDemoApp(tester, size: const Size(1024, 900));
    await tester.pumpWidget(
      ProviderScope(
        key: const ValueKey('long-store-details'),
        overrides: [
          repositoryProvider.overrideWithValue(repository),
          storeNameProvider.overrideWithValue('Mamadev Family Bakery and Café'),
          storeAddressProvider.overrideWithValue(
            'Udhna Teen Rasta, across from the Central Bus Depot, '
            'opposite the main gate, beside the neighbourhood park, Surat',
          ),
        ],
        child: const SmartBakeryApp(),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.bySemanticsLabel('Cart'), findsOneWidget);
    expect(find.byType(SearchField), findsOneWidget);
  });

  testWidgets('small phone at 2× text can adjust the cart', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    final repository = await mountDemoApp(tester, size: const Size(320, 720));
    final item = (await repository.products()).firstWhere(
      (item) => item.stock > 1,
    );
    await goTo(tester, catalogueLocation(query: item.name));
    expect(find.bySemanticsLabel('Add ${item.name} to cart'), findsOneWidget);
    await tapVisible(tester, find.byKey(ValueKey('add-product-${item.id}')));
    await goTo(tester, BakeryRoutes.cart);

    final increase = find.byTooltip('Increase quantity of ${item.name}');
    expect(tester.getSize(increase).shortestSide, greaterThanOrEqualTo(48));
    await tapVisible(tester, increase);
    expect(find.bySemanticsLabel('Quantity 2'), findsOneWidget);
    expect(Theme.of(tester.element(increase)).brightness, Brightness.dark);
    expect(tester.takeException(), isNull);
  });

  testWidgets('clear search keeps the selected category at tablet width', (
    tester,
  ) async {
    final repository = await mountDemoApp(tester, size: const Size(768, 1000));
    final item = (await repository.products()).first;
    await goTo(
      tester,
      catalogueLocation(query: 'zzzz', category: item.categoryId),
    );
    expect(find.text('No products found'), findsOneWidget);

    await tapVisible(tester, find.byTooltip('Clear search'));
    expect(find.byKey(ValueKey('add-product-${item.id}')), findsOneWidget);
    expect(find.text('No products found'), findsNothing);
    expect(
      find.widgetWithText(ChoiceChip, 'All products').evaluate().single.widget,
      isA<ChoiceChip>().having((chip) => chip.selected, 'selected', isFalse),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('small staff dashboard fits sales data at 2× text', (
    tester,
  ) async {
    final repository = await mountDemoApp(tester, size: const Size(360, 720));
    await repository.signInDemo(admin: true);
    final product = (await repository.products()).firstWhere(
      (item) => item.stock > 0,
    );
    await repository.placeOrder(
      CheckoutRequest(
        items: {product.id: 1},
        fulfillment: Fulfillment.counter,
        requestId: 'qa-staff-dashboard-large-text',
      ),
    );
    await goTo(tester, BakeryRoutes.admin);
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();

    expect(find.text('Today at the bakery'), findsOneWidget);
    expect(find.text(product.name), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}
