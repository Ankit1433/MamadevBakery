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
    List<Product> products,
  ) async {
    final saved = await _showAdminDialog<bool>(
      context: context,
      builder: (_) => _PurchaseForm(
        copy: copy,
        suppliers: suppliers,
        products: products,
        receive: (values) async {
          await client.rpc(
            'receive_shop_purchase',
            params: {'p_request': values},
          );
        },
      ),
    );
    if (saved == true && context.mounted) {
      ref.invalidate(_purchases);
      _refreshProducts(ref);
    }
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
          subtitle: copy('Receive supplier invoices into shared inventory.'),
          actions: [
            OutlinedButton.icon(
              onPressed: () => _supplier(context, ref, client),
              icon: const Icon(Icons.person_add_alt),
              label: Text(copy('Add supplier')),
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
  });

  final _Copy copy;
  final List<_OpsRow> suppliers;
  final List<Product> products;
  final Future<void> Function(_OpsRow) receive;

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
      'invoice_number': _invoice.text.trim(),
      'purchased_on': _isoDay(_day),
      'lines': [for (final line in _lines) line.toJson()],
    };
    await widget.receive({...data, 'request_id': _id.forData(data)});
  }

  @override
  Widget build(BuildContext context) {
    final copy = widget.copy;
    return _AdminForm(
      copy: copy,
      title: copy('Receive purchase'),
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
        _input(_invoice, copy, 'Invoice number', required: true),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: () => _changeDay(),
            icon: const Icon(Icons.event_outlined),
            label: Text('${copy('Purchase date')} · ${_isoDay(_day)}'),
          ),
        ),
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
