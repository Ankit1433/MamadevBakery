part of 'admin.dart';

final _retailCounterEnabled = FutureProvider.autoDispose<bool?>((ref) async {
  final client = ref.watch(connectedClientProvider);
  if (client == null) return null;
  try {
    return await client.rpc('retail_counter_features') == true;
  } on PostgrestException catch (error) {
    if (error.code == 'PGRST202' || error.code == '42883') return null;
    rethrow;
  }
});

final _mixedCounterEnabled = FutureProvider.autoDispose<bool?>((ref) async {
  final client = ref.watch(connectedClientProvider);
  if (client == null) return null;
  try {
    return await client.rpc('mixed_counter_enabled') == true;
  } on PostgrestException catch (error) {
    if (error.code == 'PGRST202' || error.code == '42883') return null;
    rethrow;
  }
});

const _counterTenders = ['cash', 'upi', 'card', 'udhar', 'store_credit'];

final _retailOptions = FutureProvider.autoDispose<Map<String, dynamic>>((
  ref,
) async {
  final client = ref.watch(connectedClientProvider)!;
  return _retailMap(await client.rpc('counter_retail_options'));
});

bool _confirmedRetailRejected(PostgrestException error) =>
    const {'PT409', '22023', '42501', 'P0001'}.contains(error.code);

Map<String, dynamic> _retailMap(Object? data) =>
    Map<String, dynamic>.from(data as Map);

List<Map<String, dynamic>> _retailRows(Object? data) =>
    (data as List? ?? []).map(_retailMap).toList();

String _retailTenderLabel(_Copy copy, String method) => copy(switch (method) {
  'udhar' => 'Udhar account',
  'store_credit' => 'Store credit',
  'mixed' => 'Split payment',
  'cash' => 'Cash',
  'upi' => 'UPI',
  'card' => 'Card',
  _ => method,
});

List<String> _counterTenderPrintLines(
  _Copy copy,
  Map<String, dynamic>? retail,
) => [
  for (final tender in _retailRows(retail?['tenders']))
    '${_retailTenderLabel(copy, tender['method'] as String)} · ${money(tender['amount'] as int)}',
  if (retail?['cash_received'] case final int amount when amount > 0)
    '${copy('Cash received')} · ${money(amount)}',
  if (retail?['change_due'] case final int change when change > 0)
    '${copy('Change to return')} · ${money(change)}',
];

String _retailAccountLabel(Map<String, dynamic> account) =>
    '${account['customer']} (${account['email']})';

final _counterSaleTender = FutureProvider.autoDispose
    .family<Map<String, dynamic>?, String>((ref, id) async {
      final client = ref.watch(connectedClientProvider);
      if (client == null) return null;
      try {
        final data = await client.rpc(
          'get_counter_retail_sale',
          params: {'p_order': id},
        );
        return data == null ? null : _retailMap(data);
      } on PostgrestException catch (error) {
        if (error.code == 'PGRST202' || error.code == '42883') return null;
        rethrow;
      }
    });

final _counterReturnHistory = FutureProvider.autoDispose
    .family<List<Map<String, dynamic>>, String>((ref, id) async {
      final client = ref.watch(connectedClientProvider)!;
      return _retailRows(
        await client.rpc(
          'get_counter_item_returns',
          params: {'p_order_id': id},
        ),
      );
    });

final _counterPendingReturn = FutureProvider.autoDispose.family<bool, String>((
  ref,
  id,
) async {
  final staff = ref.watch(connectedClientProvider)?.auth.currentUser?.id;
  if (staff == null) return false;
  final store = RetailRequestStore(_offlineCounterScope(staff), 'return.$id');
  return await store.read() != null;
});

class _RetailReturns extends ConsumerWidget {
  const _RetailReturns({required this.order, required this.copy});

  final BakeryOrder order;
  final _Copy copy;

  @override
  Widget build(BuildContext context, WidgetRef ref) => _Read(
    value: ref.watch(_counterReturnHistory(order.id)),
    retry: () => ref.invalidate(_counterReturnHistory(order.id)),
    copy: copy,
    builder: (history) {
      final tender = ref.watch(_counterSaleTender(order.id)).valueOrNull;
      final method = tender?['tender'] as String?;
      final pending =
          ref.watch(_counterPendingReturn(order.id)).valueOrNull == true;
      final returned = <String, int>{};
      for (final note in history) {
        for (final line in _retailRows(note['lines'])) {
          returned.update(
            line['product_id'] as String,
            (quantity) => quantity + (line['quantity'] as int),
            ifAbsent: () => line['quantity'] as int,
          );
        }
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (method != null)
            Text(
              '${copy('Payment method')} · ${_retailTenderLabel(copy, method)}',
            ),
          for (final note in history)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(
                '${copy('Credit note')} · ${money(note['amount'] as int)}',
              ),
              subtitle: Text(
                [
                  for (final line in _retailRows(note['lines']))
                    '${line['quantity']} × ${line['name']}',
                  for (final tender in _retailRows(note['refund_tenders']))
                    '${_retailTenderLabel(copy, tender['method'] as String)} ${money(tender['amount'] as int)}',
                  if (note['exchange_order_id'] != null)
                    '${copy('Replacement sale')} ${_orderNumber(note['exchange_order_id'] as String)}',
                  if (note['cash_difference'] case final int difference)
                    '${copy(difference < 0 ? 'Refund cash' : 'Collect cash')} ${money(difference.abs())}',
                ].join(' · '),
              ),
              trailing: IconButton(
                icon: const Icon(Icons.download_outlined),
                tooltip: copy('Save credit note PDF'),
                onPressed: () => _perform(context, () async {
                  final pdf = await posCreditNote(
                    note,
                    ref.read(storeNameProvider),
                    PosPaper.wide,
                  );
                  if (context.mounted &&
                      ref.read(userProvider).valueOrNull?.can('returns') ==
                          true) {
                    await _savePosPdf('credit-note-${note['id']}.pdf', pdf);
                  }
                }),
              ),
            ),
          if (method != null &&
              (pending ||
                  (order.paid && order.status == OrderStatus.delivered)))
            OutlinedButton(
              onPressed: () async {
                final changed = await _showAdminDialog<bool>(
                  context: context,
                  builder: (_) => _RetailReturnDialog(
                    order: order,
                    returned: returned,
                    method: method,
                    copy: copy,
                  ),
                );
                if (changed == true && context.mounted) {
                  ref.invalidate(_counterReturnHistory(order.id));
                  ref.invalidate(_counterPendingReturn(order.id));
                  ref.invalidate(_retailOptions);
                  ref.invalidate(adminOrdersProvider);
                  _refreshProducts(ref);
                }
              },
              child: Text(
                copy(pending ? 'Retry return' : 'Return or exchange items'),
              ),
            ),
        ],
      );
    },
  );
}

class _RetailReturnDialog extends ConsumerStatefulWidget {
  const _RetailReturnDialog({
    required this.order,
    required this.returned,
    required this.method,
    required this.copy,
  });

  final BakeryOrder order;
  final Map<String, int> returned;
  final String method;
  final _Copy copy;

  @override
  ConsumerState<_RetailReturnDialog> createState() =>
      _RetailReturnDialogState();
}

class _RetailReturnDialogState extends ConsumerState<_RetailReturnDialog> {
  final _reason = TextEditingController();
  final _replacementQuantity = TextEditingController(text: '1');
  final _quantities = <String, int>{};
  final _request = _requestId();
  String? _replacement;
  String? _storeCreditAccount;
  Map<String, dynamic>? _confirmed;
  RetailRequestStore? _requests;
  bool _restoring = false;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final staff = ref.read(connectedClientProvider)?.auth.currentUser?.id;
    if (staff != null) {
      _requests = RetailRequestStore(
        _offlineCounterScope(staff),
        'return.${widget.order.id}',
      );
      _restoring = true;
      _restore();
    }
  }

  Future<void> _restore() async {
    try {
      final pending = await _requests!.read();
      if (mounted) setState(() => _confirmed = pending);
    } catch (error) {
      if (mounted) setState(() => _error = error.toString());
    } finally {
      if (mounted) setState(() => _restoring = false);
    }
  }

  bool get _accountSale =>
      const {'udhar', 'store_credit', 'mixed'}.contains(widget.method);

  @override
  void dispose() {
    _reason.dispose();
    _replacementQuantity.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy || _restoring) return;
    final copy = widget.copy;
    final client = ref.read(connectedClientProvider)!;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      if (_confirmed == null) {
        final quantities = {
          for (final item in _quantities.entries)
            if (item.value > 0) item.key: item.value,
        };
        final reason = _reason.text.trim();
        if (quantities.isEmpty || reason.isEmpty) {
          throw BakeryException(
            copy('Enter return items, quantities and a reason.'),
          );
        }
        final replacementQuantity = int.tryParse(
          _replacementQuantity.text.trim(),
        );
        if (_replacement != null &&
            (replacementQuantity == null ||
                replacementQuantity < 1 ||
                replacementQuantity > 99)) {
          throw BakeryException(
            copy('Enter a replacement quantity between 1 and 99.'),
          );
        }
        final replacement = _replacement == null
            ? null
            : {_replacement!: replacementQuantity!};
        final returned =
            await client.rpc(
                  'preview_counter_item_return',
                  params: {
                    'p_order_id': widget.order.id,
                    'p_quantities': quantities,
                  },
                )
                as int;
        final replacementTotal = replacement == null
            ? null
            : (await ref
                      .read(repositoryProvider)
                      .quote(
                        CheckoutRequest(
                          items: replacement,
                          fulfillment: Fulfillment.counter,
                          requestId: _request,
                          payment: PaymentMethod.cash,
                        ),
                      ))
                  .total;
        if (!mounted) return;
        final difference = (replacementTotal ?? 0) - returned;
        final confirmed = await _showAdminDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(copy('Review return')),
            content: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                _AmountRow(copy('Returned items'), returned),
                if (replacementTotal != null)
                  _AmountRow(copy('Replacement sale'), replacementTotal),
                if (replacementTotal != null)
                  _AmountRow(
                    copy(difference < 0 ? 'Refund cash' : 'Collect cash'),
                    difference.abs(),
                    strong: true,
                  )
                else
                  Text(
                    copy(
                      _accountSale || _storeCreditAccount != null
                          ? widget.method == 'mixed'
                                ? 'Use the confirmed credit note to settle the split refund.'
                                : 'The amount is posted to the customer account.'
                          : 'Refund the original payment method.',
                    ),
                  ),
                Text(copy('Returned food stays out of sellable stock.')),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(copy('Cancel')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(copy('Record return')),
              ),
            ],
          ),
        );
        if (confirmed != true || !mounted) return;
        _confirmed = {
          'p_order_id': widget.order.id,
          'p_request_id': _request,
          'p_quantities': quantities,
          'p_reason': reason,
          'p_exchange_items': replacement,
          'p_store_credit_account': _storeCreditAccount,
          'p_expected_exchange': replacementTotal,
          'p_expected_return': returned,
        };
      }
      await _requests?.save(_confirmed!);
      final note = _retailMap(
        await client.rpc('record_counter_item_return', params: _confirmed!),
      );
      await _requests?.clear();
      final tenders = _retailRows(note['refund_tenders']);
      if (mounted && tenders.isNotEmpty) {
        await showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(copy('Refund settlement')),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final tender in tenders)
                  _AmountRow(
                    _retailTenderLabel(copy, tender['method'] as String),
                    tender['amount'] as int,
                  ),
              ],
            ),
            actions: [
              FilledButton(
                onPressed: () => Navigator.pop(context),
                child: Text(copy('Close')),
              ),
            ],
          ),
        );
      }
      if (mounted) {
        setState(() => _busy = false);
        Navigator.pop(context, true);
      }
    } catch (error) {
      if (mounted && await offerStaffApprovalRequest(context, client, error)) {
        return;
      }
      final rejected =
          error is PostgrestException && _confirmedRetailRejected(error);
      if (rejected) await _requests?.clear();
      if (mounted) {
        setState(() {
          _error = error is PostgrestException
              ? error.message
              : error.toString();
          if (rejected) _confirmed = null;
        });
      }
    } finally {
      if (mounted && _busy) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final copy = widget.copy;
    final editable = !_busy && !_restoring && _confirmed == null;
    final products = ref.watch(adminProductsProvider).valueOrNull ?? const [];
    final replaceable = products.where((p) => p.active && p.stock > 0);
    final accounts = _retailRows(
      ref.watch(_retailOptions).valueOrNull?['accounts'],
    );
    return AlertDialog(
      scrollable: true,
      title: Text(copy('Return or exchange items')),
      content: SizedBox(
        width: 465,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final item in widget.order.lines)
              if (item.quantity > (widget.returned[item.productId] ?? 0))
                DropdownButtonFormField<int>(
                  isExpanded: true,
                  initialValue: _quantities[item.productId] ?? 0,
                  decoration: InputDecoration(labelText: item.name),
                  items: [
                    for (
                      var quantity = 0;
                      quantity <=
                          item.quantity -
                              (widget.returned[item.productId] ?? 0);
                      quantity++
                    )
                      DropdownMenuItem(
                        value: quantity,
                        child: Text('$quantity'),
                      ),
                  ],
                  onChanged: editable
                      ? (value) => setState(
                          () => _quantities[item.productId] = value ?? 0,
                        )
                      : null,
                ),
            const SizedBox(height: 12),
            TextField(
              controller: _reason,
              enabled: editable,
              maxLength: 200,
              decoration: InputDecoration(labelText: copy('Return reason')),
            ),
            if (widget.method == 'cash' && _storeCreditAccount == null)
              DropdownButtonFormField<String>(
                isExpanded: true,
                initialValue: _replacement ?? '',
                decoration: InputDecoration(
                  labelText: copy('Replacement product'),
                ),
                items: [
                  DropdownMenuItem(
                    value: '',
                    child: Text(copy('No replacement')),
                  ),
                  for (final product in replaceable)
                    DropdownMenuItem(
                      value: product.id,
                      child: Text(
                        product.name,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: editable
                    ? (value) => setState(
                        () => _replacement = value == '' ? null : value,
                      )
                    : null,
              ),
            if (_replacement != null)
              TextField(
                controller: _replacementQuantity,
                enabled: editable,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  labelText: copy('Replacement quantity'),
                ),
              ),
            if (!_accountSale && _replacement == null && accounts.isNotEmpty)
              DropdownButtonFormField<String>(
                isExpanded: true,
                initialValue: _storeCreditAccount ?? '',
                decoration: InputDecoration(
                  labelText: copy('Refund settlement'),
                ),
                items: [
                  DropdownMenuItem(
                    value: '',
                    child: Text(copy('Original payment method')),
                  ),
                  for (final account in accounts)
                    DropdownMenuItem(
                      value: account['id'] as String,
                      child: Text(
                        '${copy('Store credit')} · ${_retailAccountLabel(account)}',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: editable
                    ? (value) => setState(
                        () => _storeCreditAccount = value == '' ? null : value,
                      )
                    : null,
              ),
            if (_confirmed != null)
              Text(
                copy(
                  'A confirmed return is waiting to be reconciled. Retry before settling it again.',
                ),
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy || _confirmed != null
              ? null
              : () => Navigator.pop(context),
          child: Text(copy('Cancel')),
        ),
        FilledButton(
          onPressed: _busy || _restoring ? null : _submit,
          child: Text(copy(_confirmed == null ? 'Review return' : 'Retry')),
        ),
      ],
    );
  }
}

Future<bool?> _reviewCounterPayment(
  BuildContext context,
  _Copy copy,
  int total,
  String method, {
  bool accountSale = false,
}) async {
  bool upiVerified = false;
  String received = '';
  return _showAdminDialog<bool>(
    context: context,
    builder: (_) => StatefulBuilder(
      builder: (context, setState) {
        final cash = received.trim().isEmpty ? total : _parsePaise(received);
        final valid = switch (method) {
          'cash' => cash != null && cash >= total,
          'upi' => upiVerified,
          _ => true,
        };
        return AlertDialog(
          scrollable: true,
          title: Text(copy('Complete sale')),
          content: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              _AmountRow(copy('Total'), total, strong: true),
              Text(_retailTenderLabel(copy, method)),
              if (accountSale)
                Text(copy('This bill is posted to the customer account.')),
              if (method == 'cash') ...[
                TextField(
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: InputDecoration(
                    labelText: copy('Cash received'),
                    hintText: money(total),
                  ),
                  onChanged: (value) => setState(() => received = value),
                ),
                if (cash != null && cash >= total)
                  _AmountRow(copy('Change to return'), cash - total),
              ],
              if (method == 'upi')
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: upiVerified,
                  onChanged: (value) =>
                      setState(() => upiVerified = value == true),
                  title: Text(
                    copy(
                      'I verified the UPI amount in the shop’s bank or merchant app.',
                    ),
                  ),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(copy('Cancel')),
            ),
            FilledButton(
              onPressed: valid ? () => Navigator.pop(context, true) : null,
              child: Text(copy('Record sale')),
            ),
          ],
        );
      },
    ),
  );
}

class _MixedTenderDialog extends ConsumerStatefulWidget {
  const _MixedTenderDialog({required this.copy, required this.total});

  final _Copy copy;
  final int total;

  @override
  ConsumerState<_MixedTenderDialog> createState() => _MixedTenderDialogState();
}

class _MixedTenderDialogState extends ConsumerState<_MixedTenderDialog> {
  final _inputs = {
    for (final method in _counterTenders) method: TextEditingController(),
  };
  final _cash = TextEditingController();
  bool _upiVerified = false;
  Map<String, dynamic>? _account;

  @override
  void dispose() {
    for (final controller in _inputs.values) {
      controller.dispose();
    }
    _cash.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final copy = widget.copy;
    final amounts = {
      for (final entry in _inputs.entries)
        if (entry.value.text.trim().isNotEmpty)
          entry.key: _parsePaise(entry.value.text),
    };
    final tenders = <String, int>{
      for (final entry in amounts.entries)
        if (entry.value != null && entry.value! > 0) entry.key: entry.value!,
    };
    final paid = tenders.values.fold(0, (sum, amount) => sum + amount);
    final cash = tenders['cash'] ?? 0;
    final received = cash == 0 ? 0 : _parsePaise(_cash.text);
    final upi = tenders.containsKey('upi');
    final needsAccount =
        tenders.containsKey('udhar') || tenders.containsKey('store_credit');
    final valid =
        amounts.values.every((amount) => amount != null) &&
        paid == widget.total &&
        tenders.length > 1 &&
        received != null &&
        received >= cash &&
        (!upi || _upiVerified) &&
        (!needsAccount || _account != null);

    Widget amountField(
      TextEditingController controller,
      String label, {
      bool upi = false,
    }) => Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: TextField(
        controller: controller,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        decoration: InputDecoration(labelText: label, prefixText: '₹ '),
        onChanged: (_) => setState(() {
          if (upi) _upiVerified = false;
        }),
      ),
    );

    return AlertDialog(
      scrollable: true,
      title: Text(copy('Split payment')),
      content: SizedBox(
        width: 440,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _AmountRow(copy('Total'), widget.total, strong: true),
            _AmountRow(
              copy('Enter exact payment amounts'),
              widget.total - paid,
            ),
            for (final entry in _inputs.entries)
              amountField(
                entry.value,
                _retailTenderLabel(copy, entry.key),
                upi: entry.key == 'upi',
              ),
            if (cash > 0) ...[
              amountField(_cash, copy('Cash received')),
              if (received != null && received >= cash)
                _AmountRow(copy('Change to return'), received - cash),
            ],
            if (upi)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: _upiVerified,
                onChanged: (value) =>
                    setState(() => _upiVerified = value == true),
                title: Text(
                  copy(
                    'I verified the UPI amount in the shop’s bank or merchant app.',
                  ),
                ),
              ),
            if (needsAccount) ...[
              OutlinedButton(
                onPressed: () async {
                  final account = await _findCounterAccount(context, copy);
                  if (mounted && account != null) {
                    setState(() => _account = account);
                  }
                },
                child: Text(
                  _account == null
                      ? copy('Add a customer account by email')
                      : _retailAccountLabel(_account!),
                ),
              ),
              if (_account case final account?) ...[
                if (tenders.containsKey('udhar'))
                  _AmountRow(
                    _retailTenderLabel(copy, 'udhar'),
                    (account['limit'] as int) -
                        (account['udhar_balance'] as int),
                  ),
                if (tenders.containsKey('store_credit'))
                  _AmountRow(
                    _retailTenderLabel(copy, 'store_credit'),
                    account['store_credit'] as int,
                  ),
              ],
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(copy('Cancel')),
        ),
        FilledButton(
          onPressed: !valid
              ? null
              : () => Navigator.pop(context, <String, dynamic>{
                  'p_tenders': tenders,
                  'p_account_id': needsAccount ? _account!['id'] : null,
                  'p_cash_received': received,
                  'p_upi_verified': upi && _upiVerified,
                }),
          child: Text(copy('Record sale')),
        ),
      ],
    );
  }
}

Future<Map<String, dynamic>?> _findCounterAccount(
  BuildContext context,
  _Copy copy,
) => _showAdminDialog<Map<String, dynamic>>(
  context: context,
  builder: (_) => _CounterAccountDialog(copy: copy),
);

class _CounterAccountDialog extends ConsumerStatefulWidget {
  const _CounterAccountDialog({required this.copy});

  final _Copy copy;

  @override
  ConsumerState<_CounterAccountDialog> createState() =>
      _CounterAccountDialogState();
}

class _CounterAccountDialogState extends ConsumerState<_CounterAccountDialog> {
  final _email = TextEditingController();
  String? _status;
  bool _busy = false;

  @override
  void dispose() {
    _email.dispose();
    super.dispose();
  }

  Future<void> _find() async {
    if (_busy) return;
    final client = ref.read(connectedClientProvider);
    if (client == null) return;
    setState(() {
      _busy = true;
      _status = null;
    });
    try {
      final result = await client.rpc(
        'lookup_counter_customer',
        params: {'p_email': _email.text.trim()},
      );
      if (!mounted) return;
      if (result is Map) {
        Navigator.pop(context, _retailMap(result));
      } else {
        setState(
          () => _status = widget.copy(
            'Choose an active approved customer account.',
          ),
        );
      }
    } on PostgrestException catch (error) {
      if (!mounted) return;
      setState(() {
        _status = widget.copy(
          error.code == 'PGRST202' || error.code == '42883'
              ? 'Account search requires a database update.'
              : 'Choose an active approved customer account.',
        );
      });
    } catch (_) {
      if (mounted) setState(() => _status = widget.copy('Try again'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text(widget.copy('Add a customer account by email')),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          controller: _email,
          autofocus: true,
          enabled: !_busy,
          keyboardType: TextInputType.emailAddress,
          onSubmitted: (_) => _find(),
          decoration: InputDecoration(labelText: widget.copy('Email')),
        ),
        if (_status != null) Semantics(liveRegion: true, child: Text(_status!)),
      ],
    ),
    actions: [
      TextButton(
        onPressed: _busy ? null : () => Navigator.pop(context),
        child: Text(widget.copy('Cancel')),
      ),
      FilledButton(
        onPressed: _busy ? null : _find,
        child: Text(widget.copy('Find account')),
      ),
    ],
  );
}

class _CounterUnitSelection extends StatelessWidget {
  const _CounterUnitSelection({
    required this.units,
    required this.selected,
    required this.copy,
    required this.enabled,
    required this.onChanged,
  });

  final List<Map<String, dynamic>> units;
  final Map<String, dynamic>? selected;
  final _Copy copy;
  final bool enabled;
  final ValueChanged<Map<String, dynamic>?> onChanged;

  @override
  Widget build(BuildContext context) {
    if (units.isEmpty && selected == null) return const SizedBox.shrink();
    final current = selected?['id'] as String?;
    return DropdownButton<String>(
      isExpanded: true,
      value: units.any((unit) => unit['id'] == current) ? current : '',
      items: [
        DropdownMenuItem(value: '', child: Text(copy('Base stock unit'))),
        for (final unit in units)
          DropdownMenuItem(
            value: unit['id'] as String,
            child: Text('${unit['label']} × ${unit['base_quantity']}'),
          ),
      ],
      onChanged: enabled
          ? (value) => onChanged(
              units.where((unit) => unit['id'] == value).firstOrNull,
            )
          : null,
    );
  }
}

class _RetailOptionsDialog extends ConsumerStatefulWidget {
  const _RetailOptionsDialog({required this.products, required this.copy});

  final List<Product> products;
  final _Copy copy;

  @override
  ConsumerState<_RetailOptionsDialog> createState() =>
      _RetailOptionsDialogState();
}

class _RetailOptionsDialogState extends ConsumerState<_RetailOptionsDialog> {
  String? _product;

  Future<void> _unit(Map<String, dynamic>? unit) async {
    final product = _product!;
    final client = ref.read(connectedClientProvider)!;
    final changed = await _showAdminDialog<bool>(
      context: context,
      builder: (_) => _RetailSettingsEditor(
        title: widget.copy('Inventory conversion'),
        copy: widget.copy,
        fields: [
          (
            key: 'label',
            label: widget.copy('Unit name'),
            value: unit?['label'] as String? ?? '',
          ),
          (
            key: 'multiple',
            label: widget.copy('Base units per sale unit'),
            value: '${unit?['base_quantity'] ?? ''}',
          ),
        ],
        initialActive: unit?['active'] as bool? ?? true,
        save: (values, active) async {
          final multiple = int.tryParse(values['multiple']!);
          if (multiple == null || multiple < 1 || multiple > 99) {
            throw BakeryException(
              widget.copy('Enter a whole conversion between 1 and 99.'),
            );
          }
          await client.rpc(
            'save_counter_unit',
            params: {
              'p_id': unit?['id'],
              'p_product_id': product,
              'p_label': values['label'],
              'p_base_quantity': multiple,
              'p_active': active,
            },
          );
        },
      ),
    );
    if (changed == true && mounted) ref.invalidate(_retailOptions);
  }

  Future<void> _tax() async {
    final product = _product!;
    final client = ref.read(connectedClientProvider)!;
    await _perform(context, () async {
      final options = _retailMap(await client.rpc('counter_invoice_options'));
      if (!mounted) return;
      final record = _retailRows(
        options['products'],
      ).where((entry) => entry['product_id'] == product).firstOrNull;
      final rate = record?['rate_bps'] as int?;
      await _showAdminDialog<bool>(
        context: context,
        builder: (_) => _RetailSettingsEditor(
          title: widget.copy('Product HSN and GST'),
          copy: widget.copy,
          fields: [
            (key: 'hsn', label: 'HSN', value: record?['hsn'] as String? ?? ''),
            (
              key: 'rate',
              label: widget.copy('GST percentage'),
              value: rate == null ? '' : (rate / 100).toStringAsFixed(2),
            ),
          ],
          save: (values, _) async {
            final raw = values['rate']!;
            final hsn = values['hsn']!;
            final parsed = double.tryParse(raw);
            if ((raw.isNotEmpty || hsn.isNotEmpty) &&
                (parsed == null ||
                    !parsed.isFinite ||
                    parsed < 0 ||
                    parsed > 40 ||
                    !RegExp(r'^\d{1,2}(\.\d{1,2})?$').hasMatch(raw) ||
                    !RegExp(r'^(\d{4}|\d{6}|\d{8})$').hasMatch(hsn))) {
              throw BakeryException(
                widget.copy(
                  'Enter a 4, 6 or 8 digit HSN and a GST rate from 0% to 40%.',
                ),
              );
            }
            await client.rpc(
              'save_retail_product_tax',
              params: {
                'p_product_id': product,
                'p_hsn': hsn,
                'p_rate_bps': parsed == null ? null : (parsed * 100).round(),
              },
            );
          },
        ),
      );
    });
  }

  Future<void> _template() async {
    final client = ref.read(connectedClientProvider)!;
    final copy = widget.copy;
    await _perform(context, () async {
      final options = _retailMap(await client.rpc('counter_invoice_options'));
      if (!mounted) return;
      final template = options['template'] as Map?;
      await _showAdminDialog<bool>(
        context: context,
        builder: (_) => _RetailSettingsEditor(
          title: copy('Invoice template'),
          copy: copy,
          fields: [
            (
              key: 'seller',
              label: copy('Seller name'),
              value:
                  template?['seller'] as String? ?? ref.read(storeNameProvider),
            ),
            (
              key: 'address',
              label: copy('Seller address'),
              value:
                  template?['address'] as String? ??
                  ref.read(storeAddressProvider),
            ),
            (
              key: 'gstin',
              label: 'GSTIN',
              value: template?['gstin'] as String? ?? '',
            ),
            (
              key: 'footer',
              label: copy('Invoice footer'),
              value: template?['footer'] as String? ?? '',
            ),
          ],
          initialActive: template?['layout'] == 'itemized',
          switchLabel: copy('Itemize HSN and GST estimates'),
          save: (values, itemized) async {
            await client.rpc(
              'save_counter_invoice_template',
              params: {
                'p_layout': itemized == true ? 'itemized' : 'simple',
                'p_seller': values['seller'],
                'p_address': values['address'],
                'p_gstin': values['gstin'],
                'p_footer': values['footer'],
              },
            );
          },
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final copy = widget.copy;
    final options = ref.watch(_retailOptions);
    final mixed = ref.watch(_mixedCounterEnabled).valueOrNull;
    final units = _retailRows(
      options.valueOrNull?['units'],
    ).where((unit) => unit['product_id'] == _product);
    return AlertDialog(
      scrollable: true,
      title: Text(copy('Retail setup')),
      content: SizedBox(
        width: 500,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              copy(
                'Keep stock in the smallest unit you sell. Define larger units as a whole number of base units.',
              ),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              isExpanded: true,
              initialValue: _product,
              decoration: InputDecoration(labelText: copy('Product')),
              items: [
                for (final product in widget.products)
                  DropdownMenuItem(
                    value: product.id,
                    child: Text(product.name),
                  ),
              ],
              onChanged: (value) => setState(() => _product = value),
            ),
            for (final unit in units)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text('${unit['label']} × ${unit['base_quantity']}'),
                subtitle: Text(
                  copy(unit['active'] == true ? 'Active' : 'Inactive'),
                ),
                trailing: IconButton(
                  tooltip: copy('Edit'),
                  onPressed: () => _unit(unit),
                  icon: const Icon(Icons.edit_outlined),
                ),
              ),
            if (_product != null) ...[
              TextButton(
                onPressed: () => _unit(null),
                child: Text(copy('Add sale unit')),
              ),
              TextButton(
                onPressed: _tax,
                child: Text(copy('Product HSN and GST')),
              ),
            ],
            if (mixed != null)
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(copy('Enable split payments')),
                value: mixed,
                onChanged: (value) => _perform(context, () async {
                  await ref
                      .read(connectedClientProvider)
                      ?.rpc(
                        'save_mixed_counter_enabled',
                        params: {'p_enabled': value},
                      );
                  if (mounted) ref.invalidate(_mixedCounterEnabled);
                }),
              ),
            const Divider(),
            Text(
              copy(
                'Invoice tax values are estimates for internal review. Have the fields and rates checked before using them for tax reporting.',
              ),
            ),
            OutlinedButton(
              onPressed: _template,
              child: Text(copy('Invoice template')),
            ),
          ],
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: Text(copy('Close')),
        ),
      ],
    );
  }
}

class _RetailSettingsEditor extends StatefulWidget {
  const _RetailSettingsEditor({
    required this.title,
    required this.copy,
    required this.fields,
    required this.save,
    this.initialActive,
    this.switchLabel,
  });

  final String title;
  final _Copy copy;
  final List<({String key, String label, String value})> fields;
  final Future<void> Function(Map<String, String> values, bool? active) save;
  final bool? initialActive;
  final String? switchLabel;

  @override
  State<_RetailSettingsEditor> createState() => _RetailSettingsEditorState();
}

class _RetailSettingsEditorState extends State<_RetailSettingsEditor> {
  late final _controllers = {
    for (final field in widget.fields)
      field.key: TextEditingController(text: field.value),
  };
  late bool? _active = widget.initialActive;
  bool _busy = false;

  @override
  void dispose() {
    for (final controller in _controllers.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (_busy) return;
    setState(() => _busy = true);
    await _perform(context, () async {
      await widget.save({
        for (final field in _controllers.entries)
          field.key: field.value.text.trim(),
      }, _active);
      if (mounted) Navigator.pop(context, true);
    });
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text(widget.title),
    content: SizedBox(
      width: 400,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final field in widget.fields)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: TextField(
                enabled: !_busy,
                controller: _controllers[field.key],
                decoration: InputDecoration(labelText: field.label),
              ),
            ),
          if (_active case final bool active)
            SwitchListTile(
              value: active,
              onChanged: _busy
                  ? null
                  : (value) => setState(() => _active = value),
              title: Text(widget.switchLabel ?? widget.copy('Active')),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: _busy ? null : () => Navigator.pop(context),
        child: Text(widget.copy('Cancel')),
      ),
      FilledButton(
        onPressed: _busy ? null : _save,
        child: Text(widget.copy('Save')),
      ),
    ],
  );
}

class _RetailInvoiceButton extends ConsumerWidget {
  const _RetailInvoiceButton({required this.orderId, required this.copy});

  final String orderId;
  final _Copy copy;

  @override
  Widget build(BuildContext context, WidgetRef ref) => TextButton(
    onPressed: () => _perform(context, () async {
      final client = ref.read(connectedClientProvider)!;
      final invoice = await client.rpc(
        'get_counter_invoice',
        params: {'p_order': orderId},
      );
      if (invoice == null) {
        throw BakeryException(
          copy('No invoice template was active for this sale.'),
        );
      }
      final data = _retailMap(invoice);
      final bytes = await _retailInvoicePdf(data, copy);
      if (!context.mounted ||
          ref.read(userProvider).valueOrNull?.can('counter') != true) {
        return;
      }
      await _savePosPdf('counter-invoice-$orderId.pdf', bytes);
    }),
    child: Text(copy('Save invoice PDF')),
  );
}

Future<Uint8List> _retailInvoicePdf(
  Map<String, dynamic> data,
  _Copy copy,
) async {
  final template = _retailMap(data['template']);
  final itemized = template['layout'] == 'itemized';
  final lines = _retailRows(data['lines']);
  final document = pw.Document();
  document.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.a5,
      theme: await _receiptTheme(),
      margin: const pw.EdgeInsets.all(24),
      build: (_) => [
        pw.Text(
          template['seller'] as String,
          style: const pw.TextStyle(fontSize: 18),
        ),
        if (template['address'] != '') pw.Text(template['address'] as String),
        if (template['gstin'] != '') pw.Text('GSTIN ${template['gstin']}'),
        pw.SizedBox(height: 8),
        pw.Text(
          '${copy('Retail invoice')} ${_orderNumber(data['order_id'] as String)}',
        ),
        pw.Text(_dateTimeLabel(DateTime.parse(data['created_at'] as String))),
        pw.SizedBox(height: 12),
        pw.TableHelper.fromTextArray(
          headers: [
            copy('Product'),
            copy('Quantity'),
            copy('Total'),
            if (itemized) ...['HSN', 'GST %', copy('Estimated GST')],
          ],
          data: [
            for (final line in lines)
              [
                line['name'],
                line['quantity'],
                money(line['amount'] as int),
                if (itemized) ...[
                  line['hsn'] ?? '—',
                  line['rate_bps'] == null
                      ? '—'
                      : ((line['rate_bps'] as int) / 100).toStringAsFixed(2),
                  line['estimated_gst'] == null
                      ? '—'
                      : money(line['estimated_gst'] as int),
                ],
              ],
          ],
        ),
        pw.SizedBox(height: 12),
        pw.Text('${copy('Total')} ${money(data['total'] as int)}'),
        pw.Text(_retailTenderLabel(copy, data['tender'] as String)),
        for (final detail in _counterTenderPrintLines(copy, data))
          pw.Text(detail),
        if ((data['paid_without_cash'] as int) > 0)
          pw.Text(
            '${copy('Posted to account')} ${money(data['paid_without_cash'] as int)}',
          ),
        if (template['footer'] != '') pw.Text(template['footer'] as String),
        pw.SizedBox(height: 10),
        pw.Text(
          copy(
            'Tax estimates for internal review. Verify before tax reporting.',
          ),
        ),
      ],
    ),
  );
  return document.save();
}
