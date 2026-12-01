import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_bakery/core/models.dart';
import 'package:smart_bakery/core/routes.dart';
import 'package:smart_bakery/features/customer/customer.dart';

import '../integration_test/support/demo_app.dart';

void main() {
  testWidgets(
    'mobile checkout keeps delivery selected and places a cash order',
    (tester) async {
      final repository = await mountDemoApp(tester, size: const Size(390, 844));
      final product = (await repository.products()).firstWhere(
        (entry) => entry.price >= 19900 && entry.stock > 0,
      );
      final zone = (await repository.zones()).firstWhere(
        (entry) => entry.name.contains('Zone A'),
      );

      final scaffold = tester.element(find.byType(Scaffold).first);
      ProviderScope.containerOf(
        scaffold,
      ).read(cartProvider.notifier).add(product);
      await goTo(tester, BakeryRoutes.cart);
      await tapVisible(tester, find.byKey(const ValueKey('cart-checkout')));
      await tapVisible(tester, find.byKey(const ValueKey('checkout-delivery')));
      await tapVisible(tester, find.byKey(const ValueKey('checkout-sign-in')));
      await tapVisible(tester, find.byKey(const ValueKey('demo-customer')));
      expect(repository.currentUser, isNotNull);
      expect(
        tester
            .widget<ChoiceChip>(find.byKey(const ValueKey('checkout-delivery')))
            .selected,
        isTrue,
      );

      await tapVisible(tester, find.text('Add delivery address'));
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Address label'),
        'Home',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'House, street and locality'),
        '27 Bakery Road, Udhna Teen Rasta',
      );
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Contact phone'),
        '9876543210',
      );
      await tapVisible(
        tester,
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(DropdownButtonFormField<String>),
        ),
      );
      await tapVisible(tester, find.text(zone.name).last);
      await tapVisible(tester, find.byKey(const ValueKey('address-save')));
      await tapVisible(tester, find.byKey(const ValueKey('place-order')));

      expect(find.text('Track order'), findsOneWidget);
      expect(find.text(OrderStatus.placed.label), findsWidgets);
      final order = (await repository.watchOrders().first).single;
      expect(order.fulfillment, Fulfillment.delivery);
      expect(order.payment, PaymentMethod.cash);
      expect(order.quote.total, product.price + zone.fee);
      expect(order.address, contains('Udhna Teen Rasta'));
      expect(tester.takeException(), isNull);
    },
  );
}
