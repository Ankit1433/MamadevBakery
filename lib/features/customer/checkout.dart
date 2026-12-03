import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/routes.dart';
import '../growth/growth_data.dart';
import '../payments/payment_actions.dart';
import 'addresses.dart';
import 'cart.dart';
import 'cart_state.dart';
import 'localization.dart';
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
  final _points = TextEditingController();
  Fulfillment _fulfillment = Fulfillment.pickup;
  PaymentMethod _paymentMethod = PaymentMethod.cash;
  String? _selectedAddressId;
  String _slot = '';
  String _appliedCoupon = '';
  int _appliedPoints = 0;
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
    _points.dispose();
    super.dispose();
  }

  Future<void> _addAddress() async {
    final address = await editCustomerAddress(
      context,
      allowPreorderZones: _fulfillment == Fulfillment.society,
    );
    if (address != null && mounted) {
      _selectAddress(address.id);
    }
  }

  void _selectAddress(String? id) => setState(() {
    _selectedAddressId = id;
    _slot = '';
    _placementError = null;
  });

  void _selectFulfillment(Fulfillment fulfillment) {
    if (_fulfillment == fulfillment) return;
    setState(() {
      _fulfillment = fulfillment;
      _slot = '';
      _placementError = null;
    });
  }

  CheckoutRequest _request(
    Map<String, int> cart,
    Address? address, {
    String requestId = '',
    PaymentMethod payment = PaymentMethod.cash,
  }) => CheckoutRequest(
    items: Map.unmodifiable(cart),
    fulfillment: _fulfillment,
    requestId: requestId,
    address: address,
    instructions: _instructions.text.trim(),
    slot: _fulfillment != Fulfillment.pickup ? _slot : '',
    coupon: _appliedCoupon,
    loyaltyPoints: _appliedPoints,
    payment: payment,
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
      request.loyaltyPoints,
      for (final key in orderedKeys) [key, request.items[key]],
      if (placement) request.instructions,
      if (placement) request.payment.name,
    ]);
  }

  Future<void> _place(CheckoutRequest details, BakeryUser user) async {
    if (_placing) return;
    final method = _paymentMethod;
    final current = _request(details.items, details.address, payment: method);
    final signature = _signature(current, user, placement: true);
    if (_requestSignature != signature) {
      _requestSignature = signature;
      _requestId = customerRequestId();
    }
    final request = _request(
      details.items,
      details.address,
      requestId: _requestId!,
      payment: method,
    );
    final repository = ref.read(repositoryProvider);
    final cartController = ref.read(cartProvider.notifier);
    setState(() {
      _placing = true;
      _placementError = null;
    });
    try {
      final gateway = method == PaymentMethod.cash
          ? null
          : ref.read(gatewayPaymentsProvider);
      if (method != PaymentMethod.cash &&
          (gateway == null ||
              ref.read(onlineCheckoutEnabledProvider).valueOrNull != true)) {
        throw const BakeryException(
          'Online checkout is unavailable. Choose cash or try again later.',
        );
      }
      final handoff = await gateway?.prepare(request);
      final orderId =
          handoff?.orderId ?? (await repository.placeOrder(request)).id;
      cartController.removeOrderedItems(request.items);
      if (!mounted) return;
      ref.invalidate(productsProvider);
      ref.invalidate(ordersProvider);
      context.go(BakeryRoutes.order(orderId));
      if (handoff != null) {
        if (handoff.state == GatewayHandoffState.pending) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                cx(
                  context,
                  'Payment is being prepared. Resume it from your order.',
                ),
              ),
            ),
          );
        }
        await handoff.open();
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        if (error is PaymentReservationClosed) _requestId = customerRequestId();
        _placing = false;
        _placementError = cx(context, errorText(error));
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final cart = ref.watch(cartProvider);
    final userState = ref.watch(userProvider);
    final user = userState.valueOrNull;
    final pickupAddress = ref.watch(storeAddressProvider);
    if (cart.isEmpty) {
      return CustomerPage(
        children: [
          PageHeading(cx(context, 'Checkout')),
          CustomerNotice(
            icon: Icons.shopping_bag_outlined,
            message: cx(context, 'Your cart is empty'),
            action: FilledButton(
              onPressed: () => context.go(BakeryRoutes.categories),
              child: Text(cx(context, 'Explore products')),
            ),
          ),
        ],
      );
    }
    final homeDelivery = _fulfillment == Fulfillment.delivery;
    final societyDelivery = _fulfillment == Fulfillment.society;
    final delivery = homeDelivery || societyDelivery;
    final online = ref.watch(onlineCheckoutEnabledProvider).valueOrNull == true;
    final growth = ref.watch(growthFlagsProvider).valueOrNull;
    final canRedeem =
        growth?.loyaltyRedemption == true &&
        user != null &&
        (_paymentMethod == PaymentMethod.cash ||
            (online && growth?.onlineLoyaltyRedemption == true));
    final rewards = canRedeem ? ref.watch(growthCustomerDataProvider) : null;
    final availablePoints =
        (rewards?.valueOrNull?['loyalty_points'] as num?)?.toInt() ?? 0;
    final societyEnabled = growth?.societyDelivery == true;
    final zones = ref.watch(zonesProvider).valueOrNull;
    final deliveryUnavailable = zones != null && !zones.any(allowsHomeDelivery);
    final savedAddresses = delivery && user != null
        ? ref.watch(addressesProvider)
        : null;
    final addresses = (savedAddresses?.valueOrNull ?? <Address>[])
        .where(
          (address) =>
              zones == null ||
              zones.any(
                (zone) =>
                    zone.id == address.zoneId &&
                    zone.active &&
                    (societyDelivery || allowsHomeDelivery(zone)),
              ),
        )
        .toList();
    final selectedAddress = delivery
        ? (addresses
                  .where((address) => address.id == _selectedAddressId)
                  .firstOrNull ??
              addresses.firstOrNull)
        : null;
    final slotState = selectedAddress == null
        ? null
        : ref.watch(growthSlotsProvider(selectedAddress.zoneId));
    final slots = (slotState?.valueOrNull ?? <GrowthSlot>[])
        .where(
          (slot) => slot.isSociety == societyDelivery && slot.remaining > 0,
        )
        .toList();
    final slotSelected = slots.any((slot) => slot.id == _slot);
    final request = _request(cart, selectedAddress);
    final canQuote =
        user != null &&
        (!delivery ||
            (selectedAddress != null &&
                (homeDelivery && !deliveryUnavailable ||
                    societyEnabled && societyDelivery && slotSelected)));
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
                cx(context, 'How would you like your order?'),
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
                    label: Text(cx(context, 'Store pickup')),
                    selected: !delivery,
                    onSelected: _placing
                        ? null
                        : (_) => _selectFulfillment(Fulfillment.pickup),
                  ),
                  ChoiceChip(
                    key: const ValueKey('checkout-delivery'),
                    avatar: const Icon(
                      Icons.delivery_dining_outlined,
                      size: 19,
                    ),
                    label: Text(cx(context, 'Home delivery')),
                    selected: homeDelivery,
                    onSelected: _placing || deliveryUnavailable
                        ? null
                        : (_) => _selectFulfillment(Fulfillment.delivery),
                  ),
                  if (societyEnabled || societyDelivery)
                    ChoiceChip(
                      key: const ValueKey('checkout-society'),
                      avatar: const Icon(Icons.apartment_outlined, size: 19),
                      label: Text(cx(context, 'Society delivery')),
                      selected: societyDelivery,
                      onSelected: _placing || !societyEnabled
                          ? null
                          : (_) => _selectFulfillment(Fulfillment.society),
                    ),
                ],
              ),
              const SizedBox(height: 16),
              if (deliveryUnavailable && !societyDelivery)
                Text(
                  cx(
                    context,
                    'Home delivery is currently unavailable. Pick up for free at {location}.',
                    {'location': pickupAddress},
                  ),
                )
              else if (!delivery)
                Text(
                  cx(context, 'Pick up for free at {location}.', {
                    'location': pickupAddress,
                  }),
                )
              else if (user == null)
                Text(
                  cx(context, 'Sign in to choose or add a delivery address.'),
                )
              else ...[
                savedAddresses!.when(
                  data: (_) => _AddressSelection(
                    addresses: addresses,
                    selected: selectedAddress,
                    enabled: !_placing,
                    onChanged: _selectAddress,
                    onAdd: _addAddress,
                  ),
                  loading: () => const LinearProgressIndicator(),
                  error: (error, _) => CustomerError(
                    error,
                    retry: () => ref.invalidate(addressesProvider),
                  ),
                ),
                if (selectedAddress != null) ...[
                  const SizedBox(height: 13),
                  if (societyDelivery && slotState?.isLoading == true)
                    const LinearProgressIndicator()
                  else if (societyDelivery && slotState?.hasError == true)
                    CustomerError(
                      slotState!.error!,
                      retry: () => ref.invalidate(
                        growthSlotsProvider(selectedAddress.zoneId),
                      ),
                    )
                  else if (societyDelivery && slots.isEmpty)
                    Text(
                      cx(
                        context,
                        'No society delivery slots are available for this address.',
                      ),
                    )
                  else
                    _DeliveryTimePicker(
                      key: ValueKey((
                        selectedAddress.id,
                        societyDelivery,
                        slots.length,
                      )),
                      slots: slots,
                      society: societyDelivery,
                      selected: _slot,
                      enabled: !_placing,
                      onChanged: (value) => setState(() {
                        _slot = value ?? '';
                        _placementError = null;
                      }),
                    ),
                ],
              ],
              const SizedBox(height: 14),
              TextField(
                controller: _instructions,
                enabled: !_placing,
                maxLength: 250,
                maxLines: 2,
                decoration: InputDecoration(
                  labelText: cx(
                    context,
                    delivery
                        ? 'Delivery instructions (optional)'
                        : 'Pickup instructions (optional)',
                  ),
                  alignLabelWithHint: true,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        BakeryPanel(
          child: online || _paymentMethod != PaymentMethod.cash
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      cx(context, 'Payment method'),
                      style: Theme.of(context).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: [
                        for (final method in PaymentMethod.values)
                          ChoiceChip(
                            key: ValueKey('checkout-payment-${method.name}'),
                            label: Text(
                              cx(context, switch (method) {
                                PaymentMethod.cash => 'Cash',
                                PaymentMethod.upi => 'UPI',
                                PaymentMethod.card => 'Pay online',
                              }),
                            ),
                            selected: _paymentMethod == method,
                            onSelected:
                                _placing ||
                                    (!online && method != PaymentMethod.cash)
                                ? null
                                : (_) => setState(() {
                                    _paymentMethod = method;
                                    if (method != PaymentMethod.cash &&
                                        growth?.onlineLoyaltyRedemption !=
                                            true) {
                                      _clearPoints();
                                    }
                                    _placementError = null;
                                  }),
                          ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      cx(
                        context,
                        _paymentMethod == PaymentMethod.cash
                            ? 'Pay when you receive your order.'
                            : 'Stock is held while you complete payment with Razorpay.',
                      ),
                    ),
                  ],
                )
              : ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: const Icon(Icons.payments_outlined),
                  title: Text(
                    cx(
                      context,
                      delivery ? 'Cash on delivery' : 'Cash at pickup',
                    ),
                    style: const TextStyle(fontWeight: FontWeight.w800),
                  ),
                  subtitle: Text(
                    cx(context, 'Pay when you receive your order.'),
                  ),
                ),
        ),
      ],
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
          if (_couponsEnabled && growth?.coupons == true) ...[
            TextField(
              controller: _coupon,
              enabled: !_placing,
              textCapitalization: TextCapitalization.characters,
              onSubmitted: _placing ? null : (_) => _applyCoupon(),
              decoration: InputDecoration(
                labelText: cx(context, 'Coupon code'),
                suffixIcon: TextButton(
                  onPressed: _placing ? null : _applyCoupon,
                  child: Text(cx(context, 'Apply')),
                ),
              ),
            ),
            const SizedBox(height: 12),
          ],
          if ((canRedeem && availablePoints > 0) || _appliedPoints > 0) ...[
            if (_appliedPoints > 0)
              Row(
                children: [
                  Expanded(
                    child: Text(
                      _loyaltyCopy(context, 'applied', _appliedPoints),
                    ),
                  ),
                  TextButton(
                    onPressed: _placing
                        ? null
                        : () => setState(() {
                            _clearPoints();
                            _placementError = null;
                          }),
                    child: Text(cx(context, 'Remove')),
                  ),
                ],
              )
            else ...[
              Text(_loyaltyCopy(context, 'balance', availablePoints)),
              TextField(
                key: const ValueKey('checkout-loyalty-points'),
                controller: _points,
                enabled: !_placing,
                keyboardType: TextInputType.number,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                maxLength: 6,
                onSubmitted: _placing ? null : (_) => _applyPoints(),
                decoration: InputDecoration(
                  labelText: _loyaltyCopy(context, 'redeem'),
                  counterText: '',
                  suffixIcon: TextButton(
                    onPressed: _placing ? null : _applyPoints,
                    child: Text(cx(context, 'Apply')),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 12),
          ],
          if (userState.isLoading && user == null)
            const LinearProgressIndicator()
          else if (user == null)
            FilledButton(
              key: const ValueKey('checkout-sign-in'),
              onPressed: () => context.push(
                Uri(
                  path: BakeryRoutes.profile,
                  queryParameters: {'returnTo': BakeryRoutes.checkout},
                ).toString(),
              ),
              child: Text(cx(context, 'Sign in to continue')),
            )
          else if (!canQuote)
            Text(
              cx(
                context,
                deliveryUnavailable
                    ? 'Select store pickup to continue.'
                    : 'Choose a delivery address to check availability and see your total.',
              ),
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
                        cx(context, errorText(snapshot.error!)),
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                      const SizedBox(height: 8),
                      TextButton(
                        onPressed: () => setState(() => _quote = null),
                        child: Text(cx(context, 'Check again')),
                      ),
                    ],
                  );
                }
                final quote = snapshot.requireData;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SummaryLine(
                      cx(context, 'Items subtotal'),
                      money(quote.subtotal),
                    ),
                    const SizedBox(height: 8),
                    SummaryLine(
                      cx(context, 'Delivery'),
                      quote.delivery == 0
                          ? cx(context, 'Free')
                          : money(quote.delivery),
                    ),
                    if (quote.discount > 0) ...[
                      const SizedBox(height: 8),
                      SummaryLine(
                        cx(context, 'Discount'),
                        '−${money(quote.discount)}',
                      ),
                    ],
                    const Divider(height: 25),
                    SummaryLine(
                      cx(context, 'Total due'),
                      money(quote.total),
                      strong: true,
                    ),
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
                      child: Text(
                        cx(
                          context,
                          _placing
                              ? 'Placing order…'
                              : _paymentMethod != PaymentMethod.cash
                              ? 'Continue to payment'
                              : 'Place order',
                        ),
                      ),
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
            label: Text(cx(context, 'Back to cart')),
          ),
        ),
        PageHeading(cx(context, 'Checkout')),
        LayoutBuilder(
          builder: (context, constraints) => constraints.maxWidth >= 730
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
                  children: [shippingForm, const SizedBox(height: 14), summary],
                ),
        ),
      ],
    );
  }

  void _applyCoupon() => setState(() {
    _appliedCoupon = _coupon.text.trim().toUpperCase();
    if (_appliedCoupon.isNotEmpty) _clearPoints();
    _placementError = null;
  });

  void _applyPoints() {
    final points = int.tryParse(_points.text) ?? 0;
    if (points <= 0) return;
    setState(() {
      _appliedCoupon = '';
      _coupon.clear();
      _appliedPoints = points;
      _placementError = null;
    });
  }

  void _clearPoints() {
    _appliedPoints = 0;
    _points.clear();
  }
}

String _loyaltyCopy(BuildContext context, String field, [int points = 0]) {
  final copy = switch (field) {
    'balance' => (
      '$points points available · 1 point = ₹1',
      '$points પોઈન્ટ ઉપલબ્ધ · 1 પોઈન્ટ = ₹1',
      '$points पॉइंट उपलब्ध · 1 पॉइंट = ₹1',
    ),
    'applied' => (
      '$points points requested',
      '$points પોઈન્ટની વિનંતી',
      '$points पॉइंट का अनुरोध',
    ),
    _ => (
      'Redeem bakery points',
      'બેકરી પોઈન્ટ વાપરો',
      'बेकरी पॉइंट इस्तेमाल करें',
    ),
  };
  return customerLocalized(
    context,
    english: copy.$1,
    gujarati: copy.$2,
    hindi: copy.$3,
  );
}

class _DeliveryTimePicker extends StatelessWidget {
  const _DeliveryTimePicker({
    super.key,
    required this.slots,
    required this.society,
    required this.selected,
    required this.enabled,
    required this.onChanged,
  });

  final List<GrowthSlot> slots;
  final bool society, enabled;
  final String selected;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context) {
    final available = <String, String>{
      if (!society) '': cx(context, 'As soon as ready'),
      if (!society && slots.isEmpty) ...{
        'Today, 4 pm–6 pm': cx(context, 'Today, 4 pm–6 pm'),
        'Tomorrow, 10 am–12 pm': cx(context, 'Tomorrow, 10 am–12 pm'),
      },
      for (final slot in slots)
        slot.id: society ? '${slot.society} · ${slot.label}' : slot.label,
    };
    return DropdownButtonFormField<String>(
      initialValue: available.containsKey(selected) ? selected : null,
      isExpanded: true,
      decoration: InputDecoration(
        labelText: cx(
          context,
          society
              ? 'Choose a scheduled delivery slot.'
              : 'Preferred delivery time',
        ),
        helperText: !society && slots.isEmpty
            ? cx(context, 'The bakery confirms your requested time.')
            : null,
      ),
      onChanged: enabled ? onChanged : null,
      items: [
        for (final time in available.entries)
          DropdownMenuItem(
            value: time.key,
            child: Text(time.value, overflow: TextOverflow.ellipsis),
          ),
      ],
    );
  }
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
            decoration: InputDecoration(
              labelText: cx(context, 'Saved delivery address'),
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
                '${zone.areas.isEmpty ? '' : '\n${cx(context, 'Served areas: {areas}', {'areas': zone.areas})}'}',
                style: TextStyle(color: mutedColor(context)),
              ),
            ),
          const SizedBox(height: 4),
        ],
        TextButton.icon(
          onPressed: enabled ? onAdd : null,
          icon: const Icon(Icons.add),
          label: Text(cx(context, 'Add delivery address')),
        ),
      ],
    );
  }
}
