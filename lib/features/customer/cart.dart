import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/routes.dart';
import '../growth/cart_reminders.dart';
import '../growth/group_baskets.dart' deferred as groups;
import '../growth/growth_data.dart';
import 'cart_state.dart';
import 'catalogue.dart';
import 'localization.dart';
import 'widgets.dart';

class CartScreen extends ConsumerWidget {
  const CartScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cart = ref.watch(cartProvider);
    return CustomerPage(
      children: [
        PageHeading(cx(context, 'Your cart')),
        if (cart.isEmpty)
          CustomerNotice(
            icon: Icons.shopping_bag_outlined,
            message: cx(context, 'Your cart is empty'),
            detail: cx(
              context,
              'Add fresh bakes and favourite snacks from the catalogue.',
            ),
            action: FilledButton(
              onPressed: () => context.go(BakeryRoutes.categories),
              child: Text(cx(context, 'Explore products')),
            ),
          )
        else
          ref
              .watch(productsProvider)
              .when(
                data: (products) =>
                    _CartContents(cart: cart, products: products),
                loading: CustomerLoading.new,
                error: (error, _) => CustomerError(
                  error,
                  retry: () => ref.invalidate(productsProvider),
                ),
              ),
        _DeferredGroupBaskets(cart: cart),
        const GrowthCartReminderSettings(),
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
            cx(context, 'Order summary'),
            style: Theme.of(
              context,
            ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 14),
          SummaryLine(
            cx(context, 'Items subtotal'),
            money(subtotal),
            strong: true,
          ),
          const SizedBox(height: 7),
          SummaryLine(cx(context, 'Store pickup'), cx(context, 'Free')),
          const SizedBox(height: 7),
          SummaryLine(
            cx(context, 'Home delivery'),
            cx(context, 'Based on area'),
          ),
          if (!valid) ...[
            const SizedBox(height: 12),
            Text(
              cx(context, 'Adjust unavailable items to continue.'),
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ],
          const SizedBox(height: 16),
          FilledButton.icon(
            key: const ValueKey('cart-checkout'),
            onPressed: valid ? () => context.push(BakeryRoutes.checkout) : null,
            icon: const Icon(Icons.arrow_forward),
            iconAlignment: IconAlignment.end,
            label: Text(cx(context, 'Continue to checkout')),
          ),
        ],
      ),
    );
    final addOns = products
        .where((product) => product.stock > 0 && !cart.containsKey(product.id))
        .take(4)
        .toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayoutBuilder(
          builder: (context, constraints) =>
              customerTextAdjustedWidth(context, constraints.maxWidth) >= 720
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
          PageHeading(cx(context, 'Add a little something')),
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
    final photo = SizedBox(
      height: 64,
      width: 64,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: BakeryPhoto(item?.image ?? ''),
      ),
    );
    final description = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          item?.name ?? cx(context, 'Unavailable product'),
          style: const TextStyle(fontWeight: FontWeight.w800),
        ),
        if (item != null)
          Text(
            cx(context, '{price} each', {'price': money(item.price)}),
            style: TextStyle(color: mutedColor(context)),
          ),
        if (unavailable || shortStock)
          Text(
            unavailable
                ? cx(context, 'Currently unavailable')
                : cx(context, 'Only {count} available', {'count': item.stock}),
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
      ],
    );
    final quantityControl = unavailable
        ? null
        : QuantityControl(
            productName: item.name,
            quantity: quantity,
            onRemove: () => controller.setQuantity(item, quantity - 1),
            onAdd: quantity >= orderableQuantity(item)
                ? null
                : () => controller.add(item),
          );
    final total = item == null
        ? null
        : Text(
            money(item.price * quantity),
            style: const TextStyle(fontWeight: FontWeight.w800),
          );
    final remove = IconButton(
      tooltip: item == null
          ? cx(context, 'Remove item')
          : cx(context, 'Remove {product} from cart', {'product': item.name}),
      onPressed: onRemove,
      icon: const Icon(Icons.close, size: 19),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final narrow =
              customerTextAdjustedWidth(context, constraints.maxWidth) < 330;
          const gap = SizedBox(width: 12);
          if (narrow) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    photo,
                    gap,
                    Expanded(child: description),
                  ],
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 10,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [?quantityControl, ?total, remove],
                ),
              ],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              photo,
              gap,
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    description,
                    if (quantityControl != null) ...[
                      const SizedBox(height: 5),
                      quantityControl,
                    ],
                  ],
                ),
              ),
              gap,
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: constraints.maxWidth * 0.3,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [?total, remove],
                ),
              ),
            ],
          );
        },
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
    crossAxisAlignment: CrossAxisAlignment.start,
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
      Flexible(
        child: Text(
          value,
          textAlign: TextAlign.end,
          style: TextStyle(
            color: strong ? null : mutedColor(context),
            fontWeight: strong ? FontWeight.w800 : FontWeight.w600,
          ),
        ),
      ),
    ],
  );
}

class _DeferredGroupBaskets extends ConsumerWidget {
  const _DeferredGroupBaskets({required this.cart});
  final Map<String, int> cart;
  static Future<void>? _loading;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final flags = ref.watch(growthFlagsProvider).valueOrNull;
    final user = ref.watch(userProvider).valueOrNull;
    if (flags?.supports('growth_group_baskets') != true ||
        user == null ||
        user.isAdmin) {
      return const SizedBox.shrink();
    }
    return FutureBuilder(
      future: _loading ??= groups.loadLibrary(),
      builder: (context, snapshot) =>
          snapshot.connectionState == ConnectionState.done && !snapshot.hasError
          ? groups.SocietyGroupBaskets(cart: cart)
          : const SizedBox.shrink(),
    );
  }
}
