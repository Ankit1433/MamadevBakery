import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_bakery/app.dart';
import 'package:smart_bakery/core/providers.dart';
import 'package:smart_bakery/core/routes.dart';
import 'package:smart_bakery/features/growth/growth_data.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../integration_test/support/demo_app.dart';

void main() {
  testWidgets('shop setup links to working staff tools and remembers review', (
    tester,
  ) async {
    final repository = await mountDemoApp(tester, size: const Size(390, 844));
    await repository.signInDemo(admin: true);
    await goTo(tester, BakeryRoutes.admin);

    expect(find.text('Start a counter sale'), findsOneWidget);
    await tapVisible(tester, find.text('Shop setup'));
    await tapVisible(
      tester,
      find.widgetWithText(CheckboxListTile, 'Review shop details'),
    );
    expect(find.text('1 / 5 steps reviewed'), findsOneWidget);

    await tapVisible(tester, find.widgetWithText(TextButton, 'Store settings'));
    expect(
      find.text('Connect a Supabase bakery to use this tool.'),
      findsOneWidget,
    );

    await tapVisible(tester, find.byTooltip('Open menu'));
    await tapVisible(tester, find.widgetWithText(ListTile, 'Overview'));
    expect(find.text('1 / 5 steps reviewed'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('staff can switch between Hindi and Gujarati on a small screen', (
    tester,
  ) async {
    final repository = await mountDemoApp(tester, size: const Size(360, 720));
    await repository.signInDemo(admin: true);
    await goTo(tester, BakeryRoutes.admin);

    await tapVisible(tester, find.byTooltip('Language'));
    await tapVisible(tester, find.text('हिन्दी'));
    expect(find.text('दुकान की शुरुआती सेटिंग'), findsOneWidget);
    expect(find.text('काउंटर बिक्री शुरू करें'), findsOneWidget);

    await tapVisible(tester, find.byTooltip('भाषा'));
    await tapVisible(tester, find.text('ગુજરાતી'));
    expect(find.text('દુકાનની શરૂઆત'), findsOneWidget);
    expect(find.text('કાઉન્ટર વેચાણ શરૂ કરો'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('storefront shows delayed and failed connectivity and retries', (
    tester,
  ) async {
    final repository = await mountDemoApp(tester, size: const Size(390, 844));
    final firstAttempt = Completer<StorefrontSettings>();
    var attempts = 0;
    await tester.pumpWidget(
      ProviderScope(
        key: const ValueKey('connection-test'),
        overrides: [
          repositoryProvider.overrideWithValue(repository),
          connectedClientProvider.overrideWithValue(_ConnectionOnlyClient()),
          growthFlagsProvider.overrideWith((ref) => const GrowthFlags()),
          storefrontProvider.overrideWith(
            (ref) async => ++attempts == 1
                ? firstAttempt.future
                : const StorefrontSettings(),
          ),
        ],
        child: const SmartBakeryApp(),
      ),
    );

    const slow = 'The bakery is taking longer than usual to respond.';
    const failed =
        'Could not reach the bakery. Check your connection and retry.';
    expect(find.text(slow), findsNothing);
    await tester.pump(const Duration(seconds: 3));
    expect(find.text(slow), findsOneWidget);

    firstAttempt.completeError(TimeoutException('disposable test fault'));
    await tester.pumpAndSettle();
    expect(find.text(slow), findsNothing);
    expect(find.text(failed), findsOneWidget);

    await tapVisible(tester, find.widgetWithText(TextButton, 'Try again'));
    expect(attempts, 2);
    expect(find.text(failed), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

// The banner reads only the provider's connection state. An unexpected call
// into the client should fail the fixture instead of contacting the network.
class _ConnectionOnlyClient implements SupabaseClient {
  @override
  dynamic noSuchMethod(Invocation invocation) => throw UnsupportedError(
    'The connection fixture does not use the Supabase client.',
  );
}
