import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/routes.dart';
import 'addresses.dart';
import 'cart.dart';
import 'cart_state.dart';
import 'widgets.dart';

const _couponsEnabled = bool.fromEnvironment('ENABLE_COUPONS');

class CheckoutScreen extends ConsumerStatefulWidget {
  const CheckoutScreen({super.key});

  @override
  ConsumerState<CheckoutScreen> createState() => _CheckoutScreenState();
}

class _CheckoutScreenState extends ConsumerState<CheckoutScreen> {
  final _instructions = TextEditingController();
  final _coupon = TextEditingController();
  Fulfillment _fulfillment = Fulfillment.pickup;
  String? _selectedAddressId;
  String _slot = '';
  String _appliedCoupon = '';
  String? _quoteSignature;
  String? _requestSignature;
  String? _requestId;
  Future<Quote>? _quote;
  bool _placing = false;
  String? _placementError;

  @override
  void dispose() {
    _instructions.dispose();
    _coupon.dispose();
    super.dispose();
  }

  Future<void> _addAddress() async {
    final address = await editCustomerAddress(context);
    if (address != null && mounted) {
      setState(() => _selectedAddressId = address.id);
    }
  }

  CheckoutRequest _request(
    Map<String, int> cart,
    Address? address, {
    String requestId = '',
  }) => CheckoutRequest(
    items: Map.unmodifiable(cart),
    fulfillment: _fulfillment,
    requestId: requestId,
    address: address,
    instructions: _instructions.text.trim(),
    slot: _fulfillment == Fulfillment.delivery ? _slot : '',
    coupon: _appliedCoupon,
  );

  String _signature(
    CheckoutRequest request,
    BakeryUser user, {
    bool placement = false,
  }) {
    final orderedKeys = request.items.keys.toList()..sort();
    return jsonEncode([
      user.id,
      request.fulfillment.name,
      request.address?.id,
      request.address?.line,
      request.address?.zoneId,
      request.address?.phone,
      request.slot,
      request.coupon,
      for (final key in orderedKeys) [key, request.items[key]],
      if (placement) request.instructions,
    ]);
  }

  Future<void> _place(CheckoutRequest details, BakeryUser user) async {
    if (_placing) return;
    final current = _request(details.items, details.address);
    final signature = _signature(current, user, placement: true);
    if (_requestSignature != signature) {
      _requestSignature = signature;
      _requestId = customerRequestId();
    }
    final request = _request(
      details.items,
      details.address,
      requestId: _requestId!,
    );
    final repository = ref.read(repositoryProvider);
    final cartController = ref.read(cartProvider.notifier);
    setState(() {
      _placing = true;
      _placementError = null;
    });
    try {
      final order = await repository.placeOrder(request);
      cartController.removeOrderedItems(request.items);
      if (!mounted) return;
      ref.invalidate(productsProvider);
      ref.invalidate(ordersProvider);
      context.go(BakeryRoutes.order(order.id));
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _placing = false;
        _placementError = errorText(error);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final cart = ref.watch(cartProvider);
    final userState = ref.watch(userProvider);
    final user = userState.valueOrNull;
    if (cart.isEmpty) {
      return CustomerPage(
        children: [
          const PageHeading('Checkout'),
          CustomerNotice(
            icon: Icons.shopping_bag_outlined,
            message: 'Your cart is empty',
            action: FilledButton(
              onPressed: () => context.go(BakeryRoutes.categories),
              child: const Text('Explore products'),
            ),
          ),
        ],
      );
    }
    final delivery = _fulfillment == Fulfillment.delivery;
    final zones = ref.watch(zonesProvider).valueOrNull;
    final deliveryUnavailable = zones != null && !zones.any(allowsHomeDelivery);
    final savedAddresses =
        delivery && user != null ? ref.watch(addressesProvider) : null;
    final list = savedAddresses?.valueOrNull ?? <Address>[];
    final selectedAddress =
        delivery
            ? (list
                    .where((address) => address.id == _selectedAddressId)
                    .firstOrNull ??
                list.firstOrNull)
            : null;
    final request = _request(cart, selectedAddress);
    final canQuote =
        user != null &&
        (!delivery || (!deliveryUnavailable && selectedAddress != null));
    if (canQuote) {
      final signature = _signature(request, user);
      if (_quoteSignature != signature || _quote == null) {
        _quoteSignature = signature;
        _quote = ref.read(repositoryProvider).quote(request);
      }
    }
    final shippingForm = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        BakeryPanel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'How would you like your order?',
                style: Theme.of(
                  context,
                ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 13),
              Wrap(
                spacing: 9,
                runSpacing: 8,
                children: [
                  ChoiceChip(
                    key: const ValueKey('checkout-pickup'),
                    avatar: const Icon(Icons.storefront_outlined, size: 19),
                    label: const Text('Store pickup'),
                    selected: !delivery,
                    onSelected:
                        _placing
                            ? null
                            : (_) => setState(() {
                              _fulfillment = Fulfillment.pickup;
                              _placementError = null;
                            }),
                  ),
                  ChoiceChip(
                    key: const ValueKey('checkout-delivery'),
                    avatar: const Icon(
                      Icons.delivery_dining_outlined,
                      size: 19,
                    ),
                    label: const Text('Home delivery'),
                    selected: delivery,
                    onSelected:
                        _placing || deliveryUnavailable
                            ? null
                            : (_) => setState(() {
                              _fulfillment = Fulfillment.delivery;
                              _placementError = null;
                            }),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              if (deliveryUnavailable)
                const Text(
                  'Home delivery is currently unavailable. Pick up for free at $bakeryLocation.',
                )
              else if (!delivery)
                const Text('Pick up for free at $bakeryLocation.')
              else if (user == null)
                const Text('Sign in to choose or add a delivery address.')
              else ...[
                savedAddresses!.when(
                  data:
                      (addresses) => _AddressSelection(
                        addresses: addresses,
                        selected: selectedAddress,
                        enabled: !_placing,
                        onChanged:
                            (id) => setState(() {
                              _selectedAddressId = id;
                              _placementError = null;
                            }),
                        onAdd: _addAddress,
                      ),
                  loading: () => const LinearProgressIndicator(),
                  error:
                      (error, _) => CustomerError(
                        error,
                        retry: () => ref.invalidate(addressesProvider),
                      ),
                ),
                const SizedBox(height: 13),
                DropdownButtonFormField<String>(
                  initialValue: _slot,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Preferred delivery time',
                    helperText: 'The bakery confirms your requested time.',
                  ),
                  onChanged:
                      _placing
                          ? null
                          : (value) => setState(() => _slot = value ?? ''),
                  items: const [
                    DropdownMenuItem(
                      value: '',
                      child: Text('As soon as ready'),
                    ),
                    DropdownMenuItem(
                      value: 'Today, 4 pm–6 pm',
                      child: Text('Today, 4 pm–6 pm'),
                    ),
                    DropdownMenuItem(
                      value: 'Tomorrow, 10 am–12 pm',
                      child: Text('Tomorrow, 10 am–12 pm'),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 14),
              TextField(
                controller: _instructions,
                enabled: !_placing,
                maxLength: 250,
                maxLines: 2,
                decoration: InputDecoration(
                  labelText:
                      delivery
                          ? 'Delivery instructions (optional)'
                          : 'Pickup instructions (optional)',
                  alignLabelWithHint: true,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        BakeryPanel(
          child: ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.payments_outlined),
            title: Text(
              delivery ? 'Cash on delivery' : 'Cash at pickup',
              style: const TextStyle(fontWeight: FontWeight.w800),
            ),
            subtitle: const Text('Pay when you receive your order.'),
          ),
        ),
      ],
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
          if (_couponsEnabled) ...[
            TextField(
              controller: _coupon,
              enabled: !_placing,
              textCapitalization: TextCapitalization.characters,
              onSubmitted: _placing ? null : (_) => _applyCoupon(),
              decoration: InputDecoration(
                labelText: 'Coupon code',
                suffixIcon: TextButton(
                  onPressed: _placing ? null : _applyCoupon,
                  child: const Text('Apply'),
                ),
              ),
            ),
            const SizedBox(height: 12),
          ],
          if (userState.isLoading && user == null)
            const LinearProgressIndicator()
          else if (user == null)
            FilledButton(
              key: const ValueKey('checkout-sign-in'),
              onPressed:
                  () => context.push(
                    Uri(
                      path: BakeryRoutes.profile,
                      queryParameters: {'returnTo': BakeryRoutes.checkout},
                    ).toString(),
                  ),
              child: const Text('Sign in to continue'),
            )
          else if (!canQuote)
            Text(
              deliveryUnavailable
                  ? 'Select store pickup to continue.'
                  : 'Choose a delivery address to check availability and see your total.',
            )
          else
            FutureBuilder<Quote>(
              future: _quote,
              builder: (context, snapshot) {
                if (snapshot.connectionState != ConnectionState.done) {
                  return const LinearProgressIndicator();
                }
                if (snapshot.hasError) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        errorText(snapshot.error!),
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                      const SizedBox(height: 8),
                      TextButton(
                        onPressed: () => setState(() => _quote = null),
                        child: const Text('Check again'),
                      ),
                    ],
                  );
                }
                final quote = snapshot.requireData;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SummaryLine('Items subtotal', money(quote.subtotal)),
                    const SizedBox(height: 8),
                    SummaryLine(
                      'Delivery',
                      quote.delivery == 0 ? 'Free' : money(quote.delivery),
                    ),
                    if (quote.discount > 0) ...[
                      const SizedBox(height: 8),
                      SummaryLine('Discount', '−${money(quote.discount)}'),
                    ],
                    const Divider(height: 25),
                    SummaryLine('Total due', money(quote.total), strong: true),
                    if (_placementError != null) ...[
                      const SizedBox(height: 12),
                      Text(
                        _placementError!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ],
                    const SizedBox(height: 16),
                    FilledButton(
                      key: const ValueKey('place-order'),
                      onPressed: _placing ? null : () => _place(request, user),
                      child: Text(_placing ? 'Placing order…' : 'Place order'),
                    ),
                  ],
                );
              },
            ),
        ],
      ),
    );
    return CustomerPage(
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: _placing ? null : () => context.go(BakeryRoutes.cart),
            icon: const Icon(Icons.arrow_back),
            label: const Text('Back to cart'),
          ),
        ),
        const PageHeading('Checkout'),
        LayoutBuilder(
          builder:
              (context, constraints) =>
                  constraints.maxWidth >= 730
                      ? Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(flex: 6, child: shippingForm),
                          const SizedBox(width: 20),
                          Expanded(flex: 4, child: summary),
                        ],
                      )
                      : Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          shippingForm,
                          const SizedBox(height: 14),
                          summary,
                        ],
                      ),
        ),
      ],
    );
  }

  void _applyCoupon() => setState(() {
    _appliedCoupon = _coupon.text.trim().toUpperCase();
    _placementError = null;
  });
}

class _AddressSelection extends ConsumerWidget {
  const _AddressSelection({
    required this.addresses,
    required this.selected,
    required this.enabled,
    required this.onChanged,
    required this.onAdd,
  });
  final List<Address> addresses;
  final Address? selected;
  final bool enabled;
  final ValueChanged<String?> onChanged;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final zones = ref.watch(zonesProvider).valueOrNull ?? <DeliveryZone>[];
    final zone = zones.where((zone) => zone.id == selected?.zoneId).firstOrNull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (addresses.isNotEmpty) ...[
          DropdownButtonFormField<String>(
            key: ValueKey(selected?.id),
            initialValue: selected?.id,
            isExpanded: true,
            decoration: const InputDecoration(
              labelText: 'Saved delivery address',
            ),
            onChanged: enabled ? onChanged : null,
            items: [
              for (final address in addresses)
                DropdownMenuItem(
                  value: address.id,
                  child: Text(
                    '${address.label} · ${address.line}',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
          ),
          if (zone != null)
            Padding(
              padding: const EdgeInsets.only(top: 7),
              child: Text(
                '${zone.name} · Minimum ${money(zone.minimum)} · ${money(zone.fee)} delivery'
                '${zone.areas.isEmpty ? '' : '\nServed areas: ${zone.areas}'}',
                style: TextStyle(color: mutedColor(context)),
              ),
            ),
          const SizedBox(height: 4),
        ],
        TextButton.icon(
          onPressed: enabled ? onAdd : null,
          icon: const Icon(Icons.add),
          label: const Text('Add delivery address'),
        ),
      ],
    );
  }
}
