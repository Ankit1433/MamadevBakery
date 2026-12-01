import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_bakery/app.dart';
import 'package:smart_bakery/core/providers.dart';
import 'package:smart_bakery/core/routes.dart';
import 'package:smart_bakery/data/demo_repository.dart';

Future<DemoBakeryRepository> mountApp(
  WidgetTester tester, {
  required Size size,
  bool customer = false,
}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  SharedPreferences.setMockInitialValues({});
  final repository = DemoBakeryRepository(
    await SharedPreferences.getInstance(),
  );
  if (customer) {
    await repository.signInDemo();
  }
  await tester.pumpWidget(
    ProviderScope(
      overrides: [repositoryProvider.overrideWithValue(repository)],
      child: const SmartBakeryApp(),
    ),
  );
  await tester.pumpAndSettle();
  return repository;
}

Future<void> goTo(WidgetTester tester, String route) async {
  final context = tester.element(find.byType(Scaffold).first);
  GoRouter.of(context).go(route);
  await tester.pumpAndSettle();
}

void main() {
  for (final size in [const Size(390, 844), const Size(1440, 1000)]) {
    testWidgets('catalogue search works at ${size.width.toInt()} px', (
      tester,
    ) async {
      final repository = await mountApp(tester, size: size);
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

  testWidgets('admin offers staff sign-in and then opens the dashboard', (
    tester,
  ) async {
    final repository = await mountApp(tester, size: const Size(1180, 900));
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

  testWidgets('a signed-in customer cannot see the admin dashboard', (
    tester,
  ) async {
    await mountApp(tester, size: const Size(390, 844), customer: true);
    await goTo(tester, BakeryRoutes.admin);

    expect(
      find.text('This account does not have staff access.'),
      findsOneWidget,
    );
    expect(find.text('Today at the bakery'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
