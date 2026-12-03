import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'core/design.dart';
import 'core/locale_delegates.dart';
import 'core/providers.dart';
import 'core/routes.dart';
import 'admin_entry.dart'
    if (dart.library.js_interop) 'admin_entry_web.dart'
    as admin;
import 'features/customer/customer.dart';
import 'features/customer/appearance.dart';
import 'features/customer/localization.dart';
import 'features/growth/customer_panel.dart' deferred as growth;
import 'features/growth/growth_views.dart';
import 'features/payments/payment_actions.dart';
import 'features/updates/github_android_updates.dart';

class SmartBakeryApp extends ConsumerStatefulWidget {
  const SmartBakeryApp({super.key});

  @override
  ConsumerState<SmartBakeryApp> createState() => _SmartBakeryAppState();
}

class _SmartBakeryAppState extends ConsumerState<SmartBakeryApp> {
  final _androidUpdates = GitHubAndroidUpdates();

  late final GoRouter _router = GoRouter(
    routes: [
      ShellRoute(
        builder: (context, state, child) => CustomerShell(child: child),
        routes: [
          GoRoute(
            path: BakeryRoutes.home,
            builder: (context, state) => githubAndroidUpdatesEnabled
                ? AndroidUpdatePrompt(
                    check: _androidUpdates.checkOnce,
                    child: const HomeScreen(),
                  )
                : const HomeScreen(),
          ),
          GoRoute(
            path: BakeryRoutes.categories,
            builder: (context, state) => const CategoriesScreen(),
          ),
          GoRoute(
            path: '/offers',
            builder: (context, state) => GrowthCampaignView(
              campaignId: state.uri.queryParameters['campaign'],
            ),
          ),
          GoRoute(
            path: BakeryRoutes.cart,
            builder: (context, state) => const CartScreen(),
          ),
          GoRoute(
            path: BakeryRoutes.checkout,
            builder: (context, state) => const CheckoutScreen(),
          ),
          GoRoute(
            path: BakeryRoutes.orders,
            builder: (context, state) => const OrdersScreen(),
          ),
          GoRoute(
            path: BakeryRoutes.profile,
            builder: (context, state) =>
                const ProfileScreen(growthPanel: _GrowthProfile()),
          ),
          GoRoute(
            path: '/product/:id',
            builder: (context, state) =>
                ProductScreen(id: state.pathParameters['id']!),
          ),
          GoRoute(
            path: '/orders/:id',
            builder: (context, state) => OrderScreen(
              id: state.pathParameters['id']!,
              onlinePaymentAction: (order) =>
                  ResumeOnlinePaymentButton(order: order),
            ),
          ),
        ],
      ),
      GoRoute(
        path: BakeryRoutes.admin,
        builder: (context, state) => admin.buildAdminRoute(),
      ),
    ],
    errorBuilder: (context, state) => Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              cx(context, 'This page is unavailable'),
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: () => context.go(BakeryRoutes.home),
              child: Text(cx(context, 'Back to the bakery')),
            ),
          ],
        ),
      ),
    ),
  );

  @override
  void dispose() {
    _router.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp.router(
    title: ref.watch(storeNameProvider),
    debugShowCheckedModeBanner: false,
    routerConfig: _router,
    locale: ref.watch(customerLocaleProvider),
    supportedLocales: customerLocales,
    localizationsDelegates: bakeryLocaleDelegates,
    theme: bakeryTheme(Brightness.light),
    darkTheme: bakeryTheme(Brightness.dark),
    themeMode: ref.watch(appearanceProvider),
  );
}

class _GrowthProfile extends StatefulWidget {
  const _GrowthProfile();

  @override
  State<_GrowthProfile> createState() => _GrowthProfileState();
}

class _GrowthProfileState extends State<_GrowthProfile> {
  late Future<void> _load = growth.loadLibrary();

  @override
  Widget build(BuildContext context) => FutureBuilder<void>(
    future: _load,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return TextButton(
          onPressed: () => setState(() => _load = growth.loadLibrary()),
          child: Text(cx(context, 'Retry loading offers and rewards')),
        );
      }
      if (snapshot.connectionState == ConnectionState.done) {
        return growth.GrowthCustomerPanel();
      }
      return const SizedBox.shrink();
    },
  );
}
