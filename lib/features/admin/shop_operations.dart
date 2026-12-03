part of 'admin.dart';

typedef _OpsRow = Map<String, dynamic>;

_OpsRow _opsRow(Object? value) => Map<String, dynamic>.from(value as Map);

List<_OpsRow> _opsRows(Object? value) => [
  for (final row in value as List? ?? const []) _opsRow(row),
];

int _opsInt(_OpsRow row, String key) => (row[key] as num?)?.toInt() ?? 0;

String _isoDay(DateTime date) =>
    '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

DateTime _todayInSurat() => _storeDay(DateTime.now());

Future<DateTime?> _chooseDay(
  BuildContext context,
  DateTime date, {
  bool allowFuture = false,
}) {
  final today = _todayInSurat();
  return showDatePicker(
    context: context,
    firstDate: DateTime(2000),
    lastDate: DateTime(
      today.year + (allowFuture ? 10 : 0),
      today.month,
      today.day,
    ),
    initialDate: date,
  );
}

class _OperationRequestId {
  String? _serialized;
  String? _id;

  String forData(Map<String, Object?> data) {
    final serialized = jsonEncode(data);
    if (_serialized != serialized) {
      _serialized = serialized;
      _id = _requestId();
    }
    return _id!;
  }
}

class _ConnectOperations extends StatelessWidget {
  const _ConnectOperations({required this.copy});

  final _Copy copy;

  @override
  Widget build(BuildContext context) => _Panel(
    child: _Empty(
      copy('Connect a Supabase bakery to use this tool.'),
      icon: Icons.cloud_off_outlined,
    ),
  );
}

final _suppliers = FutureProvider.autoDispose<List<_OpsRow>>((ref) async {
  final client = ref.watch(connectedClientProvider);
  return client == null
      ? []
      : _opsRows(await client.rpc('list_shop_suppliers'));
});

final _purchases = FutureProvider.autoDispose<List<_OpsRow>>((ref) async {
  final client = ref.watch(connectedClientProvider);
  return client == null
      ? []
      : _opsRows(await client.rpc('list_shop_purchases'));
});

final _purchaseOrders = FutureProvider.autoDispose<List<_OpsRow>>((ref) async {
  final client = ref.watch(connectedClientProvider);
  return client == null
      ? []
      : _opsRows(await client.rpc('list_shop_purchase_orders'));
});

class _ShopPurchases extends ConsumerWidget {
  const _ShopPurchases({required this.copy});

  final _Copy copy;

  Future<void> _supplier(
    BuildContext context,
    WidgetRef ref,
    SupabaseClient client, [
    _OpsRow? supplier,
  ]) async {
    final saved = await _showAdminDialog<bool>(
      context: context,
      builder: (_) => _SupplierForm(
        copy: copy,
        supplier: supplier,
        save: (values) async {
          await client.rpc(
            'save_shop_supplier',
            params: {'p_supplier': values},
          );
        },
      ),
    );
    if (saved == true && context.mounted) ref.invalidate(_suppliers);
  }

  Future<void> _record(
    BuildContext context,
    WidgetRef ref,
    SupabaseClient client,
    List<_OpsRow> suppliers,
    List<Product> products, {
    bool placeOrder = false,
  }) async {
    final saved = await _showAdminDialog<bool>(
      context: context,
      builder: (_) => _PurchaseForm(
        copy: copy,
        suppliers: suppliers,
        products: products,
        placeOrder: placeOrder,
        receive: (values) async {
          await client.rpc(
            placeOrder ? 'create_shop_purchase_order' : 'receive_shop_purchase',
            params: {'p_request': values},
          );
        },
      ),
    );
    if (saved != true || !context.mounted) return;
    if (placeOrder) {
      ref.invalidate(_purchaseOrders);
    } else {
      ref.invalidate(_purchases);
      _refreshProducts(ref);
    }
  }

  Future<void> _receiveOrder(
    BuildContext context,
    WidgetRef ref,
    SupabaseClient client,
    _OpsRow order,
  ) async {
    final saved = await _showAdminDialog<bool>(
      context: context,
      builder: (_) => _ReceivePurchaseOrder(
        copy: copy,
        lines: _opsRows(order['lines']),
        receive: (values) async {
          await client.rpc(
            values.containsKey('lines')
                ? 'receive_shop_purchase_shipment'
                : 'receive_shop_purchase_order',
            params: {'p_id': order['id'], 'p_receipt': values},
          );
        },
      ),
    );
    if (saved != true || !context.mounted) return;
    ref.invalidate(_purchaseOrders);
    ref.invalidate(_purchases);
    _refreshProducts(ref);
  }

  Future<void> _cancelOrder(
    BuildContext context,
    WidgetRef ref,
    SupabaseClient client,
    _OpsRow order,
  ) async {
    final confirmed = await _showAdminDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(copy('Cancel purchase order')),
        content: Text(copy('Cancel this order with the supplier first.')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(copy('Keep order')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(copy('Cancel purchase order')),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    final saved = await _perform(context, () async {
      await client.rpc(
        'cancel_shop_purchase_order',
        params: {'p_id': order['id']},
      );
    });
    if (saved && context.mounted) ref.invalidate(_purchaseOrders);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final client = ref.watch(connectedClientProvider);
    if (client == null) return _ConnectOperations(copy: copy);
    final suppliers = ref.watch(_suppliers);
    final active =
        suppliers.valueOrNull?.where((s) => s['active'] == true).toList() ?? [];
    final products = ref.watch(adminProductsProvider).valueOrNull ?? [];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Heading(
          title: copy('Purchases'),
          subtitle: copy(
            'Plan supplier orders and receive stock against an invoice.',
          ),
          actions: [
            OutlinedButton.icon(
              onPressed: () => _supplier(context, ref, client),
              icon: const Icon(Icons.person_add_alt),
              label: Text(copy('Add supplier')),
            ),
            OutlinedButton.icon(
              onPressed: active.isEmpty || products.isEmpty
                  ? null
                  : () => _record(
                      context,
                      ref,
                      client,
                      active,
                      products,
                      placeOrder: true,
                    ),
              icon: const Icon(Icons.playlist_add),
              label: Text(copy('New purchase order')),
            ),
            FilledButton.icon(
              onPressed: active.isEmpty || products.isEmpty
                  ? null
                  : () => _record(context, ref, client, active, products),
              icon: const Icon(Icons.add),
              label: Text(copy('Receive purchase')),
            ),
          ],
        ),
        _Read(
          value: ref.watch(_purchaseOrders),
          retry: () => ref.invalidate(_purchaseOrders),
          copy: copy,
          builder: (rows) => _Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _PanelTitle(copy('Purchase orders')),
                if (rows.isEmpty) _Empty(copy('No purchase orders yet.')),
                for (final order in rows)
                  ExpansionTile(
                    key: ValueKey(order['id']),
                    tilePadding: EdgeInsets.zero,
                    title: Text(order['supplier'] as String),
                    subtitle: Text(
                      '${_orderNumber(order['id'] as String)} · ${copy(switch (order['status']) {
                        'received' => 'Stock received',
                        'cancelled' => 'Cancelled',
                        _ when _opsInt(order, 'receipt_count') > 0 => 'Partially received',
                        _ => 'Awaiting stock',
                      })}',
                    ),
                    expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final line in _opsRows(order['lines']))
                        ListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            '${line['quantity']} × ${line['product']}',
                          ),
                          subtitle: line['line_number'] != null
                              ? Text(
                                  '${copy('Received')} ${line['received_quantity']} · ${copy('Remaining')} ${line['remaining_quantity']}',
                                )
                              : null,
                          trailing: Text(money(_opsInt(line, 'unit_cost'))),
                        ),
                      if (order['status'] == 'ordered')
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          children: [
                            FilledButton.tonal(
                              onPressed: () =>
                                  _receiveOrder(context, ref, client, order),
                              child: Text(copy('Receive order')),
                            ),
                            TextButton(
                              onPressed: () =>
                                  _cancelOrder(context, ref, client, order),
                              child: Text(copy('Cancel purchase order')),
                            ),
                          ],
                        ),
                    ],
                  ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        _TwoPanels(
          leftWeight: 3,
          rightWeight: 2,
          left: _Read(
            value: ref.watch(_purchases),
            retry: () => ref.invalidate(_purchases),
            copy: copy,
            builder: (rows) => _Panel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _PanelTitle(copy('Recent purchases')),
                  if (rows.isEmpty) _Empty(copy('No purchases recorded.')),
                  for (final row in rows)
                    ExpansionTile(
                      tilePadding: EdgeInsets.zero,
                      title: Text(
                        '${row['supplier']} · ${row['invoice_number']}',
                      ),
                      subtitle: Text(
                        '${row['purchased_on']} · ${money(_opsInt(row, 'total'))}',
                      ),
                      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final line in _opsRows(row['lines']))
                          ListTile(
                            dense: true,
                            title: Text(
                              '${line['quantity']} × ${line['product']}',
                            ),
                            subtitle: line['expires_on'] == null
                                ? null
                                : Text(
                                    '${copy('Batch expiry date')} · ${line['expires_on']}',
                                  ),
                            trailing: Text(money(_opsInt(line, 'unit_cost'))),
                          ),
                      ],
                    ),
                ],
              ),
            ),
          ),
          right: _Read(
            value: suppliers,
            retry: () => ref.invalidate(_suppliers),
            copy: copy,
            builder: (rows) => _Panel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _PanelTitle(copy('Suppliers')),
                  if (rows.isEmpty)
                    _Empty(copy('Add a supplier to receive stock.')),
                  for (final row in rows)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(row['name'] as String),
                      subtitle: Text(
                        [
                          copy(row['active'] == true ? 'Active' : 'Inactive'),
                          if ((row['phone'] as String).isNotEmpty)
                            row['phone'] as String,
                        ].join(' · '),
                      ),
                      trailing: IconButton(
                        tooltip: copy('Edit supplier'),
                        onPressed: () => _supplier(context, ref, client, row),
                        icon: const Icon(Icons.edit_outlined),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _SupplierForm extends StatefulWidget {
  const _SupplierForm({required this.copy, this.supplier, required this.save});

  final _Copy copy;
  final _OpsRow? supplier;
  final Future<void> Function(_OpsRow) save;

  @override
  State<_SupplierForm> createState() => _SupplierFormState();
}

class _SupplierFormState extends State<_SupplierForm> {
  late final _name = TextEditingController(
    text: widget.supplier?['name'] as String?,
  );
  late final _phone = TextEditingController(
    text: widget.supplier?['phone'] as String?,
  );
  late final _note = TextEditingController(
    text: widget.supplier?['note'] as String?,
  );
  late bool _active = widget.supplier?['active'] != false;

  @override
  void dispose() {
    _name.dispose();
    _phone.dispose();
    _note.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final copy = widget.copy;
    return _AdminForm(
      copy: copy,
      title: copy(widget.supplier == null ? 'Add supplier' : 'Edit supplier'),
      fields: [
        _input(_name, copy, 'Name', required: true),
        _input(_phone, copy, 'Phone'),
        _input(_note, copy, 'Notes', lines: 2),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(copy('Active')),
          value: _active,
          onChanged: (value) => setState(() => _active = value),
        ),
      ],
      onSave: () => widget.save({
        'id': widget.supplier?['id'],
        'name': _name.text.trim(),
        'phone': _phone.text.trim(),
        'note': _note.text.trim(),
        'active': _active,
      }),
    );
  }
}

class _PurchaseDraftLine {
  final quantity = TextEditingController(text: '1');
  final cost = TextEditingController();
  String? product;
  DateTime? expiry;

  void dispose() {
    quantity.dispose();
    cost.dispose();
  }

  _OpsRow toJson() => {
    'product_id': product,
    'quantity': int.parse(quantity.text.trim()),
    'unit_cost': _parsePaise(cost.text)!,
    'expires_on': expiry == null ? null : _isoDay(expiry!),
  };
}

class _PurchaseForm extends StatefulWidget {
  const _PurchaseForm({
    required this.copy,
    required this.suppliers,
    required this.products,
    required this.receive,
    this.placeOrder = false,
  });

  final _Copy copy;
  final List<_OpsRow> suppliers;
  final List<Product> products;
  final Future<void> Function(_OpsRow) receive;
  final bool placeOrder;

  @override
  State<_PurchaseForm> createState() => _PurchaseFormState();
}

class _PurchaseFormState extends State<_PurchaseForm> {
  late String _supplier = widget.suppliers.first['id'] as String;
  final _invoice = TextEditingController();
  final _lines = [_PurchaseDraftLine()];
  final _removed = <_PurchaseDraftLine>[];
  final _id = _OperationRequestId();
  DateTime _day = _todayInSurat();

  @override
  void dispose() {
    _invoice.dispose();
    for (final line in [..._lines, ..._removed]) {
      line.dispose();
    }
    super.dispose();
  }

  Future<void> _changeDay([_PurchaseDraftLine? line]) async {
    final day = await _chooseDay(
      context,
      line?.expiry ?? _day,
      allowFuture: line != null,
    );
    if (!mounted || day == null) return;
    setState(() {
      if (line == null) {
        _day = day;
      } else {
        line.expiry = day;
      }
    });
  }

  Future<void> _save() async {
    final data = <String, Object?>{
      'supplier_id': _supplier,
      if (!widget.placeOrder) 'invoice_number': _invoice.text.trim(),
      if (!widget.placeOrder) 'purchased_on': _isoDay(_day),
      'lines': [for (final line in _lines) line.toJson()],
    };
    await widget.receive({...data, 'request_id': _id.forData(data)});
  }

  @override
  Widget build(BuildContext context) {
    final copy = widget.copy;
    return _AdminForm(
      copy: copy,
      title: copy(
        widget.placeOrder ? 'New purchase order' : 'Receive purchase',
      ),
      saveLabel: widget.placeOrder ? 'Save purchase order' : 'Receive purchase',
      onSave: _save,
      fields: [
        DropdownButtonFormField<String>(
          initialValue: _supplier,
          isExpanded: true,
          decoration: InputDecoration(labelText: copy('Supplier')),
          items: [
            for (final supplier in widget.suppliers)
              DropdownMenuItem(
                value: supplier['id'] as String,
                child: Text(
                  supplier['name'] as String,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
          ],
          onChanged: (value) {
            if (value != null) setState(() => _supplier = value);
          },
        ),
        if (!widget.placeOrder) ...[
          _input(_invoice, copy, 'Invoice number', required: true),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: () => _changeDay(),
              icon: const Icon(Icons.event_outlined),
              label: Text('${copy('Purchase date')} · ${_isoDay(_day)}'),
            ),
          ),
        ],
        for (final line in _lines)
          _Panel(
            key: ObjectKey(line),
            padding: const EdgeInsets.all(12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                DropdownButtonFormField<String>(
                  initialValue: line.product,
                  isExpanded: true,
                  decoration: InputDecoration(labelText: copy('Product')),
                  items: [
                    for (final product in widget.products)
                      DropdownMenuItem(
                        value: product.id,
                        child: Text(
                          product.name,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  validator: (value) => value == null ? copy('Required') : null,
                  onChanged: (value) => setState(() => line.product = value),
                ),
                const SizedBox(height: 8),
                TextFormField(
                  controller: line.quantity,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(labelText: copy('Quantity')),
                  validator: (value) {
                    final quantity = int.tryParse(value?.trim() ?? '') ?? 0;
                    return quantity < 1 || quantity > 100000
                        ? copy('Enter a quantity between 1 and 100,000.')
                        : null;
                  },
                ),
                const SizedBox(height: 8),
                _paiseInput(line.cost, copy, 'Unit purchase cost (₹)'),
                const SizedBox(height: 8),
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (!widget.placeOrder)
                      OutlinedButton(
                        onPressed: () => _changeDay(line),
                        child: Text(
                          line.expiry == null
                              ? copy('Select expiry date')
                              : '${copy('Batch expiry date')} · ${_isoDay(line.expiry!)}',
                        ),
                      ),
                    if (line.expiry != null)
                      IconButton(
                        tooltip: copy('Clear expiry date'),
                        onPressed: () => setState(() => line.expiry = null),
                        icon: const Icon(Icons.event_busy_outlined),
                      ),
                    if (_lines.length > 1)
                      IconButton(
                        tooltip: copy('Remove'),
                        onPressed: () => setState(() {
                          _lines.remove(line);
                          _removed.add(line);
                        }),
                        icon: const Icon(Icons.delete_outline),
                      ),
                  ],
                ),
              ],
            ),
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: _lines.length >= 100
                ? null
                : () => setState(() => _lines.add(_PurchaseDraftLine())),
            icon: const Icon(Icons.add),
            label: Text(copy('Add purchase line')),
          ),
        ),
      ],
    );
  }
}

class _ReceivePurchaseOrder extends StatefulWidget {
  const _ReceivePurchaseOrder({
    required this.copy,
    required this.lines,
    required this.receive,
  });

  final _Copy copy;
  final List<_OpsRow> lines;
  final Future<void> Function(_OpsRow) receive;

  @override
  State<_ReceivePurchaseOrder> createState() => _ReceivePurchaseOrderState();
}

class _ReceivePurchaseOrderState extends State<_ReceivePurchaseOrder> {
  final _invoice = TextEditingController();
  final _requestId = _OperationRequestId();
  DateTime _day = _todayInSurat();
  late final _expiries = List<DateTime?>.filled(widget.lines.length, null);
  late final _supportsShipments = widget.lines.every(
    (line) => line.containsKey('line_number'),
  );
  late final _quantities = [
    for (final line in widget.lines)
      TextEditingController(text: '${_opsInt(line, 'remaining_quantity')}'),
  ];
  late final _costs = [
    for (final line in widget.lines)
      TextEditingController(
        text: (_opsInt(line, 'unit_cost') / 100).toStringAsFixed(2),
      ),
  ];

  @override
  void dispose() {
    _invoice.dispose();
    for (final field in [..._quantities, ..._costs]) {
      field.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    final data = <String, Object?>{
      'invoice_number': _invoice.text.trim(),
      'purchased_on': _isoDay(_day),
    };
    if (!_supportsShipments) {
      data['expiries'] = [
        for (final expiry in _expiries) expiry == null ? null : _isoDay(expiry),
      ];
      await widget.receive(data);
      return;
    }
    final rows = <_OpsRow>[];
    for (var index = 0; index < widget.lines.length; index++) {
      final quantity = int.parse(_quantities[index].text.trim());
      if (quantity == 0) continue;
      rows.add({
        'line_number': widget.lines[index]['line_number'],
        'quantity': quantity,
        'unit_cost': _parsePaise(_costs[index].text)!,
        'expires_on': _expiries[index] == null
            ? null
            : _isoDay(_expiries[index]!),
      });
    }
    if (rows.isEmpty) {
      throw BakeryException(
        widget.copy('Enter at least one received quantity.'),
      );
    }
    data['lines'] = rows;
    await widget.receive({...data, 'request_id': _requestId.forData(data)});
  }

  Future<void> _selectDate([int? index]) async {
    final day = await _chooseDay(
      context,
      index == null ? _day : _expiries[index] ?? _day,
      allowFuture: index != null,
    );
    if (!mounted || day == null) return;
    setState(() {
      if (index == null) {
        _day = day;
      } else {
        _expiries[index] = day;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final copy = widget.copy;
    return _AdminForm(
      copy: copy,
      title: copy('Receive order'),
      saveLabel: 'Receive order',
      fields: [
        Text(
          copy(
            _supportsShipments
                ? 'Enter quantities on this invoice. Use 0 for items still due.'
                : 'Check that all quantities and costs match the supplier invoice.',
          ),
        ),
        _input(_invoice, copy, 'Invoice number', required: true),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: () => _selectDate(),
            icon: const Icon(Icons.event_outlined),
            label: Text('${copy('Purchase date')} · ${_isoDay(_day)}'),
          ),
        ),
        for (var index = 0; index < widget.lines.length; index++) ...[
          Text(
            '${widget.lines[index]['quantity']} × ${widget.lines[index]['product']}'
            ' · ${money(_opsInt(widget.lines[index], 'unit_cost'))}',
          ),
          if (_supportsShipments) ...[
            TextFormField(
              controller: _quantities[index],
              keyboardType: TextInputType.number,
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(labelText: copy('Received quantity')),
              validator: (value) {
                final count = int.tryParse(value?.trim() ?? '');
                return count == null ||
                        count < 0 ||
                        count >
                            _opsInt(widget.lines[index], 'remaining_quantity')
                    ? copy('Enter a quantity up to the remaining units.')
                    : null;
              },
            ),
            if ((int.tryParse(_quantities[index].text.trim()) ?? 0) > 0)
              _paiseInput(_costs[index], copy, 'Unit purchase cost (₹)'),
          ],
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              OutlinedButton(
                onPressed: () => _selectDate(index),
                child: Text(
                  _expiries[index] == null
                      ? copy('Select expiry date')
                      : '${copy('Batch expiry date')} · ${_isoDay(_expiries[index]!)}',
                ),
              ),
              if (_expiries[index] != null)
                IconButton(
                  tooltip: copy('Clear expiry date'),
                  onPressed: () => setState(() => _expiries[index] = null),
                  icon: const Icon(Icons.close),
                ),
            ],
          ),
        ],
      ],
      onSave: _save,
    );
  }
}
