part of 'admin.dart';

final _financialSnapshot = FutureProvider.autoDispose<_OpsRow?>((ref) async {
  final client = ref.watch(connectedClientProvider);
  if (client == null) return null;
  try {
    return _opsRow(await client.rpc('shop_financial_snapshot'));
  } on PostgrestException catch (error) {
    if (error.code == 'PGRST202' || error.code == '42883') return null;
    rethrow;
  }
});

enum _AccountingFocus { suppliers, credit, expenses }

class _ShopAccounting extends ConsumerWidget {
  const _ShopAccounting({required this.copy, this.focus});

  final _Copy copy;
  final _AccountingFocus? focus;

  Future<void> _record(
    BuildContext context,
    WidgetRef ref,
    String rpc,
    String title, {
    _OpsRow parameters = const {},
    int? amount,
    bool repayment = false,
    bool expense = false,
  }) async {
    final client = ref.read(connectedClientProvider);
    final saved = await _showAdminDialog<bool>(
      context: context,
      builder: (_) => _LedgerEntryForm(
        copy: copy,
        title: title,
        fixedAmount: amount,
        category: expense ? 'supplies' : null,
        onSave: (data) async {
          final form = {...data, ...parameters};
          if (repayment) form['p_amount'] = -(form['p_amount'] as int);
          await client!.rpc(rpc, params: form);
        },
      ),
    );
    if (saved == true && context.mounted) {
      ref.invalidate(_financialSnapshot);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(copy('Entry saved.'))));
    }
  }

  Future<void> _approve(BuildContext context, WidgetRef ref) async {
    final client = ref.read(connectedClientProvider);
    final saved = await _showAdminDialog<bool>(
      context: context,
      builder: (_) => _ApproveCreditForm(
        copy: copy,
        onSave: (email, limit) async {
          await client!.rpc(
            'approve_shop_credit',
            params: {'p_email': email, 'p_limit': limit},
          );
        },
      ),
    );
    if (saved == true && context.mounted) {
      ref.invalidate(_financialSnapshot);
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(copy('Credit limit saved.'))));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(connectedClientProvider) == null) {
      return _ConnectOperations(copy: copy);
    }
    return _Read(
      value: ref.watch(_financialSnapshot),
      retry: () => ref.invalidate(_financialSnapshot),
      copy: copy,
      builder: (snapshot) {
        if (snapshot == null) {
          return _Empty(
            copy('Upgrade the staging database to use shop accounting.'),
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _Heading(
              title: copy('Accounting'),
              subtitle: copy(
                'Internal shop records. Record money only after it changes hands.',
              ),
            ),
            if (focus == null || focus == _AccountingFocus.suppliers)
              _Panel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _PanelTitle(copy('Supplier invoice balances')),
                    if (_opsRows(snapshot['payables']).isEmpty)
                      _Empty(copy('No supplier invoices.')),
                    for (final row in _opsRows(snapshot['payables']))
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          '${row['supplier']} · ${row['invoice_number']}',
                        ),
                        subtitle: Text(
                          '${row['purchased_on']} · ${copy('Outstanding')} ${money(_opsInt(row, 'due'))}',
                        ),
                        trailing: _opsInt(row, 'due') > 0
                            ? TextButton(
                                onPressed: () => _record(
                                  context,
                                  ref,
                                  'record_shop_supplier_payment',
                                  'Record supplier payment',
                                  parameters: {'p_purchase_id': row['id']},
                                ),
                                child: Text(copy('Record payment')),
                              )
                            : null,
                      ),
                    ExpansionTile(
                      key: const PageStorageKey('supplier-payment-history'),
                      tilePadding: EdgeInsets.zero,
                      title: Text(copy('Recent supplier payments')),
                      children: [
                        for (final row in _opsRows(
                          snapshot['supplier_payments'],
                        ))
                          ListTile(
                            title: Text(
                              '${row['invoice_number']} · ${row['reference']}',
                            ),
                            subtitle: Text(
                              '${row['occurred_on']} · ${money(_opsInt(row, 'amount'))}',
                            ),
                            trailing:
                                _opsInt(row, 'amount') > 0 &&
                                    row['reversed'] != true
                                ? TextButton(
                                    onPressed: () => _record(
                                      context,
                                      ref,
                                      'record_shop_supplier_payment',
                                      'Reverse supplier payment',
                                      parameters: {
                                        'p_purchase_id': row['purchase_id'],
                                        'p_reverses': row['id'],
                                      },
                                      amount: _opsInt(row, 'amount'),
                                    ),
                                    child: Text(copy('Reverse')),
                                  )
                                : null,
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            if (focus == null) const SizedBox(height: 14),
            if (focus == null || focus == _AccountingFocus.credit)
              _Panel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _PanelTitle(copy('Udhar accounts')),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: OutlinedButton(
                        onPressed: () => _approve(context, ref),
                        child: Text(copy('Approve credit limit')),
                      ),
                    ),
                    if (_opsRows(snapshot['credit_accounts']).isEmpty)
                      _Empty(copy('No approved Udhar accounts.')),
                    for (final account in _opsRows(snapshot['credit_accounts']))
                      _CreditAccountRow(
                        copy: copy,
                        account: account,
                        entries: _opsRows(snapshot['credit_entries'])
                            .where(
                              (entry) => entry['account_id'] == account['id'],
                            )
                            .toList(),
                        add: (repayment) => _record(
                          context,
                          ref,
                          'record_shop_credit_entry',
                          repayment
                              ? 'Record repayment'
                              : 'Record Udhar charge',
                          parameters: {'p_account_id': account['id']},
                          repayment: repayment,
                        ),
                      ),
                  ],
                ),
              ),
            if (focus == null) const SizedBox(height: 14),
            if (focus == null || focus == _AccountingFocus.expenses)
              _Panel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _PanelTitle(copy('Shop expenses')),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: OutlinedButton(
                        onPressed: () => _record(
                          context,
                          ref,
                          'record_shop_expense',
                          'Record expense',
                          expense: true,
                        ),
                        child: Text(copy('Record expense')),
                      ),
                    ),
                    for (final row in _opsRows(snapshot['expenses']))
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          '${copy(_expenseLabels[row['category']] ?? 'Other')} · ${row['reference']}',
                        ),
                        subtitle: Text(
                          '${row['occurred_on']} · ${money(_opsInt(row, 'amount'))}',
                        ),
                        trailing:
                            _opsInt(row, 'amount') > 0 &&
                                row['reversed'] != true
                            ? TextButton(
                                onPressed: () => _record(
                                  context,
                                  ref,
                                  'record_shop_expense',
                                  'Reverse expense',
                                  parameters: {
                                    'p_category': row['category'],
                                    'p_reverses': row['id'],
                                  },
                                  amount: _opsInt(row, 'amount'),
                                ),
                                child: Text(copy('Reverse')),
                              )
                            : null,
                      ),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }
}

class _CreditAccountRow extends StatelessWidget {
  const _CreditAccountRow({
    required this.copy,
    required this.account,
    required this.entries,
    required this.add,
  });

  final _Copy copy;
  final _OpsRow account;
  final List<_OpsRow> entries;
  final ValueChanged<bool> add;

  @override
  Widget build(BuildContext context) {
    final balance = _opsInt(account, 'balance');
    final limit = _opsInt(account, 'credit_limit');
    return ExpansionTile(
      key: PageStorageKey('udhar-${account['id']}'),
      tilePadding: EdgeInsets.zero,
      title: Text(account['customer'] as String),
      subtitle: Text(
        '${copy('Outstanding')} ${money(balance)} · ${copy('Limit')} ${money(limit)}',
      ),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          children: [
            if (account['active'] == true && limit > balance)
              OutlinedButton(
                onPressed: () => add(false),
                child: Text(copy('Record Udhar charge')),
              ),
            if (balance > 0)
              OutlinedButton(
                onPressed: () => add(true),
                child: Text(copy('Record repayment')),
              ),
          ],
        ),
        for (final entry in entries)
          ListTile(
            title: Text(entry['reference'] as String),
            subtitle: Text(
              '${entry['occurred_on']} · ${money(_opsInt(entry, 'amount'))}',
            ),
          ),
      ],
    );
  }
}

const _expenseLabels = {
  'rent': 'Rent',
  'utilities': 'Utilities',
  'payroll': 'Payroll',
  'supplies': 'Supplies',
  'other': 'Other',
};

class _LedgerEntryForm extends StatefulWidget {
  const _LedgerEntryForm({
    required this.copy,
    required this.title,
    this.fixedAmount,
    this.category,
    required this.onSave,
  });

  final _Copy copy;
  final String title;
  final int? fixedAmount;
  final String? category;
  final Future<void> Function(_OpsRow) onSave;

  @override
  State<_LedgerEntryForm> createState() => _LedgerEntryFormState();
}

class _LedgerEntryFormState extends State<_LedgerEntryForm> {
  final _amount = TextEditingController();
  final _reference = TextEditingController();
  final _request = _OperationRequestId();
  late String? _category = widget.category;
  DateTime _day = _todayInSurat();

  @override
  void dispose() {
    _amount.dispose();
    _reference.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final copy = widget.copy;
    return _AdminForm(
      copy: copy,
      title: copy(widget.title),
      fields: [
        if (widget.fixedAmount case final fixed?)
          Text(money(fixed))
        else
          _paiseInput(_amount, copy, 'Amount (₹)'),
        _input(_reference, copy, 'Transaction reference', required: true),
        if (_category != null)
          DropdownButtonFormField<String>(
            initialValue: _category,
            decoration: InputDecoration(labelText: copy('Expense category')),
            items: [
              for (final entry in _expenseLabels.entries)
                DropdownMenuItem(
                  value: entry.key,
                  child: Text(copy(entry.value)),
                ),
            ],
            onChanged: (value) => setState(() => _category = value),
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            icon: const Icon(Icons.event_outlined),
            label: Text(_isoDay(_day)),
            onPressed: () async {
              final day = await _chooseDay(context, _day);
              if (mounted && day != null) setState(() => _day = day);
            },
          ),
        ),
      ],
      onSave: () {
        final amount = widget.fixedAmount ?? _parsePaise(_amount.text)!;
        if (amount == 0) {
          throw BakeryException(copy('Enter a positive amount.'));
        }
        final data = <String, Object?>{
          'p_amount': amount,
          'p_reference': _reference.text.trim(),
          'p_day': _isoDay(_day),
          if (_category != null) 'p_category': _category,
        };
        return widget.onSave({...data, 'p_id': _request.forData(data)});
      },
    );
  }
}

class _ApproveCreditForm extends StatefulWidget {
  const _ApproveCreditForm({required this.copy, required this.onSave});

  final _Copy copy;
  final Future<void> Function(String, int) onSave;

  @override
  State<_ApproveCreditForm> createState() => _ApproveCreditFormState();
}

class _ApproveCreditFormState extends State<_ApproveCreditForm> {
  final _email = TextEditingController();
  final _limit = TextEditingController();

  @override
  void dispose() {
    _email.dispose();
    _limit.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final copy = widget.copy;
    return _AdminForm(
      copy: copy,
      title: copy('Approve credit limit'),
      fields: [
        Text(
          copy(
            'Enter zero to pause new Udhar charges. Repayments can still be recorded.',
          ),
        ),
        _input(_email, copy, 'Customer email', required: true),
        _paiseInput(_limit, copy, 'Credit limit (₹)'),
      ],
      onSave: () =>
          widget.onSave(_email.text.trim(), _parsePaise(_limit.text)!),
    );
  }
}

class _ShopStockValuation extends ConsumerWidget {
  const _ShopStockValuation({required this.copy});

  final _Copy copy;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return AlertDialog(
      title: Text(copy('Stock value and reorder')),
      content: SizedBox(
        width: 480,
        child: _Read(
          value: ref.watch(_valuationSnapshot),
          retry: () => ref.invalidate(_valuationSnapshot),
          copy: copy,
          builder: (report) {
            if (report == null) {
              return _Empty(
                copy('Upgrade the staging database to use shop accounting.'),
              );
            }
            return SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    '${copy('Inventory value')} · ${money(_opsInt(report, 'total_value'))}',
                  ),
                  Text(
                    '${copy('Of which expired')} · ${money(_opsInt(report, 'expired_value'))}',
                  ),
                  Text(
                    '${copy('Units with estimated cost')} · ${_opsInt(report, 'estimated_units')}',
                  ),
                  Text(
                    copy(
                      'Receipt cost by batch. Other units use the current catalogue cost.',
                    ),
                  ),
                  const SizedBox(height: 12),
                  _PanelTitle(copy('Reorder to minimum threshold')),
                  for (final row in _opsRows(report['recommendations']))
                    ListTile(
                      title: Text(row['product'] as String),
                      subtitle: Text(
                        '${copy('Available')} ${row['available']} · ${copy('Add')} ${row['suggested_units']}',
                      ),
                    ),
                ],
              ),
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(copy('Close')),
        ),
      ],
    );
  }
}

final _valuationSnapshot = FutureProvider.autoDispose<_OpsRow?>((ref) async {
  final client = ref.watch(connectedClientProvider);
  if (client == null) return null;
  try {
    return _opsRow(await client.rpc('get_shop_stock_valuation'));
  } on PostgrestException catch (error) {
    if (error.code == 'PGRST202' || error.code == '42883') return null;
    rethrow;
  }
});
