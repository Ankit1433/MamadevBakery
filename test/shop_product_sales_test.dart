import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_bakery/core/design.dart';
import 'package:smart_bakery/core/models.dart';
import 'package:smart_bakery/core/providers.dart';
import 'package:smart_bakery/data/demo_repository.dart';
import 'package:smart_bakery/features/admin/admin.dart';

void main() {
  testWidgets('per-product sales reconcile every paise of a coupon', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 1300);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    SharedPreferences.setMockInitialValues({});
    final repository = DemoBakeryRepository(
      await SharedPreferences.getInstance(),
    );
    final order = BakeryOrder(
      id: 'coupon-qa',
      createdAt: DateTime.now(),
      fulfillment: Fulfillment.delivery,
      status: OrderStatus.delivered,
      lines: const [
        OrderLine('bread', 'Fixture bread', 1, 101, unitCost: 20),
        OrderLine('cake', 'Fixture cake', 2, 101, unitCost: 30),
      ],
      quote: const Quote(303, 25, discount: 101),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          repositoryProvider.overrideWithValue(repository),
          userProvider.overrideWith(
            (_) => Stream.value(
              const BakeryUser('staff', 'staff@example.invalid', isAdmin: true),
            ),
          ),
          adminOrdersProvider.overrideWith((_) => Stream.value([order])),
        ],
        child: const MaterialApp(home: AdminScreen()),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Reports').first);
    await tester.pumpAndSettle();

    final bread = find.widgetWithText(ListTile, 'Fixture bread');
    final cake = find.widgetWithText(ListTile, 'Fixture cake');
    expect(
      find.descendant(of: bread, matching: find.text(money(68))),
      findsOneWidget,
    );
    expect(
      find.descendant(of: cake, matching: find.text(money(134))),
      findsOneWidget,
    );
    expect(
      find.descendant(of: bread, matching: find.textContaining(money(48))),
      findsOneWidget,
    );
    expect(
      find.descendant(of: cake, matching: find.textContaining(money(74))),
      findsOneWidget,
    );
    expect(find.text(money(122)), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
