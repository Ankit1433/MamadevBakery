import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/routes.dart';
import 'catalogue.dart';
import 'widgets.dart';

final cartProvider = StateNotifierProvider<CartController, Map<String, int>>(
  (ref) => CartController(),
);

class CartController extends StateNotifier<Map<String, int>> {
  CartController({SharedPreferencesAsync? preferences})
    : _preferences = preferences ?? SharedPreferencesAsync(),
      super(const {}) {
    unawaited(_restore());
  }

  static const _storageKey = 'bakery.customer.cart';
  final SharedPreferencesAsync _preferences;
  Future<void> _writes = Future.value();
  bool _changed = false;

  Future<void> _restore() async {
    try {
      final stored = await _preferences.getString(_storageKey);
      if (stored == null || !mounted || _changed) return;
      final decoded = jsonDecode(stored);
      if (decoded is! Map<String, dynamic>) return;
      state = Map.unmodifiable({
        for (final entry in decoded.entries)
          if (entry.value is int && entry.value > 0 && entry.value <= 99)
            entry.key: entry.value as int,
      });
    } catch (_) {
      // The cart still works in memory if local storage is unavailable.
    }
  }

  void _replace(Map<String, int> next) {
    _changed = true;
    state = Map.unmodifiable(next);
    final encoded = jsonEncode(next);
    _writes = _writes.then((_) async {
      try {
        await _preferences.setString(_storageKey, encoded);
      } catch (_) {
        // Keep the in-memory cart usable if local storage fails.
      }
    });
  }

  void add(Product product, {int quantity = 1}) {
    if (quantity <= 0 || !product.active) return;
    final current = state[product.id] ?? 0;
    if (current >= product.stock) return;
    setQuantity(product, current + quantity);
  }

  void setQuantity(Product product, int next) {
    final maximum = product.active ? product.stock.clamp(0, 99) : 0;
    final quantity = next.clamp(0, maximum);
    _replace(
      {...state, product.id: quantity}..removeWhere((_, value) => value == 0),
    );
  }

  void remove(String id) => _replace({...state}..remove(id));

  void clear() => _replace({});

  void removeOrderedItems(Map<String, int> items) {
    _replace(
      {
        for (final entry in state.entries)
          entry.key: entry.value - (items[entry.key] ?? 0),
      }..removeWhere((_, quantity) => quantity <= 0),
    );
  }

  int repeat(List<OrderLine> lines, List<Product> products) {
    final byId = {for (final product in products) product.id: product};
    final next = {...state};
    var omitted = 0;
    for (final line in lines) {
      final product = byId[line.productId];
      if (product == null || !product.active || product.stock <= 0) {
        omitted += line.quantity;
        continue;
      }
      final current = next[line.productId] ?? 0;
      final remaining = (product.stock.clamp(0, 99) - current).clamp(0, 99);
      final added = line.quantity.clamp(0, remaining);
      if (added > 0) next[line.productId] = current + added;
      omitted += line.quantity - added;
    }
    _replace(next);
    return omitted;
  }
}

class CartScreen extends ConsumerWidget {
  const CartScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cart = ref.watch(cartProvider);
    return CustomerPage(
      children: [
        const PageHeading('Your cart'),
        if (cart.isEmpty)
          CustomerNotice(
            icon: Icons.shopping_bag_outlined,
            message: 'Your cart is empty',
            detail: 'Add fresh bakes and favourite snacks from the catalogue.',
            action: FilledButton(
              onPressed: () => context.go(BakeryRoutes.categories),
              child: const Text('Explore products'),
            ),
          )
        else
          ref
              .watch(productsProvider)
              .when(
                data:
                    (products) => _CartContents(cart: cart, products: products),
                loading: CustomerLoading.new,
                error:
                    (error, _) => CustomerError(
                      error,
                      retry: () => ref.invalidate(productsProvider),
                    ),
              ),
      ],
    );
  }
}

class _CartContents extends ConsumerWidget {
  const _CartContents({required this.cart, required this.products});
  final Map<String, int> cart;
  final List<Product> products;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final byId = {for (final product in products) product.id: product};
    final controller = ref.read(cartProvider.notifier);
    var subtotal = 0;
    var valid = true;
    for (final entry in cart.entries) {
      final product = byId[entry.key];
      if (product != null) subtotal += product.price * entry.value;
      if (product == null || entry.value > product.stock) valid = false;
    }
    final items = BakeryPanel(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 3),
      child: Column(
        children: [
          for (final entry in cart.entries) ...[
            if (entry.key != cart.keys.first)
              Divider(height: 1, color: borderColor(context)),
            _CartItem(
              product: byId[entry.key],
              quantity: entry.value,
              onRemove: () => controller.remove(entry.key),
            ),
          ],
        ],
      ),
    );
    final summary = BakeryPanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Order summary',
            style: Theme.of(
              context,
            ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 14),
          SummaryLine('Items subtotal', money(subtotal), strong: true),
          const SizedBox(height: 7),
          const SummaryLine('Store pickup', 'Free'),
          const SizedBox(height: 7),
          const SummaryLine('Home delivery', 'Based on area'),
          if (!valid) ...[
            const SizedBox(height: 12),
            Text(
              'Adjust unavailable items to continue.',
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
          const SizedBox(height: 16),
          FilledButton.icon(
            key: const ValueKey('cart-checkout'),
            onPressed: valid ? () => context.push(BakeryRoutes.checkout) : null,
            icon: const Icon(Icons.arrow_forward),
            iconAlignment: IconAlignment.end,
            label: const Text('Continue to checkout'),
          ),
        ],
      ),
    );
    final addOns =
        products
            .where(
              (product) => product.stock > 0 && !cart.containsKey(product.id),
            )
            .take(4)
            .toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayoutBuilder(
          builder:
              (context, constraints) =>
                  constraints.maxWidth >= 720
                      ? Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(flex: 6, child: items),
                          const SizedBox(width: 20),
                          Expanded(flex: 4, child: summary),
                        ],
                      )
                      : Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [items, const SizedBox(height: 14), summary],
                      ),
        ),
        if (addOns.isNotEmpty) ...[
          const SizedBox(height: 26),
          const PageHeading('Add a little something'),
          ProductGrid(products: addOns),
        ],
      ],
    );
  }
}

class _CartItem extends ConsumerWidget {
  const _CartItem({
    required this.product,
    required this.quantity,
    required this.onRemove,
  });
  final Product? product;
  final int quantity;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final item = product;
    final controller = ref.read(cartProvider.notifier);
    final unavailable = item == null || item.stock <= 0;
    final shortStock = !unavailable && quantity > item.stock;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            height: 64,
            width: 64,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: BakeryPhoto(item?.image ?? ''),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item?.name ?? 'Unavailable product',
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
                if (item != null)
                  Text(
                    '${money(item.price)} each',
                    style: TextStyle(color: mutedColor(context)),
                  ),
                if (unavailable || shortStock)
                  Text(
                    unavailable
                        ? 'Currently unavailable'
                        : 'Only ${item.stock} available',
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                if (item != null && !unavailable) ...[
                  const SizedBox(height: 5),
                  QuantityControl(
                    compact: true,
                    quantity: quantity,
                    onRemove: () => controller.setQuantity(item, quantity - 1),
                    onAdd:
                        quantity >= item.stock
                            ? null
                            : () => controller.add(item),
                  ),
                ],
              ],
            ),
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              if (item != null)
                Text(
                  money(item.price * quantity),
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
              IconButton(
                tooltip: 'Remove item',
                onPressed: onRemove,
                icon: const Icon(Icons.close, size: 19),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class SummaryLine extends StatelessWidget {
  const SummaryLine(this.label, this.value, {super.key, this.strong = false});
  final String label, value;
  final bool strong;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Expanded(
        child: Text(
          label,
          style: TextStyle(
            fontWeight: strong ? FontWeight.w800 : FontWeight.w500,
          ),
        ),
      ),
      const SizedBox(width: 12),
      Text(
        value,
        style: TextStyle(
          color: strong ? null : mutedColor(context),
          fontWeight: strong ? FontWeight.w800 : FontWeight.w600,
        ),
      ),
    ],
  );
}
