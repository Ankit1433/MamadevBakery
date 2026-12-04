import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_bakery/core/models.dart';
import 'package:smart_bakery/core/providers.dart';
import 'package:smart_bakery/core/routes.dart';
import 'package:smart_bakery/features/admin/admin.dart';

import '../integration_test/support/demo_app.dart';

void main() {
  testWidgets('simple mode opens filtered tools and remembers the preference', (
    tester,
  ) async {
    final repository = await mountDemoApp(tester, size: const Size(390, 844));
    await repository.signInDemo(admin: true);
    await goTo(tester, BakeryRoutes.admin);

    await tapVisible(tester, find.byTooltip('Switch to Simple mode'));
    expect(find.byTooltip('Open menu'), findsNothing);
    expect(find.text('New bill'), findsOneWidget);

    await tapVisible(tester, find.byKey(const ValueKey('simple-task-orders')));
    expect(
      tester
          .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Pending'))
          .selected,
      isTrue,
    );

    await tapVisible(tester, find.byTooltip('Back to daily tasks'));
    await tapVisible(tester, find.byKey(const ValueKey('simple-task-sales')));
    expect(
      tester
          .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Today'))
          .selected,
      isTrue,
    );

    await tapVisible(tester, find.byTooltip('Back to daily tasks'));
    await tapVisible(tester, find.byKey(const ValueKey('simple-task-alerts')));
    expect(
      tester
          .widget<FilterChip>(find.widgetWithText(FilterChip, 'Low stock'))
          .selected,
      isTrue,
    );

    await tapVisible(tester, find.byTooltip('Back to daily tasks'));
    await tapVisible(tester, find.byKey(const ValueKey('simple-task-scan')));
    final barcodeInput = find.byType(TextField);
    expect(tester.widget<TextField>(barcodeInput).focusNode?.hasFocus, isTrue);
    await tester.enterText(barcodeInput, 'known barcode');
    await tapVisible(tester, find.byTooltip('Switch to Advanced ERP mode'));
    expect(find.byTooltip('Open menu'), findsOneWidget);
    expect(
      tester.widget<TextField>(barcodeInput).controller?.text,
      'known barcode',
    );

    await tapVisible(tester, find.byTooltip('Switch to Simple mode'));
    await goTo(tester, BakeryRoutes.home);
    await goTo(tester, BakeryRoutes.admin);
    expect(find.text('Simple mode'), findsOneWidget);
    expect(find.byKey(const ValueKey('simple-task-bill')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('simple mode translates large-text shortcuts on a phone', (
    tester,
  ) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final repository = await mountDemoApp(tester, size: const Size(360, 720));
    await repository.signInDemo(admin: true);
    await goTo(tester, BakeryRoutes.admin);
    await tapVisible(tester, find.byTooltip('Switch to Simple mode'));

    await tapVisible(tester, find.byTooltip('Language'));
    await tapVisible(tester, find.text('हिन्दी'));
    expect(find.text('नया बिल'), findsOneWidget);
    expect(find.text('लंबित ग्राहक ऑर्डर'), findsOneWidget);

    await tapVisible(tester, find.byTooltip('भाषा'));
    await tapVisible(tester, find.text('ગુજરાતી'));
    expect(find.text('નવું બિલ'), findsOneWidget);
    expect(find.text('બાકી ગ્રાહક ઓર્ડર'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('cashier shortcuts and advanced menu use the same allow-list', (
    tester,
  ) async {
    final repository = await mountDemoApp(tester, size: const Size(390, 844));
    await tester.pumpWidget(
      ProviderScope(
        key: const ValueKey('cashier-scope'),
        overrides: [
          repositoryProvider.overrideWithValue(repository),
          userProvider.overrideWith(
            (ref) => Stream.value(
              const BakeryUser(
                'cashier-id',
                'cashier@example.invalid',
                staffRole: 'cashier',
                staffCapabilities: {'counter', 'orders', 'returns'},
              ),
            ),
          ),
          adminOrdersProvider.overrideWith((ref) => Stream.value([])),
        ],
        child: const MaterialApp(home: AdminScreen()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('simple-task-bill')), findsOneWidget);
    expect(find.byKey(const ValueKey('simple-task-orders')), findsOneWidget);
    expect(find.byKey(const ValueKey('simple-task-suppliers')), findsNothing);
    expect(find.byKey(const ValueKey('simple-task-sales')), findsNothing);

    await tapVisible(tester, find.byTooltip('Open menu'));
    expect(find.widgetWithText(ListTile, 'Counter billing'), findsOneWidget);
    expect(find.widgetWithText(ListTile, 'Orders'), findsOneWidget);
    expect(find.widgetWithText(ListTile, 'Accounting'), findsNothing);
    expect(find.widgetWithText(ListTile, 'Inventory'), findsNothing);
    expect(find.widgetWithText(ListTile, 'Store settings'), findsNothing);

    await tapVisible(tester, find.widgetWithText(ListTile, 'Overview'));
    await tapVisible(tester, find.byTooltip('Switch to Simple mode'));
    expect(find.byTooltip('Open menu'), findsNothing);
    expect(find.byKey(const ValueKey('simple-task-bill')), findsOneWidget);
    expect(find.byKey(const ValueKey('simple-task-credit')), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
