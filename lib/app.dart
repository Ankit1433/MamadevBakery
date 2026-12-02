import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'core/design.dart';
import 'core/locale_delegates.dart';
import 'core/providers.dart';
import 'core/routes.dart';
import 'admin_entry.dart' deferred as admin;
import 'features/customer/customer.dart';
import 'features/customer/localization.dart';
import 'features/growth/customer_panel.dart';
import 'features/payments/payment_actions.dart';

class SmartBakeryApp extends ConsumerStatefulWidget {
  const SmartBakeryApp({super.key});

  @override
  ConsumerState<SmartBakeryApp> createState() => _SmartBakeryAppState();
}

class _SmartBakeryAppState extends ConsumerState<SmartBakeryApp> {
  late final GoRouter _router = GoRouter(
    routes: [
      ShellRoute(
        builder: (context, state, child) => CustomerShell(child: child),
        routes: [
          GoRoute(
            path: BakeryRoutes.home,
            builder: (context, state) => const HomeScreen(),
          ),
          GoRoute(
            path: BakeryRoutes.categories,
            builder: (context, state) => const CategoriesScreen(),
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
                const ProfileScreen(growthPanel: GrowthCustomerPanel()),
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
        builder: (context, state) => const _AdminRoute(),
      ),
    ],
    errorBuilder: (context, state) => Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'This page is unavailable',
              style: Theme.of(context).textTheme.headlineSmall,
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: () => context.go(BakeryRoutes.home),
              child: const Text('Back to the bakery'),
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
  );
}

class _AdminRoute extends StatefulWidget {
  const _AdminRoute();

  @override
  State<_AdminRoute> createState() => _AdminRouteState();
}

class _AdminRouteState extends State<_AdminRoute> {
  late Future<void> _load = admin.loadLibrary();

  @override
  Widget build(BuildContext context) => FutureBuilder<void>(
    future: _load,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return Scaffold(
          body: Center(
            child: FilledButton(
              onPressed: () => setState(() => _load = admin.loadLibrary()),
              child: const Text('Retry opening staff tools'),
            ),
          ),
        );
      }
      if (snapshot.connectionState == ConnectionState.done) {
        return admin.buildAdminEntry();
      }
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    },
  );
}
