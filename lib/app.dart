import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'core/design.dart';
import 'core/providers.dart';
import 'core/routes.dart';
import 'features/admin/admin.dart';
import 'features/customer/customer.dart';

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
            builder: (context, state) => const ProfileScreen(),
          ),
          GoRoute(
            path: '/product/:id',
            builder:
                (context, state) =>
                    ProductScreen(id: state.pathParameters['id']!),
          ),
          GoRoute(
            path: '/orders/:id',
            builder:
                (context, state) =>
                    OrderScreen(id: state.pathParameters['id']!),
          ),
        ],
      ),
      GoRoute(
        path: BakeryRoutes.admin,
        builder: (context, state) => const AdminScreen(),
      ),
    ],
    errorBuilder:
        (context, state) => Scaffold(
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
    title: bakeryName,
    debugShowCheckedModeBanner: false,
    routerConfig: _router,
    theme: bakeryTheme(Brightness.light),
    darkTheme: bakeryTheme(Brightness.dark),
  );
}
