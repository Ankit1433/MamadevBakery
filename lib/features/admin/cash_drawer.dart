part of 'admin.dart';

final _cashDayProvider = FutureProvider.autoDispose.family<_OpsRow, String>((
  ref,
  day,
) async {
  final client = ref.watch(connectedClientProvider);
  return client == null
      ? {}
      : _opsRow(await client.rpc('get_shop_cash_day', params: {'p_day': day}));
});

const _cashFigureLabels = <String, String>{
  'counter_cash': 'Counter cash received',
  'order_cash': 'Pickup and delivery cash received',
  'cash_refunds': 'Cash refunded',
  'cash_in': 'Manual cash in',
  'cash_out': 'Manual cash out',
  'upi': 'UPI collected',
  'card': 'Card collected',
  'upi_item_refunds': 'UPI item returns',
  'card_item_refunds': 'Card item returns',
  'counter_udhar': 'Counter Udhar posted',
  'counter_store_credit': 'Counter store credit redeemed',
};

int _drawerActivity(_OpsRow figures) =>
    _opsInt(figures, 'counter_cash') +
    _opsInt(figures, 'order_cash') +
    _opsInt(figures, 'cash_in') -
    _opsInt(figures, 'cash_refunds') -
    _opsInt(figures, 'cash_out');

class _CashDrawer extends ConsumerStatefulWidget {
  const _CashDrawer({required this.copy});
  final _Copy copy;

  @override
  ConsumerState<_CashDrawer> createState() => _CashDrawerState();
}

class _CashDrawerState extends ConsumerState<_CashDrawer> {
  DateTime _day = _todayInSurat();

  Future<void> _selectDate() async {
    final day = await _chooseDay(context, _day);
    if (mounted && day != null) setState(() => _day = day);
  }

  Future<void> _edit({
    required bool close,
    required _OpsRow? previous,
    required _OpsRow figures,
    required SupabaseClient client,
  }) async {
    final day = _isoDay(_day);
    final provider = _cashDayProvider(day);
    final result = await _showAdminDialog<bool>(
      context: context,
      builder: (_) => _CashDrawerForm(
        copy: widget.copy,
        previous: previous,
        figures: figures,
        close: close,
        save: (values) async {
          final fn = close
              ? 'close_shop_cash_day'
              : 'record_shop_cash_movement';
          await client.rpc(fn, params: {...values, 'p_day': day});
        },
      ),
    );
    if (result == true && mounted) ref.invalidate(provider);
  }

  @override
  Widget build(BuildContext context) {
    final copy = widget.copy;
    final client = ref.watch(connectedClientProvider);
    if (client == null) return _ConnectOperations(copy: copy);
    final day = _isoDay(_day);
    final provider = _cashDayProvider(day);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Heading(
          title: copy('Cash close'),
          subtitle: copy(
            'Count the cash drawer using the Surat business date.',
          ),
          actions: [
            OutlinedButton.icon(
              icon: const Icon(Icons.event_outlined),
              label: Text(day),
              onPressed: _selectDate,
            ),
            IconButton(
              tooltip: copy('Refresh cash activity'),
              onPressed: () => ref.invalidate(provider),
              icon: const Icon(Icons.refresh),
            ),
          ],
        ),
        _Read(
          value: ref.watch(provider),
          retry: () => ref.invalidate(provider),
          copy: copy,
          builder: (data) {
            final figures = _opsRow(data['figures']);
            final entries = _opsRows(data['movements']);
            final closings = _opsRows(data['closings']);
            final latest = closings.firstOrNull;
            final saved = latest == null ? null : _opsRow(latest['figures']);
            final changed =
                saved != null &&
                _cashFigureLabels.keys.any(
                  (key) => _opsInt(saved, key) != _opsInt(figures, key),
                );
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _TwoPanels(
                  left: _Panel(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _PanelTitle(copy('Recorded collections and movements')),
                        const SizedBox(height: 8),
                        for (final entry in _cashFigureLabels.entries)
                          _AmountRow(
                            copy(entry.value),
                            _opsInt(figures, entry.key),
                          ),
                        const Divider(),
                        _AmountRow(
                          copy('Net cash activity'),
                          _drawerActivity(figures),
                          strong: true,
                        ),
                        const SizedBox(height: 8),
                        Text(
                          copy(
                            'Count only money present in the drawer. Record cash held by a rider as cash out until deposited.',
                          ),
                        ),
                        const SizedBox(height: 12),
                        OutlinedButton.icon(
                          onPressed: () => _edit(
                            close: false,
                            previous: latest,
                            figures: figures,
                            client: client,
                          ),
                          icon: const Icon(Icons.swap_horiz),
                          label: Text(copy('Record cash movement')),
                        ),
                      ],
                    ),
                  ),
                  right: _Panel(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _PanelTitle(copy('Latest close')),
                        if (latest == null)
                          _Empty(copy('No closing entry for this date.'))
                        else ...[
                          Text(
                            '${copy('Version')} ${latest['version']} · ${_dateTimeLabel(DateTime.parse(latest['created_at'] as String))}',
                          ),
                          _AmountRow(
                            copy('Opening float'),
                            _opsInt(latest, 'opening_cash'),
                          ),
                          _AmountRow(
                            copy('Expected cash'),
                            _opsInt(latest, 'expected_cash'),
                          ),
                          _AmountRow(
                            copy('Counted cash'),
                            _opsInt(latest, 'counted_cash'),
                          ),
                          _AmountRow(
                            copy('Variance'),
                            _opsInt(latest, 'variance'),
                            strong: true,
                          ),
                          if ((latest['note'] as String).isNotEmpty)
                            Text(latest['note'] as String),
                          if (changed)
                            Padding(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              child: Text(
                                copy(
                                  'Cash activity changed since the saved close. Review it before saving a correction.',
                                ),
                              ),
                            ),
                        ],
                        const SizedBox(height: 8),
                        FilledButton.icon(
                          onPressed: () => _edit(
                            close: true,
                            previous: latest,
                            figures: figures,
                            client: client,
                          ),
                          icon: const Icon(Icons.task_alt),
                          label: Text(
                            copy(
                              latest == null
                                  ? 'Close cash day'
                                  : 'Save a correction',
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 14),
                _TwoPanels(
                  left: _Panel(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _PanelTitle(copy('Cash movements')),
                        if (entries.isEmpty)
                          _Empty(copy('No manual cash movements.')),
                        for (final entry in entries)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            dense: true,
                            title: Text(entry['reason'] as String),
                            subtitle: Text(
                              _dateTimeLabel(
                                DateTime.parse(entry['created_at'] as String),
                              ),
                            ),
                            trailing: Text(
                              money(
                                _opsInt(entry, 'amount') *
                                    (entry['direction'] == 'out' ? -1 : 1),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  right: _Panel(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _PanelTitle(copy('Closing history')),
                        if (closings.isEmpty)
                          _Empty(copy('No closing entry for this date.')),
                        for (final entry in closings)
                          ExpansionTile(
                            tilePadding: EdgeInsets.zero,
                            title: Text(
                              '${copy('Version')} ${entry['version']}',
                            ),
                            subtitle: Text(
                              _dateTimeLabel(
                                DateTime.parse(entry['created_at'] as String),
                              ),
                            ),
                            expandedCrossAxisAlignment:
                                CrossAxisAlignment.stretch,
                            children: [
                              _AmountRow(
                                copy('Expected cash'),
                                _opsInt(entry, 'expected_cash'),
                              ),
                              _AmountRow(
                                copy('Counted cash'),
                                _opsInt(entry, 'counted_cash'),
                              ),
                              _AmountRow(
                                copy('Variance'),
                                _opsInt(entry, 'variance'),
                              ),
                              if ((entry['note'] as String).isNotEmpty)
                                Text(entry['note'] as String),
                            ],
                          ),
                      ],
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ],
    );
  }
}

class _CashDrawerForm extends StatefulWidget {
  const _CashDrawerForm({
    required this.copy,
    required this.close,
    required this.figures,
    required this.previous,
    required this.save,
  });

  final _Copy copy;
  final bool close;
  final _OpsRow figures;
  final _OpsRow? previous;
  final Future<void> Function(_OpsRow) save;

  @override
  State<_CashDrawerForm> createState() => _CashDrawerFormState();
}

class _CashDrawerFormState extends State<_CashDrawerForm> {
  final _id = _OperationRequestId();
  final _note = TextEditingController();
  late final _opening = TextEditingController(
    text: _amountText(
      widget.previous == null ? 0 : _opsInt(widget.previous!, 'opening_cash'),
    ),
  );
  final _amount = TextEditingController();
  String _direction = 'in';

  @override
  void dispose() {
    _note.dispose();
    _opening.dispose();
    _amount.dispose();
    super.dispose();
  }

  Future<void> _save() {
    final amount = _parsePaise(_amount.text)!;
    final data = widget.close
        ? <String, Object?>{
            'p_opening': _parsePaise(_opening.text)!,
            'p_counted': amount,
            'p_expected':
                _parsePaise(_opening.text)! + _drawerActivity(widget.figures),
            'p_note': _note.text.trim(),
            'p_previous': widget.previous?['id'],
          }
        : <String, Object?>{
            'p_amount': amount,
            'p_direction': _direction,
            'p_reason': _note.text.trim(),
          };
    if (!widget.close && amount == 0) {
      throw BakeryException(
        widget.copy('Enter a cash amount greater than zero.'),
      );
    }
    return widget.save({...data, 'p_request_id': _id.forData(data)});
  }

  @override
  Widget build(BuildContext context) {
    final copy = widget.copy;
    return _AdminForm(
      copy: copy,
      title: copy(
        widget.close
            ? (widget.previous == null ? 'Close cash day' : 'Save a correction')
            : 'Record cash movement',
      ),
      onSave: _save,
      fields: [
        if (widget.close) ...[
          _paiseInput(_opening, copy, 'Opening float (₹)'),
          _paiseInput(_amount, copy, 'Counted cash (₹)'),
          ValueListenableBuilder<TextEditingValue>(
            valueListenable: _opening,
            builder: (context, value, _) {
              final opening = _parsePaise(value.text) ?? 0;
              return _AmountRow(
                copy('Expected cash'),
                opening + _drawerActivity(widget.figures),
              );
            },
          ),
          _input(
            _note,
            copy,
            'Notes',
            lines: 3,
            required: widget.previous != null,
          ),
        ] else ...[
          DropdownButtonFormField<String>(
            initialValue: _direction,
            isExpanded: true,
            decoration: InputDecoration(labelText: copy('Cash direction')),
            items: [
              DropdownMenuItem(
                value: 'in',
                child: Text(copy('Manual cash in')),
              ),
              DropdownMenuItem(
                value: 'out',
                child: Text(copy('Manual cash out')),
              ),
            ],
            onChanged: (value) {
              if (value != null) setState(() => _direction = value);
            },
          ),
          _paiseInput(_amount, copy, 'Cash amount (₹)'),
          _input(_note, copy, 'Reason', required: true, lines: 2),
        ],
      ],
    );
  }
}
