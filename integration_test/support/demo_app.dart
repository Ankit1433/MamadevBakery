import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:smart_bakery/app.dart';
import 'package:smart_bakery/core/providers.dart';
import 'package:smart_bakery/data/demo_repository.dart';

Future<DemoBakeryRepository> mountDemoApp(
  WidgetTester tester, {
  Size? size,
  bool customer = false,
}) async {
  if (size != null) {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
  }
  final previous = SharedPreferencesAsyncPlatform.instance;
  SharedPreferencesAsyncPlatform.instance =
      InMemorySharedPreferencesAsync.empty();
  addTearDown(() => SharedPreferencesAsyncPlatform.instance = previous);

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
  expect(tester.takeException(), isNull);
  if (size != null) {
    expect(
      MediaQuery.sizeOf(tester.element(find.byType(Scaffold).first)),
      size,
    );
  }
  return repository;
}

Future<void> goTo(WidgetTester tester, String route) async {
  final context = tester.element(find.byType(Scaffold).first);
  GoRouter.of(context).go(route);
  await tester.pumpAndSettle();
}

Future<void> tapVisible(WidgetTester tester, Finder target) async {
  expect(target, findsOneWidget);
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pumpAndSettle();
}
