part of 'admin.dart';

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

  RetailRequestStore? _retailRequests;
  bool _restoringRetail = false;

  bool get _editing => !_busy && !_restoringRetail && _confirmedRetail == null;

  @override
  void initState() {
    super.initState();
    final staff = ref.read(connectedClientProvider)?.auth.currentUser?.id;
    if (staff != null) {
      _retailRequests = RetailRequestStore(_offlineCounterScope(staff), 'sale');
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

  void _addBarcode(
    String raw,
    List<Product> products, {
    bool reportMissing = true,
  }) {
    final barcode = raw.trim();
    if (!_editing || barcode.isEmpty) return;
    final product = products
        .where((product) => product.barcode == barcode)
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
    final message = product == null
        ? copy('Barcode does not match a product.')
        : canAdd
        ? '${copy('Added to bill')} · ${product.name}'
        : copy('No additional stock is available for this item.');
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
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
      final confirmed = await _showAdminDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(
            copy(_confirmedRetail == null ? 'Complete sale' : 'Retry'),
          ),
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              _AmountRow(copy('Total'), total, strong: true),
              Text(_retailTenderLabel(copy, _retailMethod)),
              if (accountSale)
                Text(copy('This bill is posted to the customer account.')),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(copy('Cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(copy('Record sale')),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return null;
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
        'p_tender': _retailMethod,
        'p_account_id': accountSale ? _retailAccount : null,
        'p_expected_total': total,
      };
    }
    try {
      await _retailRequests?.save(_confirmedRetail!);
      final result = _retailMap(
        await client.rpc(
          'place_retail_counter_order',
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
    try {
      final retail =
          _confirmedRetail != null ||
          ref.read(_retailCounterEnabled).valueOrNull == true;
      if (!retail && _confirmedRequest == null) {
        final quote = await repository.quote(request);
        if (!mounted) return;
        final confirmed = await _showAdminDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(copy('Complete sale')),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _AmountRow(copy('Total'), quote.total, strong: true),
                Text('${copy('Payment method')}  ${copy(_payment.label)}'),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(copy('Cancel')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(copy('Record sale')),
              ),
            ],
          ),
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
        _resetRequest();
      });
      _refreshProducts(ref);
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
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(error.toString())));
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
    final accounts = _retailRows(options?['accounts']);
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
            final matches = saleProducts.where(
              (product) => '${product.name} ${product.barcode}'
                  .toLowerCase()
                  .contains(_query),
            );
            final byId = {for (final product in products) product.id: product};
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
                        if (retail && options != null)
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
                      onChanged: (value) =>
                          setState(() => _query = value.toLowerCase().trim()),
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
                    if (matches.isEmpty)
                      _Empty(copy('No products are available.')),
                    for (final product in matches)
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text(product.name),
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
                  ],
                ),
              ),
              right: _Panel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _PanelTitle(copy('Current bill')),
                    if (_confirmedRetail != null)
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
                        initialValue: _retailMethod,
                        isExpanded: true,
                        decoration: InputDecoration(
                          labelText: copy('Payment method'),
                        ),
                        items: [
                          for (final method in [
                            'cash',
                            'upi',
                            'card',
                            'udhar',
                            'store_credit',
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
                              })
                            : null,
                      ),
                      if (const {
                        'udhar',
                        'store_credit',
                      }.contains(_retailMethod))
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
                        onChanged: _busy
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
            Text('$quantity'),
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
