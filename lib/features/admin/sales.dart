part of 'admin.dart';

final _posCatalogCodes = FutureProvider.autoDispose<Map<String, _OpsRow>>((
  ref,
) async {
  final client = ref.watch(connectedClientProvider);
  if (client == null) return {};
  try {
    final rows = _retailRows(await client.rpc('list_counter_catalogue_codes'));
    return {for (final row in rows) row['product_id'] as String: row};
  } on PostgrestException catch (error) {
    if (error.code == 'PGRST202' || error.code == '42883') return {};
    rethrow;
  }
});

final _posShortcuts = FutureProvider.autoDispose<_OpsRow?>((ref) async {
  final client = ref.watch(connectedClientProvider);
  if (client == null) return null;
  try {
    return _retailMap(await client.rpc('get_my_counter_shortcuts'));
  } on PostgrestException catch (error) {
    if (error.code == 'PGRST202' || error.code == '42883') return null;
    rethrow;
  }
});

class _Counter extends ConsumerStatefulWidget {
  const _Counter({required this.copy, this.autofocusBarcode = false});
  final _Copy copy;
  final bool autofocusBarcode;

  @override
  ConsumerState<_Counter> createState() => _CounterState();
}

class _CounterState extends ConsumerState<_Counter> {
  final _items = <String, int>{};
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  String _query = '';
  String _idempotencyKey = _requestId();
  PaymentMethod _payment = PaymentMethod.cash;
  CheckoutRequest? _confirmedRequest;
  Map<String, dynamic>? _confirmedRetail;
  final _units = <String, Map<String, dynamic>>{};
  String _retailMethod = 'cash';
  String? _retailAccount;
  Map<String, dynamic>? _selectedAccount;

  RetailRequestStore? _retailRequests;
  CounterShortcutStore? _shortcutStore;
  List<String> _favorites = const [];
  int _visibleProducts = 28;
  bool _restoringRetail = false;

  bool get _editing =>
      !_busy &&
      !_restoringRetail &&
      _confirmedRetail == null &&
      _confirmedRequest == null;

  @override
  void initState() {
    super.initState();
    final staff = ref.read(connectedClientProvider)?.auth.currentUser?.id;
    if (staff != null) {
      final scope = _offlineCounterScope(staff);
      _retailRequests = RetailRequestStore(scope, 'sale');
      _shortcutStore = CounterShortcutStore(scope);
      _shortcutStore!
          .favorites()
          .then((favorites) {
            if (mounted && _favorites.isEmpty) {
              setState(() => _favorites = favorites);
            }
          })
          .catchError((Object _) {});
      _restoringRetail = true;
      _restoreRetail();
    }
  }

  Future<void> _restoreRetail() async {
    try {
      final pending = await _retailRequests!.read();
      if (mounted) setState(() => _confirmedRetail = pending);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(error.toString())));
      }
    } finally {
      if (mounted) setState(() => _restoringRetail = false);
    }
  }

  int _multiple(String productId) =>
      _units[productId]?['base_quantity'] as int? ?? 1;

  int _limit(Product product) =>
      math.min(product.stock, 99) ~/ _multiple(product.id);
  bool _busy = false;

  @override
  void dispose() {
    _search.dispose();
    _searchFocus.dispose();
    super.dispose();
  }

  Future<void> _toggleFavorite(String product) async {
    final store = _shortcutStore;
    if (store == null) return;
    final current = _favorites;
    final next = [
      if (!current.contains(product)) product,
      ...current.where((id) => id != product),
    ].take(8).toList();
    setState(() => _favorites = next);
    try {
      await store.save(next);
    } catch (_) {
      if (!mounted || _favorites != next) return;
      setState(() => _favorites = current);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(widget.copy('Try again'))));
    }
  }

  void _addProduct(Product product) {
    final quantity = _items[product.id] ?? 0;
    if (_editing && quantity < _limit(product)) _change(product, quantity + 1);
  }

  Future<void> _recentSale(BakeryOrder order) => _showAdminDialog<void>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text('${_orderNumber(order.id)} · ${money(order.quote.total)}'),
      content: Text(_dateTimeLabel(order.createdAt)),
      actions: [
        _ReceiptButton(order: order, copy: widget.copy),
        _CounterPdfMenu(order: order, copy: widget.copy),
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(),
          child: Text(widget.copy('Close')),
        ),
      ],
    ),
  );

  void _addBarcode(
    String raw,
    List<Product> products, {
    bool reportMissing = true,
  }) {
    final barcode = raw.trim();
    if (!_editing || barcode.isEmpty) return;
    final codes = ref.read(_posCatalogCodes).valueOrNull ?? const {};
    final matchingBarcode = products
        .where(
          (product) =>
              product.barcode == barcode ||
              (codes[product.id]?['barcodes'] as List?)?.contains(barcode) ==
                  true,
        )
        .firstOrNull;
    final normalized = barcode.toLowerCase();
    final product =
        matchingBarcode ??
        products
            .where(
              (product) =>
                  (codes[product.id]?['sku'] as String?)?.toLowerCase() ==
                  normalized,
            )
            .firstOrNull;
    if (product == null && !reportMissing) return;
    final quantity = product == null ? 0 : _items[product.id] ?? 0;
    final canAdd =
        product != null && product.active && quantity < _limit(product);
    if (canAdd) _change(product, quantity + 1);
    _search.clear();
    setState(() => _query = '');
    _searchFocus.requestFocus();
    final copy = widget.copy;
    final canRegister =
        product == null &&
        ref.read(userProvider).valueOrNull?.can('inventory') == true &&
        RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,79}$').hasMatch(barcode);
    final message = product == null
        ? copy('Barcode does not match a product.')
        : canAdd
        ? '${copy('Added to bill')} · ${product.name}'
        : copy('No additional stock is available for this item.');
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message),
        action: canRegister
            ? SnackBarAction(
                label: copy('Add product'),
                onPressed: () => _registerUnknownBarcode(barcode),
              )
            : null,
      ),
    );
  }

  Future<void> _registerUnknownBarcode(String barcode) async {
    await _perform(context, () async {
      final categories = await ref.read(categoriesProvider.future);
      if (!mounted) return;
      if (categories.isEmpty) {
        throw BakeryException(widget.copy('Add a category first.'));
      }
      if (ref.read(userProvider).valueOrNull?.can('inventory') != true) return;
      await _showInventoryProductEditor(
        context,
        ref,
        widget.copy,
        categories,
        initialBarcode: barcode,
      );
    });
  }

  Future<void> _scan(List<Product> products) async {
    final barcode = await _showAdminDialog<String>(
      context: context,
      builder: (_) => _CameraBarcodeDialog(copy: widget.copy),
    );
    if (mounted && barcode != null) _addBarcode(barcode, products);
  }

  void _change(Product product, int quantity) {
    setState(() {
      if (quantity == 0) {
        _items.remove(product.id);
      } else {
        _items[product.id] = quantity;
      }
      _resetRequest();
    });
  }

  void _resetRequest() {
    _idempotencyKey = _requestId();
    _confirmedRequest = null;
  }

  Future<BakeryOrder?> _recordRetail() async {
    final copy = widget.copy;
    final products = ref.read(adminProductsProvider).valueOrNull ?? const [];
    final byId = {for (final product in products) product.id: product};
    final client = ref.read(connectedClientProvider)!;
    if (_confirmedRetail == null) {
      if (_retailMethod == 'mixed' &&
          ref.read(_mixedCounterEnabled).valueOrNull != true) {
        _retailMethod = 'cash';
      }
      final estimates = <String, int>{};
      for (final item in _items.entries) {
        final product = byId[item.key];
        if (product == null ||
            !product.active ||
            item.value > _limit(product)) {
          throw BakeryException(
            copy('Update the bill to match available stock.'),
          );
        }
        estimates[item.key] = product.price * item.value * _multiple(item.key);
      }
      final total = estimates.values.fold(0, (sum, value) => sum + value);
      final accountSale = const {
        'udhar',
        'store_credit',
      }.contains(_retailMethod);
      if (accountSale && _retailAccount == null) {
        throw BakeryException(
          copy('Choose an active approved customer account.'),
        );
      }
      final Map<String, dynamic> payment;
      if (_retailMethod == 'mixed') {
        final split = await _showAdminDialog<Map<String, dynamic>>(
          context: context,
          builder: (_) => _MixedTenderDialog(copy: copy, total: total),
        );
        if (split == null || !mounted) return null;
        payment = split;
      } else {
        final confirmed = await _reviewCounterPayment(
          context,
          copy,
          total,
          _retailMethod,
          accountSale: accountSale,
        );
        if (confirmed != true || !mounted) return null;
        payment = {
          'p_tender': _retailMethod,
          'p_account_id': accountSale ? _retailAccount : null,
        };
      }
      _confirmedRetail = {
        'p_request_id': _idempotencyKey,
        'p_lines': [
          for (final item in _items.entries)
            {
              'product_id': item.key,
              'unit_id': _units[item.key]?['id'],
              'quantity': item.value,
              'base_quantity': _multiple(item.key),
            },
        ],
        'p_expected_total': total,
        ...payment,
      };
    }
    try {
      await _retailRequests?.save(_confirmedRetail!);
      final result = _retailMap(
        await client.rpc(
          _confirmedRetail!.containsKey('p_tenders')
              ? 'place_mixed_counter_order'
              : 'place_retail_counter_order',
          params: _confirmedRetail!,
        ),
      );
      final order = readOrder(result);
      await _retailRequests?.clear();
      return order;
    } on PostgrestException catch (error) {
      if (_confirmedRetailRejected(error)) {
        await _retailRequests?.clear();
        _confirmedRetail = null;
        if (!mounted) rethrow;
        ref.invalidate(_retailOptions);
        _refreshProducts(ref);
      }
      rethrow;
    }
  }

  Future<void> _complete() async {
    if (_busy ||
        _restoringRetail ||
        (_items.isEmpty && _confirmedRetail == null)) {
      return;
    }
    setState(() => _busy = true);
    final repository = ref.read(repositoryProvider);
    final request =
        _confirmedRequest ??
        CheckoutRequest(
          items: Map.unmodifiable(_items),
          fulfillment: Fulfillment.counter,
          requestId: _idempotencyKey,
          payment: _payment,
        );
    final copy = widget.copy;
    final retail =
        _confirmedRetail != null ||
        (_confirmedRequest == null &&
            ref.read(_retailCounterEnabled).valueOrNull == true);
    try {
      if (!retail && _confirmedRequest == null) {
        final quote = await repository.quote(request);
        if (!mounted) return;
        final confirmed = await _reviewCounterPayment(
          context,
          copy,
          quote.total,
          _payment.name,
        );
        if (confirmed != true || !mounted) return;
        _confirmedRequest = request;
      }
      final order = retail
          ? await _recordRetail()
          : await repository.placeOrder(request);
      if (order == null || !mounted) return;
      setState(() {
        _items.clear();
        _confirmedRetail = null;
        _retailAccount = null;
        _selectedAccount = null;
        _retailMethod = 'cash';
        _resetRequest();
      });
      _refreshProducts(ref);
      ref.invalidate(_posShortcuts);
      if (retail) ref.invalidate(_retailOptions);
      await _showAdminDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(copy('Sale completed')),
          content: Text(
            '${_orderNumber(order.id)} · ${money(order.quote.total)}',
          ),
          actions: [
            TextButton(
              onPressed: () => _perform(
                context,
                () => Clipboard.setData(
                  ClipboardData(
                    text: _orderSummary(
                      order,
                      copy,
                      storeName: ref.read(storeNameProvider),
                    ),
                  ),
                ),
                success: copy('Order summary copied.'),
              ),
              child: Text(copy('Copy order summary')),
            ),
            _ReceiptButton(order: order, copy: copy),
            FilledButton(
              onPressed: () => Navigator.pop(context),
              child: Text(copy('Close')),
            ),
          ],
        ),
      );
    } catch (error) {
      if (mounted) {
        if (!retail &&
            (error is BakeryException ||
                error is PostgrestException &&
                    _confirmedRetailRejected(error))) {
          _confirmedRequest = null;
          _refreshProducts(ref);
        }
        final message = error is PostgrestException
            ? error.message
            : error.toString();
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(copy(message))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final copy = widget.copy;
    final retail = ref.watch(_retailCounterEnabled).valueOrNull == true;
    final options = retail ? ref.watch(_retailOptions).valueOrNull : null;
    final mixed = retail && ref.watch(_mixedCounterEnabled).valueOrNull == true;
    final canConfigure =
        ref.watch(userProvider).valueOrNull?.can('settings') == true;
    final accounts = _retailRows(options?['accounts']);
    final codes = ref.watch(_posCatalogCodes).valueOrNull ?? const {};
    final shortcuts = ref.watch(_posShortcuts).valueOrNull;
    final popular =
        (shortcuts?['popular_product_ids'] as List?)?.whereType<String>() ??
        const [];
    final recent = _retailRows(shortcuts?['recent']);
    final units = _retailRows(options?['units']);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Heading(
          title: copy('Counter billing'),
          subtitle: copy(
            'Record an in-store sale against the same inventory used online.',
          ),
        ),
        _Read(
          value: ref.watch(adminProductsProvider),
          retry: () => ref.invalidate(adminProductsProvider),
          copy: copy,
          builder: (products) {
            final saleProducts = products.where(
              (product) => product.active && product.stock > 0,
            );
            final matches = saleProducts.where((product) {
              final details = codes[product.id];
              final aliases = (details?['barcodes'] as List?)?.join(' ') ?? '';
              final sku = details?['sku'] as String? ?? '';
              return '${product.name} ${product.barcode} $sku $aliases'
                  .toLowerCase()
                  .contains(_query);
            }).toList();
            final byId = {for (final product in products) product.id: product};
            List<Product> quick(Iterable<String> ids) => [
              for (final id in ids)
                if (byId[id] case final product?
                    when product.active && product.stock > 0)
                  product,
            ];
            Widget shortcuts(String title, List<Product> items) => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const SizedBox(height: 10),
                Text(
                  copy(title),
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    for (final product in items)
                      ActionChip(
                        label: Text(product.name),
                        onPressed:
                            !_editing ||
                                (_items[product.id] ?? 0) >= _limit(product)
                            ? null
                            : () => _addProduct(product),
                      ),
                  ],
                ),
              ],
            );
            final invalid = _items.entries.any((entry) {
              final product = byId[entry.key];
              return product == null ||
                  !product.active ||
                  entry.value > _limit(product);
            });
            return _TwoPanels(
              left: _Panel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(child: _PanelTitle(copy('Products'))),
                        if (retail && options != null && canConfigure)
                          TextButton(
                            onPressed: _editing
                                ? () => _showAdminDialog<void>(
                                    context: context,
                                    builder: (_) => _RetailOptionsDialog(
                                      products: products,
                                      copy: copy,
                                    ),
                                  )
                                : null,
                            child: Text(copy('Retail setup')),
                          ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _search,
                      focusNode: _searchFocus,
                      autofocus: widget.autofocusBarcode,
                      enabled: _editing,
                      textInputAction: TextInputAction.search,
                      onSubmitted: (value) => _addBarcode(
                        value,
                        products,
                        reportMissing: RegExp(
                          r'^[0-9]{4,}$',
                        ).hasMatch(value.trim()),
                      ),
                      onChanged: (value) => setState(() {
                        _query = value.toLowerCase().trim();
                        _visibleProducts = 28;
                      }),
                      decoration: InputDecoration(
                        hintText: copy('Search products or scan a barcode'),
                        prefixIcon: const Icon(Icons.search),
                        suffixIcon: _canUseCameraScanner
                            ? IconButton(
                                tooltip: copy('Scan barcode'),
                                onPressed: _editing
                                    ? () => _scan(products)
                                    : null,
                                icon: const Icon(Icons.qr_code_scanner),
                              )
                            : null,
                      ),
                    ),
                    if (_query.isEmpty && quick(_favorites).isNotEmpty)
                      shortcuts('Favorites', quick(_favorites)),
                    if (_query.isEmpty && quick(popular).isNotEmpty)
                      shortcuts('Frequently sold', quick(popular)),
                    if (_query.isEmpty && recent.isNotEmpty)
                      ExpansionTile(
                        key: const PageStorageKey('pos-recent-sales'),
                        tilePadding: EdgeInsets.zero,
                        title: Text(copy('Recent counter bills')),
                        children: [
                          for (final record in recent)
                            ListTile(
                              title: Text(
                                '${_orderNumber(record['id'] as String)} · ${money(readOrder(record).quote.total)}',
                              ),
                              onTap: () => _recentSale(readOrder(record)),
                            ),
                        ],
                      ),
                    if (matches.isEmpty)
                      _Empty(copy('No products are available.')),
                    for (final product in matches.take(_visibleProducts))
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(product.name),
                        leading: _shortcutStore == null
                            ? null
                            : IconButton(
                                icon: Icon(
                                  _favorites.contains(product.id)
                                      ? Icons.star
                                      : Icons.star_outline,
                                ),
                                tooltip: copy(
                                  _favorites.contains(product.id)
                                      ? 'Remove from favorites'
                                      : 'Add to favorites',
                                ),
                                onPressed: !_editing
                                    ? null
                                    : () => _toggleFavorite(product.id),
                              ),
                        subtitle: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${money(product.price * _multiple(product.id))} · ${product.stock} ${copy('Stock').toLowerCase()}',
                            ),
                            if (retail)
                              _CounterUnitSelection(
                                units: units
                                    .where(
                                      (unit) =>
                                          unit['active'] == true &&
                                          unit['product_id'] == product.id,
                                    )
                                    .toList(),
                                selected: _units[product.id],
                                copy: copy,
                                enabled:
                                    _editing && !_items.containsKey(product.id),
                                onChanged: (unit) => setState(() {
                                  if (unit == null) {
                                    _units.remove(product.id);
                                  } else {
                                    _units[product.id] = unit;
                                  }
                                }),
                              ),
                          ],
                        ),
                        trailing: IconButton(
                          icon: const Icon(Icons.add),
                          tooltip: '${copy('Add to bill')} · ${product.name}',
                          onPressed:
                              !_editing ||
                                  (_items[product.id] ?? 0) >= _limit(product)
                              ? null
                              : () => _change(
                                  product,
                                  (_items[product.id] ?? 0) + 1,
                                ),
                        ),
                      ),
                    if (matches.length > _visibleProducts)
                      OutlinedButton(
                        onPressed: () => setState(() => _visibleProducts += 28),
                        child: Text(copy('Show more products')),
                      ),
                  ],
                ),
              ),
              right: _Panel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _PanelTitle(copy('Current bill')),
                    if (_confirmedRetail != null || _confirmedRequest != null)
                      _Empty(
                        copy(
                          'A confirmed sale is waiting to be reconciled. Retry before taking payment again.',
                        ),
                      )
                    else if (_items.isEmpty)
                      _Empty(copy('No products added to the bill.'))
                    else ...[
                      for (final entry in _items.entries)
                        _CounterLine(
                          product: byId[entry.key],
                          quantity: entry.value,
                          label: _units[entry.key]?['label'] as String?,
                          multiple: _multiple(entry.key),
                          copy: copy,
                          onChange: !_editing
                              ? null
                              : (quantity) {
                                  final product = byId[entry.key];
                                  if (product != null) {
                                    _change(product, quantity);
                                  } else {
                                    setState(() {
                                      _items.remove(entry.key);
                                      _resetRequest();
                                    });
                                  }
                                },
                        ),
                      const Divider(height: 20),
                      _AmountRow(
                        copy('Total'),
                        _items.entries.fold(
                          0,
                          (total, entry) =>
                              total +
                              (byId[entry.key]?.price ?? 0) *
                                  entry.value *
                                  _multiple(entry.key),
                        ),
                        strong: true,
                      ),
                    ],
                    const SizedBox(height: 12),
                    if (retail) ...[
                      DropdownButtonFormField<String>(
                        initialValue: _retailMethod == 'mixed' && !mixed
                            ? 'cash'
                            : _retailMethod,
                        key: ValueKey((mixed, _retailMethod)),
                        isExpanded: true,
                        decoration: InputDecoration(
                          labelText: copy('Payment method'),
                        ),
                        items: [
                          for (final method in [
                            ..._counterTenders,
                            if (mixed) 'mixed',
                          ])
                            DropdownMenuItem(
                              value: method,
                              child: Text(_retailTenderLabel(copy, method)),
                            ),
                        ],
                        onChanged: _editing
                            ? (value) => setState(() {
                                _retailMethod = value ?? 'cash';
                                _retailAccount = null;
                                _selectedAccount = null;
                              })
                            : null,
                      ),
                      if (const {
                        'udhar',
                        'store_credit',
                      }.contains(_retailMethod)) ...[
                        if (accounts.isEmpty)
                          OutlinedButton(
                            onPressed: !_editing
                                ? null
                                : () async {
                                    final account = await _findCounterAccount(
                                      context,
                                      copy,
                                    );
                                    if (!mounted || account == null) return;
                                    setState(() {
                                      _retailAccount = account['id'] as String;
                                      _selectedAccount = account;
                                    });
                                  },
                            child: Text(
                              _selectedAccount == null
                                  ? copy('Add a customer account by email')
                                  : _retailAccountLabel(_selectedAccount!),
                            ),
                          )
                        else
                          DropdownButtonFormField<String>(
                            isExpanded: true,
                            key: ValueKey(_retailMethod),
                            initialValue: _retailAccount,
                            decoration: InputDecoration(
                              labelText: copy('Customer account'),
                            ),
                            items: [
                              for (final account in accounts)
                                DropdownMenuItem(
                                  value: account['id'] as String,
                                  child: Text(
                                    '${_retailAccountLabel(account)} · ${money(_retailMethod == 'udhar' ? (account['limit'] as int) - (account['udhar_balance'] as int) : account['store_credit'] as int)}',
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                            ],
                            onChanged: _editing
                                ? (value) =>
                                      setState(() => _retailAccount = value)
                                : null,
                          ),
                      ],
                    ] else
                      DropdownButtonFormField<PaymentMethod>(
                        initialValue: _payment,
                        isExpanded: true,
                        decoration: InputDecoration(
                          labelText: copy('Payment method'),
                        ),
                        items: [
                          for (final method in PaymentMethod.values)
                            DropdownMenuItem(
                              value: method,
                              child: Text(copy(method.label)),
                            ),
                        ],
                        onChanged: !_editing
                            ? null
                            : (value) {
                                if (value != null) {
                                  setState(() {
                                    _payment = value;
                                    _resetRequest();
                                  });
                                }
                              },
                      ),
                    const SizedBox(height: 12),
                    if (invalid)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Text(
                          copy('Update the bill to match available stock.'),
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                      ),
                    FilledButton(
                      onPressed:
                          _busy ||
                              _restoringRetail ||
                              (_items.isEmpty && _confirmedRetail == null) ||
                              (invalid &&
                                  _confirmedRequest == null &&
                                  _confirmedRetail == null)
                          ? null
                          : _complete,
                      child: _busy
                          ? const SizedBox.square(
                              dimension: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Text(copy('Complete sale')),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ],
    );
  }
}

class _CounterLine extends StatelessWidget {
  const _CounterLine({
    required this.product,
    required this.quantity,
    required this.copy,
    required this.onChange,
    required this.label,
    required this.multiple,
  });
  final Product? product;
  final int quantity;
  final String? label;
  final int multiple;
  final _Copy copy;
  final ValueChanged<int>? onChange;

  Future<void> _editQuantity(BuildContext context, int maximum) async {
    var next = quantity;
    final accepted = await _showAdminDialog<int>(
      context: context,
      builder: (_) => StatefulBuilder(
        builder: (context, setState) => AlertDialog(
          title: Text(copy('Quantity')),
          content: TextFormField(
            autofocus: true,
            initialValue: '$quantity',
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            onChanged: (value) =>
                setState(() => next = int.tryParse(value) ?? -1),
            decoration: InputDecoration(labelText: copy('Quantity')),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(copy('Cancel')),
            ),
            FilledButton(
              onPressed: next < 0 || next > maximum
                  ? null
                  : () => Navigator.pop(context, next),
              child: Text(copy('Save')),
            ),
          ],
        ),
      ),
    );
    if (context.mounted && accepted != null) onChange?.call(accepted);
  }

  @override
  Widget build(BuildContext context) {
    final item = product;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _AmountRow(
          item == null
              ? copy('Product unavailable')
              : label == null
              ? item.name
              : '${item.name} · $label',
          (item?.price ?? 0) * quantity * multiple,
        ),
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            IconButton(
              tooltip: copy(
                quantity == 1 || item == null ? 'Remove' : 'Decrease quantity',
              ),
              onPressed: onChange == null
                  ? null
                  : () => onChange!(quantity - 1),
              icon: Icon(
                quantity == 1 || item == null
                    ? Icons.delete_outline
                    : Icons.remove,
              ),
            ),
            TextButton(
              onPressed: item == null || onChange == null
                  ? null
                  : () => _editQuantity(
                      context,
                      math.min(item.stock, 99) ~/ multiple,
                    ),
              child: Text('$quantity'),
            ),
            IconButton(
              tooltip: copy('Increase quantity'),
              onPressed:
                  onChange != null &&
                      item != null &&
                      item.active &&
                      quantity < math.min(item.stock, 99) ~/ multiple
                  ? () => onChange!(quantity + 1)
                  : null,
              icon: const Icon(Icons.add),
            ),
          ],
        ),
      ],
    );
  }
}

class _SalesTotals {
  _SalesTotals(Iterable<BakeryOrder> sales) {
    for (final order in sales) {
      revenue += order.quote.total;
      delivery += order.quote.delivery;
      grossProfit += order.quote.subtotal - order.quote.discount;
      for (final line in order.lines) {
        grossProfit -= line.unitCost * line.quantity;
      }
      if (order.fulfillment == Fulfillment.counter) {
        counter += order.quote.total;
      } else {
        online += order.quote.total;
      }
      count++;
    }
  }

  int revenue = 0;
  int delivery = 0;
  int grossProfit = 0;
  int counter = 0;
  int online = 0;
  int count = 0;

  int get average => count == 0 ? 0 : (revenue + count ~/ 2) ~/ count;
}

class _ProductSales {
  _ProductSales(this.name);
  final String name;
  int quantity = 0;
  int revenue = 0;
  int margin = 0;

  static Iterable<_ProductSales> from(Iterable<BakeryOrder> sales) {
    final products = <String, _ProductSales>{};
    for (final order in sales) {
      final discount = BigInt.from(order.quote.discount);
      final subtotal = BigInt.from(order.quote.subtotal);
      var runningRevenue = 0;
      var allocatedDiscount = 0;
      for (final line in order.lines) {
        final product = products.putIfAbsent(
          line.productId,
          () => _ProductSales(line.name),
        );
        runningRevenue += line.total;
        var net = line.total;
        // Accumulating rounded shares assigns the full order discount in paise.
        if (discount > BigInt.zero && subtotal > BigInt.zero) {
          final share = (BigInt.from(runningRevenue) * discount ~/ subtotal)
              .toInt();
          net -= share - allocatedDiscount;
          allocatedDiscount = share;
        }
        product.revenue += net;
        product.margin += net - line.quantity * line.unitCost;
        product.quantity += line.quantity;
      }
    }
    return products.values;
  }
}

DateTime _completedAt(BakeryOrder order) =>
    order.history
        .where((event) => event.status == OrderStatus.delivered)
        .lastOrNull
        ?.at ??
    order.createdAt;

enum _SalesWindow {
  today('Today', 1),
  week('Last 7 days', 7),
  month('Last 30 days', 30);

  const _SalesWindow(this.label, this.days);
  final String label;
  final int days;
}

class _Reports extends ConsumerStatefulWidget {
  const _Reports({required this.copy, this.startToday = false});
  final _Copy copy;
  final bool startToday;

  @override
  ConsumerState<_Reports> createState() => _ReportsState();
}

class _ReportsState extends ConsumerState<_Reports> {
  late _SalesWindow _window = widget.startToday
      ? _SalesWindow.today
      : _SalesWindow.week;
  bool _exporting = false;

  Future<void> _export(List<BakeryOrder> orders) async {
    if (_exporting) return;
    setState(() => _exporting = true);
    final copy = widget.copy;
    try {
      final rows = [
        [
          'order_id',
          'completed_at_ist',
          'channel',
          'payment_method',
          'paid',
          'subtotal_paise',
          'discount_paise',
          'delivery_fee_paise',
          'revenue_paise',
          'gross_profit_paise',
        ],
        for (final order in orders)
          [
            order.id,
            _dateTimeLabel(_completedAt(order)),
            order.fulfillment.name,
            order.payment.name,
            order.paid,
            order.quote.subtotal,
            order.quote.discount,
            order.quote.delivery,
            order.quote.total,
            _SalesTotals([order]).grossProfit,
          ],
      ];
      final csv = rows.map((row) => row.map(_csvCell).join(',')).join('\r\n');
      final saved = await FilePicker.platform.saveFile(
        dialogTitle: copy('Export CSV'),
        fileName: 'bakery-sales-${_window.name}.csv',
        type: FileType.custom,
        allowedExtensions: const ['csv'],
        bytes: Uint8List.fromList(utf8.encode('$csv\r\n')),
      );
      if (mounted && saved != null) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(copy('CSV exported.'))));
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(error.toString())));
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final copy = widget.copy;
    final today = _storeDay(DateTime.now());
    final start = today.subtract(Duration(days: _window.days - 1));
    return _Read(
      value: ref.watch(adminOrdersProvider),
      retry: () => ref.invalidate(adminOrdersProvider),
      copy: copy,
      builder: (orders) {
        final sales = orders.where((order) {
          final date = _storeDay(_completedAt(order));
          return _isSale(order) &&
              !date.isBefore(start) &&
              !date.isAfter(today);
        }).toList()..sort((a, b) => _completedAt(b).compareTo(_completedAt(a)));
        final summary = _SalesTotals(sales);
        final products = _ProductSales.from(sales).toList()
          ..sort((a, b) => b.revenue.compareTo(a.revenue));
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _Heading(
              title: copy('Reports'),
              subtitle: copy(
                'Completed sales use the bakery’s local time in Surat.',
              ),
              actions: [
                OutlinedButton.icon(
                  onPressed: _exporting || sales.isEmpty
                      ? null
                      : () => _export(sales),
                  icon: const Icon(Icons.download_outlined),
                  label: Text(copy('Export CSV')),
                ),
              ],
            ),
            Wrap(
              spacing: 8,
              children: [
                for (final window in _SalesWindow.values)
                  ChoiceChip(
                    label: Text(copy(window.label)),
                    selected: _window == window,
                    onSelected: (_) => setState(() => _window = window),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            _MetricGrid(
              values: [
                (
                  copy('Revenue'),
                  money(summary.revenue),
                  Icons.currency_rupee,
                  const Color(0xFFF9DCCA),
                ),
                (
                  copy('Estimated gross profit'),
                  money(summary.grossProfit),
                  Icons.trending_up,
                  const Color(0xFFE8DFF0),
                ),
                (
                  copy('Sales'),
                  '${summary.count}',
                  Icons.receipt_long,
                  const Color(0xFFF3E4CB),
                ),
                (
                  copy('Average order value'),
                  money(summary.average),
                  Icons.assessment_outlined,
                  const Color(0xFFF7E0BC),
                ),
                (
                  copy('Delivery fees billed'),
                  money(summary.delivery),
                  Icons.local_shipping_outlined,
                  const Color(0xFFDDE9D9),
                ),
              ],
            ),
            const SizedBox(height: 16),
            _Panel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _AmountRow(copy('Online sales'), summary.online),
                  _AmountRow(copy('Counter sales'), summary.counter),
                  const SizedBox(height: 6),
                  Text(
                    copy(
                      'Gross profit deducts product costs and discounts. Delivery expenses are tracked separately when available.',
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            _Panel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _PanelTitle(copy('Product sales')),
                  Text(
                    copy(
                      'Each product’s revenue and margin include its share of order discounts.',
                    ),
                  ),
                  if (products.isEmpty)
                    _Empty(copy('No completed sales in this period.')),
                  for (final product in products)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(product.name),
                      subtitle: Text(
                        '${copy('Units')} ${product.quantity} · ${copy('Estimated margin')} ${money(product.margin)}',
                      ),
                      trailing: Text(money(product.revenue)),
                    ),
                ],
              ),
            ),
            _DeliveryReport(copy: copy, start: start, end: today),
          ],
        );
      },
    );
  }
}

String _csvCell(Object value) {
  var text = value.toString();
  if (value is String &&
      (RegExp(r'^[=+\-@]').hasMatch(text.trimLeft()) ||
          RegExp(r'^[\t\r\n]').hasMatch(text))) {
    text = "'$text";
  }
  return '"${text.replaceAll('"', '""')}"';
}
