import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/design.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/routes.dart';
import '../growth/cart_reminders.dart';
import '../notifications/notification_widgets.dart';
import 'cart_state.dart';
import 'localization.dart';
import 'widgets.dart';

bool usesWideCustomerHeader(BuildContext context) =>
    customerTextAdjustedWidth(context, MediaQuery.sizeOf(context).width) >=
    customerDesktop;

class CustomerShell extends ConsumerWidget {
  const CustomerShell({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final activePath = GoRouterState.of(context).uri.path;
    final storefront = ref.watch(storefrontProvider);
    final wide = usesWideCustomerHeader(context);
    final count = ref
        .watch(cartProvider)
        .values
        .fold(0, (total, quantity) => total + quantity);
    final index = switch (activePath) {
      '/categories' => 1,
      _ when activePath.startsWith('/product/') => 1,
      '/cart' || '/checkout' => 2,
      '/profile' => 4,
      _ when activePath.startsWith('/orders') => 3,
      _ => 0,
    };
    final destinations = [
      NavigationDestination(
        icon: Icon(Icons.home_outlined),
        selectedIcon: Icon(Icons.home_rounded),
        label: cx(context, 'Home'),
      ),
      NavigationDestination(
        icon: Icon(Icons.grid_view_outlined),
        selectedIcon: Icon(Icons.grid_view_rounded),
        label: cx(context, 'Categories'),
      ),
      NavigationDestination(
        icon: _CartIcon(count: count),
        label: cx(context, 'Cart'),
      ),
      NavigationDestination(
        icon: Icon(Icons.receipt_long_outlined),
        selectedIcon: Icon(Icons.receipt_long_rounded),
        label: cx(context, 'Orders'),
      ),
      NavigationDestination(
        icon: Icon(Icons.person_outline),
        selectedIcon: Icon(Icons.person_rounded),
        label: cx(context, 'Profile'),
      ),
    ];

    return Scaffold(
      body: Column(
        children: [
          SafeArea(
            bottom: false,
            child: _Header(wide: wide, count: count, activePath: activePath),
          ),
          if (ref.watch(connectedClientProvider) != null)
            _StoreConnectionNotice(
              connecting: storefront.isLoading,
              unavailable: storefront.hasError && !storefront.isLoading,
              retry: () => ref.invalidate(storefrontProvider),
            ),
          Expanded(
            // Route barriers only block semantics inside the nested navigator.
            child: Semantics(
              container: true,
              explicitChildNodes: true,
              child: GrowthCartReminderTracker(
                child: CustomerPushBridge(child: child),
              ),
            ),
          ),
        ],
      ),
      bottomNavigationBar: wide
          ? null
          : NavigationBar(
              height: 66,
              backgroundColor: panelColor(context),
              selectedIndex: index,
              onDestinationSelected: (next) => context.go(
                [
                  BakeryRoutes.home,
                  BakeryRoutes.categories,
                  BakeryRoutes.cart,
                  BakeryRoutes.orders,
                  BakeryRoutes.profile,
                ][next],
              ),
              destinations: destinations,
            ),
    );
  }
}

class _Header extends ConsumerWidget {
  const _Header({
    required this.wide,
    required this.count,
    required this.activePath,
  });
  final bool wide;
  final int count;
  final String activePath;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final color = Theme.of(context).colorScheme.primary;
    final query = GoRouterState.of(context).uri.queryParameters['q'] ?? '';
    return DecoratedBox(
      decoration: BoxDecoration(
        color: panelColor(context),
        border: Border(bottom: BorderSide(color: borderColor(context))),
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: customerWidth),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: wide ? 32 : 14,
              vertical: wide ? 14 : 9,
            ),
            child: wide
                ? Row(
                    children: [
                      SizedBox(
                        width: MediaQuery.sizeOf(context).width >= 1000
                            ? 246
                            : 210,
                        child: const _Brand(),
                      ),
                      const SizedBox(width: 17),
                      SizedBox(
                        height: 35,
                        child: VerticalDivider(
                          color: borderColor(context),
                          width: 1,
                        ),
                      ),
                      const SizedBox(width: 16),
                      const _Location(),
                      const SizedBox(width: 22),
                      Expanded(
                        child: SearchField(
                          key: ValueKey(query),
                          initialQuery: query,
                        ),
                      ),
                      const SizedBox(width: 12),
                      IconButton(
                        tooltip: cx(context, 'Orders'),
                        onPressed: () => context.go(BakeryRoutes.orders),
                        icon: const Icon(Icons.receipt_long_outlined, size: 23),
                        color: activePath.startsWith('/orders') ? color : null,
                      ),
                      IconButton(
                        tooltip: cx(context, 'Profile'),
                        onPressed: () => context.go(BakeryRoutes.profile),
                        icon: const Icon(Icons.person_outline, size: 25),
                        color: activePath == BakeryRoutes.profile
                            ? color
                            : null,
                      ),
                      const SizedBox(width: 8),
                      FilledButton.icon(
                        onPressed: () => context.go(BakeryRoutes.cart),
                        icon: const Icon(Icons.shopping_bag_outlined, size: 20),
                        label: Text(
                          count == 0
                              ? cx(context, 'Cart')
                              : cx(context, 'Cart · {count}', {'count': count}),
                        ),
                      ),
                    ],
                  )
                : Row(
                    children: [
                      const Expanded(child: _Brand()),
                      IconButton(
                        icon: const Icon(Icons.search),
                        tooltip: cx(context, 'Search products'),
                        onPressed: () => context.go(BakeryRoutes.categories),
                      ),
                      IconButton(
                        icon: Icon(Icons.location_on_outlined, color: color),
                        tooltip: ref.watch(storeAddressProvider),
                        onPressed: () => showDeliveryInformation(context),
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}

class _Brand extends ConsumerWidget {
  const _Brand();

  @override
  Widget build(BuildContext context, WidgetRef ref) => InkWell(
    onTap: () => context.go(BakeryRoutes.home),
    borderRadius: BorderRadius.circular(12),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 42,
          height: 42,
          decoration: BoxDecoration(
            color: BakeryColors.orangeDark,
            borderRadius: BorderRadius.circular(13),
          ),
          child: const Icon(
            Icons.bakery_dining_rounded,
            color: Colors.white,
            size: 26,
          ),
        ),
        const SizedBox(width: 9),
        Flexible(
          child: Text(
            ref.watch(storeNameProvider),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 16,
              height: 1.08,
              fontWeight: FontWeight.w900,
              letterSpacing: -0.3,
            ),
          ),
        ),
      ],
    ),
  );
}

class _Location extends ConsumerWidget {
  const _Location();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final address = ref.watch(storeAddressProvider);
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 192),
      child: Tooltip(
        message: address,
        excludeFromSemantics: true,
        child: TextButton(
          onPressed: () => showDeliveryInformation(context),
          style: TextButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.location_on_outlined, size: 21),
              const SizedBox(width: 4),
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      cx(context, 'Pickup & delivery areas'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        color: mutedColor(context),
                      ),
                    ),
                    Text(
                      address,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 4),
              const Icon(Icons.expand_more, size: 16),
            ],
          ),
        ),
      ),
    );
  }
}

class _CartIcon extends StatelessWidget {
  const _CartIcon({required this.count});
  final int count;

  @override
  Widget build(BuildContext context) => Badge(
    isLabelVisible: count > 0,
    label: Text('$count'),
    child: const Icon(Icons.shopping_bag_outlined),
  );
}

String catalogueLocation({String query = '', String category = ''}) {
  final parameters = {
    if (query.trim().isNotEmpty) 'q': query.trim(),
    if (category.isNotEmpty) 'category': category,
  };
  return Uri(
    path: BakeryRoutes.categories,
    queryParameters: parameters.isEmpty ? null : parameters,
  ).toString();
}

class SearchField extends StatefulWidget {
  const SearchField({
    super.key,
    this.initialQuery = '',
    this.category = '',
    this.onChanged,
  });
  final String initialQuery;
  final String category;
  final ValueChanged<String>? onChanged;

  @override
  State<SearchField> createState() => _SearchFieldState();
}

class _SearchFieldState extends State<SearchField> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialQuery,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit(String value) {
    widget.onChanged?.call(value);
    context.go(catalogueLocation(query: value, category: widget.category));
  }

  @override
  Widget build(BuildContext context) => TextField(
    controller: _controller,
    onChanged: widget.onChanged,
    onSubmitted: _submit,
    textInputAction: TextInputAction.search,
    decoration: InputDecoration(
      hintText: cx(context, 'Search bread, cakes, snacks…'),
      prefixIcon: IconButton(
        icon: const Icon(Icons.search, size: 21),
        tooltip: cx(context, 'Search'),
        onPressed: () => _submit(_controller.text),
      ),
      suffixIcon: ValueListenableBuilder<TextEditingValue>(
        valueListenable: _controller,
        builder: (context, value, _) => value.text.isEmpty
            ? const SizedBox.shrink()
            : IconButton(
                icon: const Icon(Icons.close, size: 21),
                tooltip: cx(context, 'Clear search'),
                onPressed: () {
                  _controller.clear();
                  _submit('');
                },
              ),
      ),
      suffixIconConstraints: const BoxConstraints(),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      fillColor: Theme.of(context).scaffoldBackgroundColor,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: borderColor(context)),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: borderColor(context)),
      ),
    ),
  );
}

Future<void> showDeliveryInformation(BuildContext context) => showDialog<void>(
  context: context,
  builder: (context) => Consumer(
    builder: (context, ref, child) {
      final zones = ref.watch(zonesProvider);
      return AlertDialog(
        title: Text(cx(context, 'Pickup & delivery')),
        content: SizedBox(
          width: 430,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  cx(context, 'Free pickup in {location}.', {
                    'location': ref.watch(storeAddressProvider),
                  }),
                ),
                const SizedBox(height: 14),
                zones.when(
                  data: (items) => items.isEmpty
                      ? Text(cx(context, 'Pickup is currently available.'))
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            for (final zone in items)
                              Padding(
                                padding: const EdgeInsets.only(bottom: 12),
                                child: Text(
                                  '${zone.name}${zone.areas.isEmpty ? '' : ' · ${zone.areas}'}\n'
                                  '${cx(context, 'Minimum {minimum} · {fee} delivery', {'minimum': money(zone.minimum), 'fee': money(zone.fee)})}'
                                  '${zone.preorderOnly ? ' · ${cx(context, 'Preorders only')}' : ''}',
                                ),
                              ),
                          ],
                        ),
                  loading: () => const LinearProgressIndicator(),
                  error: (error, _) => Text(cx(context, errorText(error))),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(cx(context, 'Close')),
          ),
        ],
      );
    },
  ),
);

class _StoreConnectionNotice extends StatefulWidget {
  const _StoreConnectionNotice({
    required this.connecting,
    required this.unavailable,
    required this.retry,
  });

  final bool connecting;
  final bool unavailable;
  final VoidCallback retry;

  @override
  State<_StoreConnectionNotice> createState() => _StoreConnectionNoticeState();
}

class _StoreConnectionNoticeState extends State<_StoreConnectionNotice> {
  Timer? _timer;
  bool _slow = false;

  @override
  void initState() {
    super.initState();
    _track();
  }

  @override
  void didUpdateWidget(covariant _StoreConnectionNotice oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.connecting != oldWidget.connecting) _track();
  }

  void _track() {
    _timer?.cancel();
    _slow = false;
    if (widget.connecting) {
      _timer = Timer(const Duration(seconds: 3), () {
        if (mounted) setState(() => _slow = true);
      });
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.unavailable && !_slow) return const SizedBox.shrink();
    final colors = Theme.of(context).colorScheme;
    final message = cx(
      context,
      widget.unavailable
          ? 'Could not reach the bakery. Check your connection and retry.'
          : 'The bakery is taking longer than usual to respond.',
    );
    return Material(
      color: colors.surfaceContainerHigh,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
        child: Row(
          children: [
            Icon(widget.unavailable ? Icons.cloud_off_outlined : Icons.sync),
            const SizedBox(width: 10),
            Expanded(child: Semantics(liveRegion: true, child: Text(message))),
            if (widget.unavailable)
              TextButton(
                onPressed: widget.retry,
                child: Text(cx(context, 'Try again')),
              ),
          ],
        ),
      ),
    );
  }
}
