import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_bakery/core/routes.dart';

import '../integration_test/support/demo_app.dart';

void main() {
  testWidgets('a tablet profile supports large text and saved addresses', (
    tester,
  ) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final semantics = tester.ensureSemantics();
    try {
      final repository = await mountDemoApp(
        tester,
        size: const Size(768, 1024),
      );
      await goTo(tester, BakeryRoutes.profile);
      await tapVisible(tester, find.byKey(const ValueKey('demo-customer')));

      expect(repository.currentUser, isNotNull);
      expect(find.bySemanticsLabel('Add address'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('delete-customer-account')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    } finally {
      semantics.dispose();
    }
  });
}
