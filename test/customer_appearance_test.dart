import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_bakery/core/routes.dart';
import 'package:smart_bakery/features/customer/appearance.dart';

import '../integration_test/support/demo_app.dart';

void main() {
  testWidgets('the profile applies and remembers the explicit theme', (
    tester,
  ) async {
    await mountDemoApp(tester, size: const Size(390, 844));
    await goTo(tester, BakeryRoutes.profile);
    expect(
      tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
      ThemeMode.system,
    );

    await tapVisible(tester, find.byType(DropdownButton<ThemeMode>));
    await tapVisible(tester, find.text('Dark').last);
    expect(
      tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
      ThemeMode.dark,
    );

    final newSession = ProviderContainer();
    addTearDown(newSession.dispose);
    newSession.read(appearanceProvider);
    await tester.pump();
    expect(newSession.read(appearanceProvider), ThemeMode.dark);
  });
}
