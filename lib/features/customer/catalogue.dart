import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/design.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/routes.dart';
import '../growth/growth.dart';
import '../growth/growth_views.dart';
import 'cart_state.dart';
import 'shell.dart';
import 'localization.dart';
import 'widgets.dart';

class HomeScreen extends ConsumerWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final categories = ref.watch(categoriesProvider);
    final products = ref.watch(productsProvider);
    final zones =
        ref.watch(zonesProvider).valueOrNull ?? const <DeliveryZone>[];
    final canDeliver = zones.any(allowsHomeDelivery);
    final isMobile = !usesWideCustomerHeader(context);
    final name = ref.watch(storeNameProvider);
    final location = ref.watch(storeAddressProvider);
    final demo = ref.watch(repositoryProvider).isDemo;
    final campaigns =
        ref.watch(growthFlagsProvider).valueOrNull?.campaigns == true;
    final suggestions = demo
        ? null
        : ref.watch(growthPurchaseSuggestionsProvider).valueOrNull;
    final previousOrders = (suggestions?.frequentIds.isNotEmpty ?? false)
        ? const <BakeryOrder>[]
        : ref.watch(ordersProvider).valueOrNull ?? [];
    return CustomerPage(
      children: [
        if (isMobile) ...[
          InkWell(
            onTap: () => showDeliveryInformation(context),
            borderRadius: BorderRadius.circular(10),
            child: Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Row(
                children: [
                  Icon(
                    Icons.location_on_outlined,
                    size: 17,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(
                      location,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                  const SizedBox(width: 3),
                  const Icon(Icons.expand_more, size: 17),
                ],
              ),
            ),
          ),
          const SearchField(),
          const SizedBox(height: 14),
        ],
        _HeroBanner(canDeliver: canDeliver),
        if (campaigns)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => context.go('/offers'),
              icon: const Icon(Icons.local_offer_outlined),
              label: Text(
                customerLocalized(
                  context,
                  english: 'Festival offers',
                  gujarati: 'તહેવારની ઓફર્સ',
                  hindi: 'त्योहार के ऑफ़र',
                ),
              ),
            ),
          ),
        const SizedBox(height: 24),
        _StoreServices(canDeliver: canDeliver),
        const SizedBox(height: 29),
        _SectionHeader(
          title: cx(context, 'Shop by category'),
          action: cx(context, 'All categories'),
          onTap: () => context.go(BakeryRoutes.categories),
        ),
        categories.when(
          data: (items) => _CategoryTiles(categories: items),
          loading: CustomerLoading.new,
          error: (error, _) => CustomerError(
            error,
            retry: () => ref.invalidate(categoriesProvider),
          ),
        ),
        const SizedBox(height: 30),
        products.when(
          data: (items) {
            final featured = items
                .where((product) => product.featured)
                .take(4)
                .toList();
            final offers = items
                .where(
                  (product) => product.stock > 0 && product.mrp > product.price,
                )
                .toList();
            final purchasedIds = {
              for (final order in previousOrders)
                if (order.status == OrderStatus.delivered && order.paid)
                  for (final line in order.lines) line.productId,
            };
            final availableById = {
              for (final product in items)
                if (product.stock > 0) product.id: product,
            };
            final frequent = suggestions?.frequentIds;
            final purchased =
                (frequent != null && frequent.isNotEmpty
                        ? frequent
                        : purchasedIds)
                    .map((id) => availableById[id])
                    .whereType<Product>()
                    .take(4)
                    .toList();
            final personalized =
                (suggestions?.recommendedIds ?? const <String>[])
                    .map((id) => availableById[id])
                    .whereType<Product>()
                    .take(4)
                    .toList();
            final categoryList = categories.valueOrNull ?? [];
            final combos = _themedProducts(items, categoryList, [
              'combo',
              'bundle',
            ]);
            final birthday = _themedProducts(items, categoryList, [
              'celebration',
              'cake',
              'pastr',
            ]);
            final hampers = _themedProducts(items, categoryList, ['hamper']);
            final displayed = {
              ...(featured.isEmpty ? items.take(4) : featured).map(
                (product) => product.id,
              ),
              ...offers.take(4).map((product) => product.id),
              ...combos.map((product) => product.id),
              ...birthday.map((product) => product.id),
              ...hampers.map((product) => product.id),
              ...personalized.map((product) => product.id),
            };
            final recommended = items
                .where(
                  (product) =>
                      product.stock > 0 && !displayed.contains(product.id),
                )
                .take(4)
                .toList();
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (purchased.isNotEmpty) ...[
                  _SectionHeader(
                    title: cx(context, 'Buy again'),
                    action: cx(context, 'Order history'),
                    onTap: () => context.go(BakeryRoutes.orders),
                  ),
                  ProductGrid(products: purchased),
                  const SizedBox(height: 27),
                ],
                _SectionHeader(
                  title: cx(context, 'Popular picks'),
                  action: cx(context, 'View all products'),
                  onTap: () => context.go(BakeryRoutes.categories),
                ),
                if (items.isEmpty)
                  CustomerNotice(
                    icon: Icons.storefront_outlined,
                    message: cx(
                      context,
                      'The bakery shelves are being restocked',
                    ),
                  )
                else
                  ProductGrid(
                    products: featured.isEmpty
                        ? items.take(4).toList()
                        : featured,
                  ),
                for (final selection in [
                  (cx(context, 'Today’s offers'), offers.take(4).toList()),
                  (cx(context, 'Family snack combos'), combos),
                  (cx(context, 'Birthday essentials'), birthday),
                  (cx(context, 'Festival hampers'), hampers),
                  (cx(context, 'Recommended for you'), personalized),
                  (cx(context, 'More to try'), recommended),
                ])
                  if (selection.$2.isNotEmpty) ...[
                    const SizedBox(height: 27),
                    _SectionHeader(title: selection.$1),
                    ProductGrid(products: selection.$2),
                  ],
              ],
            );
          },
          loading: CustomerLoading.new,
          error: (error, _) => CustomerError(
            error,
            retry: () => ref.invalidate(productsProvider),
          ),
        ),
        const SizedBox(height: 30),
        Divider(color: borderColor(context)),
        const SizedBox(height: 8),
        Text(
          '$name · $location',
          style: TextStyle(
            color: mutedColor(context),
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }

  List<Product> _themedProducts(
    List<Product> products,
    List<Category> categories,
    List<String> terms,
  ) {
    final categoryIds = categories
        .where((category) {
          final name = category.name.toLowerCase();
          return terms.any(name.contains);
        })
        .map((category) => category.id)
        .toSet();
    return products
        .where((product) => categoryIds.contains(product.categoryId))
        .take(4)
        .toList();
  }
}

class _HeroBanner extends StatelessWidget {
  const _HeroBanner({required this.canDeliver});
  final bool canDeliver;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final horizontal =
            customerTextAdjustedWidth(context, constraints.maxWidth) >= 640;
        final latin = Localizations.localeOf(context).languageCode == 'en';
        final title = Text(
          cx(context, 'Fresh from\nthe bakery.'),
          style: TextStyle(
            fontSize: horizontal ? 63 : 42,
            height: latin ? 0.98 : 1.12,
            letterSpacing: latin ? (horizontal ? -3.6 : -2) : 0,
            fontWeight: FontWeight.w900,
            color: BakeryColors.chocolate,
          ),
        );
        final copy = Padding(
          padding: EdgeInsets.fromLTRB(
            horizontal ? 42 : 22,
            horizontal ? 33 : 22,
            horizontal ? 21 : 22,
            horizontal ? 34 : 25,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                cx(context, 'YOUR LOCAL BAKERY IN UDHNA'),
                style: TextStyle(
                  color: BakeryColors.orangeDark,
                  letterSpacing: 1.25,
                  fontWeight: FontWeight.w800,
                  fontSize: 11,
                ),
              ),
              const SizedBox(height: 13),
              title,
              const SizedBox(height: 13),
              Text(
                canDeliver
                    ? cx(
                        context,
                        'Bread, buttery khari and something sweet. Order for pickup or local delivery.',
                      )
                    : cx(
                        context,
                        'Bread, buttery khari and something sweet. Order ahead for free store pickup.',
                      ),
                style: const TextStyle(
                  color: BakeryColors.muted,
                  fontSize: 15,
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 18),
              FilledButton.icon(
                onPressed: () => context.go(BakeryRoutes.categories),
                style: FilledButton.styleFrom(
                  backgroundColor: BakeryColors.orangeDark,
                  foregroundColor: Colors.white,
                ),
                iconAlignment: IconAlignment.end,
                icon: const Icon(Icons.arrow_forward, size: 18),
                label: Text(cx(context, 'Shop the bakery')),
              ),
            ],
          ),
        );
        const image = BakeryPhoto(
          'assets/images/hero.webp',
          alignment: Alignment(0.32, 0.02),
        );
        return ClipRRect(
          borderRadius: BorderRadius.circular(horizontal ? 25 : 18),
          child: ColoredBox(
            color: const Color(0xFFF5DCC7),
            child: horizontal
                ? Stack(
                    children: [
                      Positioned.fill(
                        left: constraints.maxWidth * 0.47,
                        child: image,
                      ),
                      SizedBox(width: constraints.maxWidth * 0.47, child: copy),
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      AspectRatio(
                        aspectRatio: constraints.maxWidth > 420 ? 2.9 : 2.1,
                        child: image,
                      ),
                      copy,
                    ],
                  ),
          ),
        );
      },
    );
  }
}

class _StoreServices extends StatelessWidget {
  const _StoreServices({required this.canDeliver});
  final bool canDeliver;

  @override
  Widget build(BuildContext context) {
    return BakeryPanel(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 13),
      child: Wrap(
        alignment: WrapAlignment.spaceAround,
        spacing: 18,
        runSpacing: 12,
        children: [
          for (final service in [
            (Icons.storefront_outlined, cx(context, 'Free store pickup')),
            if (canDeliver)
              (
                Icons.delivery_dining_outlined,
                cx(context, 'Local home delivery'),
              ),
            (Icons.payments_outlined, cx(context, 'Pay in cash')),
          ])
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  service.$1,
                  size: 21,
                  color: Theme.of(context).colorScheme.primary,
                ),
                const SizedBox(width: 7),
                Flexible(
                  child: Text(
                    service.$2,
                    style: const TextStyle(
                      fontWeight: FontWeight.w700,
                      fontSize: 13,
                    ),
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.title, this.action, this.onTap});
  final String title;
  final String? action;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final heading = Semantics(
      header: true,
      child: Text(
        title,
        style: Theme.of(context).textTheme.headlineSmall?.copyWith(
          fontWeight: FontWeight.w800,
          letterSpacing: -0.65,
        ),
      ),
    );
    final actionLabel = action;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: actionLabel == null
          ? heading
          : LayoutBuilder(
              builder: (context, constraints) {
                final button = TextButton.icon(
                  onPressed: onTap,
                  iconAlignment: IconAlignment.end,
                  icon: const Icon(Icons.arrow_forward, size: 17),
                  label: Text(actionLabel),
                );
                return customerTextAdjustedWidth(
                          context,
                          constraints.maxWidth,
                        ) <
                        290
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [heading, button],
                      )
                    : Row(
                        children: [
                          Expanded(child: heading),
                          button,
                        ],
                      );
              },
            ),
    );
  }
}

class _CategoryTiles extends StatelessWidget {
  const _CategoryTiles({required this.categories});
  final List<Category> categories;

  @override
  Widget build(BuildContext context) {
    if (categories.isEmpty) return const SizedBox.shrink();
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = switch (customerTextAdjustedWidth(
          context,
          constraints.maxWidth,
        )) {
          >= 1050 => 10,
          >= 820 => 8,
          >= 600 => 6,
          >= 410 => 5,
          _ => 4,
        };
        final width =
            (constraints.maxWidth - (columns - 1) * 10) / columns - 0.01;
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 10,
            children: [
              for (final category in categories)
                SizedBox(
                  width: width,
                  child: InkWell(
                    onTap: () =>
                        context.go(catalogueLocation(category: category.id)),
                    borderRadius: BorderRadius.circular(15),
                    child: Column(
                      children: [
                        AspectRatio(
                          aspectRatio: 1.16,
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(14),
                            child: BakeryPhoto(category.image),
                          ),
                        ),
                        const SizedBox(height: 7),
                        Text(
                          category.name,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            height: 1.22,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class CategoriesScreen extends StatelessWidget {
  const CategoriesScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final parameters = GoRouterState.of(context).uri.queryParameters;
    return _CatalogueResults(
      key: ValueKey((parameters['category'], parameters['q'])),
      categoryId: parameters['category'] ?? '',
      initialQuery: parameters['q'] ?? '',
    );
  }
}

class _CatalogueResults extends ConsumerStatefulWidget {
  const _CatalogueResults({
    super.key,
    required this.categoryId,
    required this.initialQuery,
  });
  final String categoryId, initialQuery;

  @override
  ConsumerState<_CatalogueResults> createState() => _CatalogueResultsState();
}

class _CatalogueResultsState extends ConsumerState<_CatalogueResults> {
  static const _pageSize = 24;
  late String _query = widget.initialQuery;
  int _visibleProducts = _pageSize;

  @override
  Widget build(BuildContext context) {
    final categories = ref.watch(categoriesProvider);
    final products = ref.watch(productsProvider);
    final categoryName = (categories.valueOrNull ?? [])
        .where((category) => category.id == widget.categoryId)
        .firstOrNull
        ?.name;
    final terms = _query
        .trim()
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((term) => term.isNotEmpty)
        .toList();
    return CustomerPage(
      children: [
        PageHeading(
          cx(context, 'Browse the bakery'),
          subtitle: cx(context, 'Everyday favourites and treats for sharing.'),
        ),
        SearchField(
          key: const ValueKey('catalogue-search'),
          initialQuery: widget.initialQuery,
          category: widget.categoryId,
          onChanged: (value) => setState(() {
            _query = value;
            _visibleProducts = _pageSize;
          }),
        ),
        const SizedBox(height: 15),
        categories.when(
          data: (items) => Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              ChoiceChip(
                label: Text(cx(context, 'All products')),
                selected: widget.categoryId.isEmpty,
                onSelected: (_) => context.go(catalogueLocation(query: _query)),
              ),
              for (final category in items)
                ChoiceChip(
                  label: Text(category.name),
                  selected: widget.categoryId == category.id,
                  onSelected: (_) => context.go(
                    catalogueLocation(query: _query, category: category.id),
                  ),
                ),
            ],
          ),
          loading: () =>
              LinearProgressIndicator(semanticsLabel: cx(context, 'Loading')),
          error: (error, _) => CustomerError(
            error,
            retry: () => ref.invalidate(categoriesProvider),
          ),
        ),
        const SizedBox(height: 22),
        products.when(
          data: (items) {
            final categoryNames = {
              for (final category in categories.valueOrNull ?? <Category>[])
                category.id: category.name,
            };
            final matches = items.where((product) {
              final content =
                  '${product.name} ${product.brand} ${product.description} ${categoryNames[product.categoryId] ?? ''}'
                      .toLowerCase();
              return (widget.categoryId.isEmpty ||
                      product.categoryId == widget.categoryId) &&
                  terms.every(content.contains);
            }).toList();
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _SectionHeader(
                  title: terms.isNotEmpty
                      ? cx(context, 'Search results')
                      : (categoryName ?? cx(context, 'All products')),
                ),
                if (matches.isEmpty)
                  CustomerNotice(
                    icon: Icons.search_off,
                    message: cx(context, 'No products found'),
                    detail: cx(context, 'Try a different search or category.'),
                  )
                else
                  ProductGrid(
                    products: matches.take(_visibleProducts).toList(),
                  ),
                if (matches.length > _visibleProducts) ...[
                  const SizedBox(height: 16),
                  Center(
                    child: OutlinedButton(
                      onPressed: () =>
                          setState(() => _visibleProducts += _pageSize),
                      child: Text(cx(context, 'Show more products')),
                    ),
                  ),
                ],
              ],
            );
          },
          loading: CustomerLoading.new,
          error: (error, _) => CustomerError(
            error,
            retry: () => ref.invalidate(productsProvider),
          ),
        ),
      ],
    );
  }
}

class ProductGrid extends StatelessWidget {
  const ProductGrid({super.key, required this.products});
  final List<Product> products;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = switch (customerTextAdjustedWidth(
          context,
          constraints.maxWidth,
        )) {
          >= 860 => 4,
          >= 570 => 3,
          >= 310 => 2,
          _ => 1,
        };
        final gap = columns >= 3 ? 16.0 : 10.0;
        final width =
            (constraints.maxWidth - (columns - 1) * gap) / columns - 0.01;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final product in products)
              SizedBox(
                width: width,
                child: ProductCard(product: product),
              ),
          ],
        );
      },
    );
  }
}

class ProductCard extends ConsumerWidget {
  const ProductCard({super.key, required this.product});
  final Product product;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final quantity = ref.watch(
      cartProvider.select((cart) => cart[product.id] ?? 0),
    );
    final controller = ref.read(cartProvider.notifier);
    final primary = Theme.of(context).colorScheme.primary;
    final discount = product.mrp > product.price
        ? ((product.mrp - product.price) * 100 ~/ product.mrp)
        : 0;
    void open() => context.push(BakeryRoutes.product(product.id));
    return Material(
      color: panelColor(context),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(17),
        side: BorderSide(color: borderColor(context)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: open,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                AspectRatio(
                  aspectRatio: 1.48,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      BakeryPhoto(product.image),
                      if (discount > 0)
                        Positioned(
                          top: 8,
                          left: 8,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: const Color(0xFFF9E3D8),
                              borderRadius: BorderRadius.circular(7),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 7,
                                vertical: 4,
                              ),
                              child: Text(
                                cx(context, '{percent}% off', {
                                  'percent': discount,
                                }),
                                style: const TextStyle(
                                  color: BakeryColors.orangeDark,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(12, 10, 12, 3),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        product.name,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontWeight: FontWeight.w800,
                          height: 1.18,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        product.size.isEmpty ? product.brand : product.size,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          color: mutedColor(context),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 3, 12, 9),
            child: Wrap(
              spacing: 7,
              runSpacing: 2,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  money(product.price),
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w900,
                  ),
                ),
                if (product.mrp > product.price)
                  Text(
                    money(product.mrp),
                    style: TextStyle(
                      decoration: TextDecoration.lineThrough,
                      fontSize: 11,
                      color: mutedColor(context),
                    ),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: quantity > 0
                ? Align(
                    alignment: Alignment.centerLeft,
                    child: QuantityControl(
                      productName: product.name,
                      quantity: quantity,
                      onRemove: () =>
                          controller.setQuantity(product, quantity - 1),
                      onAdd: quantity >= orderableQuantity(product)
                          ? null
                          : () => controller.add(product),
                    ),
                  )
                : OutlinedButton(
                    key: ValueKey('add-product-${product.id}'),
                    onPressed: product.stock < 1
                        ? null
                        : () => controller.add(product),
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(0, 40),
                      side: BorderSide(
                        color: product.stock < 1
                            ? borderColor(context)
                            : primary.withValues(alpha: 0.45),
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    child: Text(
                      product.stock < 1
                          ? cx(context, 'Sold out')
                          : cx(context, 'Add'),
                      semanticsLabel: product.stock < 1
                          ? null
                          : cx(context, 'Add {product} to cart', {
                              'product': product.name,
                            }),
                      style: const TextStyle(fontWeight: FontWeight.w800),
                    ),
                  ),
          ),
        ],
      ),
    );
  }
}

class ProductScreen extends ConsumerWidget {
  const ProductScreen({super.key, required this.id});
  final String id;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return CustomerPage(
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => context.canPop()
                ? context.pop()
                : context.go(BakeryRoutes.categories),
            icon: const Icon(Icons.arrow_back, size: 18),
            label: Text(cx(context, 'Back to shopping')),
          ),
        ),
        const SizedBox(height: 8),
        ref
            .watch(productsProvider)
            .when(
              data: (items) {
                final product = items
                    .where((product) => product.id == id)
                    .firstOrNull;
                if (product == null) {
                  return CustomerNotice(
                    icon: Icons.inventory_2_outlined,
                    message: cx(context, 'This product is unavailable'),
                  );
                }
                final related = items
                    .where(
                      (item) =>
                          item.id != id &&
                          item.categoryId == product.categoryId,
                    )
                    .take(4)
                    .toList();
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _ProductOverview(key: ValueKey(id), product: product),
                    ProductShareView(
                      productId: product.id,
                      title: product.name,
                    ),
                    if (related.isNotEmpty) ...[
                      const SizedBox(height: 28),
                      _SectionHeader(title: cx(context, 'You might also like')),
                      ProductGrid(products: related),
                    ],
                  ],
                );
              },
              loading: CustomerLoading.new,
              error: (error, _) => CustomerError(
                error,
                retry: () => ref.invalidate(productsProvider),
              ),
            ),
      ],
    );
  }
}

class _ProductOverview extends ConsumerStatefulWidget {
  const _ProductOverview({super.key, required this.product});
  final Product product;

  @override
  ConsumerState<_ProductOverview> createState() => _ProductOverviewState();
}

class _ProductOverviewState extends ConsumerState<_ProductOverview> {
  int _requested = 1;

  @override
  Widget build(BuildContext context) {
    final product = widget.product;
    final current = ref.watch(
      cartProvider.select((cart) => cart[product.id] ?? 0),
    );
    final available = orderableQuantity(product) - current;
    final quantity = _requested.clamp(1, available < 1 ? 1 : available);
    final photo = AspectRatio(
      aspectRatio: 1.35,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(18),
        child: BakeryPhoto(product.image),
      ),
    );
    final information = BakeryPanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (product.brand.isNotEmpty)
            Text(
              product.brand,
              style: TextStyle(
                color: mutedColor(context),
                fontWeight: FontWeight.bold,
              ),
            ),
          PageHeading(
            product.name,
            subtitle: product.size.isEmpty ? null : product.size,
          ),
          Wrap(
            spacing: 13,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                money(product.price),
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w900,
                ),
              ),
              if (product.mrp > product.price)
                Text(
                  'MRP ${money(product.mrp)}',
                  style: TextStyle(
                    decoration: TextDecoration.lineThrough,
                    color: mutedColor(context),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              _DietLabel(vegetarian: product.vegetarian),
              Chip(
                visualDensity: VisualDensity.compact,
                label: Text(
                  product.stock > 0
                      ? cx(context, 'In stock')
                      : cx(context, 'Sold out'),
                ),
              ),
            ],
          ),
          if (product.description.isNotEmpty) ...[
            const SizedBox(height: 13),
            Text(product.description),
          ],
          if (product.ingredients.isNotEmpty) ...[
            const SizedBox(height: 13),
            Text('${cx(context, 'Ingredients')}\n${product.ingredients}'),
          ],
          if (product.allergens.isNotEmpty) ...[
            const SizedBox(height: 9),
            Text(
              '${cx(context, 'Allergens')}\n${product.allergens}',
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
          ],
          const SizedBox(height: 18),
          Wrap(
            runSpacing: 8,
            spacing: 12,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (available > 0)
                QuantityControl(
                  productName: product.name,
                  quantity: quantity,
                  onRemove: quantity <= 1
                      ? null
                      : () => setState(() => _requested = quantity - 1),
                  onAdd: quantity >= available
                      ? null
                      : () => setState(() => _requested = quantity + 1),
                ),
              FilledButton.icon(
                key: const ValueKey('product-detail-add'),
                icon: const Icon(Icons.shopping_bag_outlined),
                onPressed: available <= 0
                    ? null
                    : () {
                        ref
                            .read(cartProvider.notifier)
                            .add(product, quantity: quantity);
                        setState(() => _requested = 1);
                        notifyCustomer(
                          context,
                          cx(context, '{product} added to cart', {
                            'product': product.name,
                          }),
                        );
                      },
                label: Text(
                  product.stock == 0
                      ? cx(context, 'Sold out')
                      : (available <= 0
                            ? cx(context, 'All available stock in cart')
                            : cx(context, 'Add to cart')),
                ),
              ),
              if (current > 0)
                TextButton(
                  onPressed: () => context.go(BakeryRoutes.cart),
                  child: Text(
                    cx(context, 'View cart · {count}', {'count': current}),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
    return LayoutBuilder(
      builder: (context, constraints) =>
          customerTextAdjustedWidth(context, constraints.maxWidth) >= 700
          ? Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: photo),
                const SizedBox(width: 24),
                Expanded(child: information),
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [photo, const SizedBox(height: 14), information],
            ),
    );
  }
}

class _DietLabel extends StatelessWidget {
  const _DietLabel({required this.vegetarian});
  final bool vegetarian;

  @override
  Widget build(BuildContext context) {
    final color = vegetarian
        ? const Color(0xFF438047)
        : const Color(0xFFAA503F);
    return Chip(
      visualDensity: VisualDensity.compact,
      avatar: Icon(Icons.circle, size: 11, color: color),
      label: Text(
        vegetarian ? cx(context, 'Vegetarian') : cx(context, 'Non-vegetarian'),
      ),
    );
  }
}
