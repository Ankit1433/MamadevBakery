part of 'admin.dart';

final _deliveryCost = FutureProvider.autoDispose.family<int?, String>((
  ref,
  id,
) async {
  final client = ref.watch(connectedClientProvider);
  return client == null
      ? null
      : (await client.rpc('get_delivery_cost', params: {'p_order_id': id})
                as num?)
            ?.toInt();
});

class _DeliveryCostEditor extends ConsumerWidget {
  const _DeliveryCostEditor({required this.order, required this.copy});
  final BakeryOrder order;
  final _Copy copy;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final client = ref.watch(connectedClientProvider);
    if (client == null) return const SizedBox.shrink();
    final cost = _deliveryCost(order.id);
    return _Read(
      value: ref.watch(cost),
      retry: () => ref.invalidate(cost),
      copy: copy,
      builder: (amount) => Row(
        children: [
          Expanded(
            child: Text(
              amount == null
                  ? copy('Delivery cost not recorded')
                  : '${copy('Actual delivery cost')}  ${money(amount)}',
            ),
          ),
          TextButton(
            onPressed: () async {
              final saved = await _showAdminDialog<bool>(
                context: context,
                builder: (_) => _DeliveryAmountForm(
                  copy: copy,
                  previous: amount,
                  save: (value) async {
                    await client.rpc(
                      'record_delivery_cost',
                      params: {'p_order_id': order.id, 'p_cost': value},
                    );
                  },
                ),
              );
              if (saved == true && context.mounted) ref.invalidate(cost);
            },
            child: Text(copy('Record delivery cost')),
          ),
        ],
      ),
    );
  }
}

class _DeliveryAmountForm extends StatefulWidget {
  const _DeliveryAmountForm({
    required this.copy,
    required this.previous,
    required this.save,
  });
  final _Copy copy;
  final int? previous;
  final Future<void> Function(int) save;

  @override
  State<_DeliveryAmountForm> createState() => _DeliveryAmountFormState();
}

class _DeliveryAmountFormState extends State<_DeliveryAmountForm> {
  late final _amount = TextEditingController(
    text: _amountText(widget.previous),
  );

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _AdminForm(
    copy: widget.copy,
    title: widget.copy('Record delivery cost'),
    fields: [_paiseInput(_amount, widget.copy, 'Actual delivery cost (₹)')],
    onSave: () => widget.save(_parsePaise(_amount.text)!),
  );
}

final _deliveryReport = FutureProvider.autoDispose
    .family<_OpsRow, ({String from, String to})>((ref, day) async {
      final client = ref.watch(connectedClientProvider);
      return client == null
          ? {}
          : _opsRow(
              await client.rpc(
                'get_shop_delivery_report',
                params: {'p_from': day.from, 'p_to': day.to},
              ),
            );
    });

class _DeliveryReport extends ConsumerWidget {
  const _DeliveryReport({
    required this.copy,
    required this.start,
    required this.end,
  });
  final _Copy copy;
  final DateTime start, end;

  Future<void> _export(BuildContext context, List<_OpsRow> rows) async {
    await _perform(context, () async {
      final records = [
        [
          'order_id',
          'completed_at_ist',
          'fee_paise',
          'actual_cost_paise',
          'contribution_paise',
        ],
        for (final row in rows)
          [
            row['order_id'] as String,
            _dateTimeLabel(DateTime.parse(row['completed_at'] as String)),
            _opsInt(row, 'fee'),
            if (row['actual_cost'] == null) ...[
              '',
              '',
            ] else ...[
              _opsInt(row, 'actual_cost'),
              _opsInt(row, 'fee') - _opsInt(row, 'actual_cost'),
            ],
          ],
      ];
      final csv = records
          .map((row) => row.map(_csvCell).join(','))
          .join('\r\n');
      await FilePicker.platform.saveFile(
        dialogTitle: copy('Export delivery CSV'),
        fileName: 'bakery-delivery-${_isoDay(start)}-${_isoDay(end)}.csv',
        type: FileType.custom,
        allowedExtensions: const ['csv'],
        bytes: Uint8List.fromList(utf8.encode('$csv\r\n')),
      );
    });
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(connectedClientProvider) == null) {
      return const SizedBox.shrink();
    }
    final request = _deliveryReport((from: _isoDay(start), to: _isoDay(end)));
    return Padding(
      padding: const EdgeInsets.only(top: 16),
      child: _Read(
        value: ref.watch(request),
        retry: () => ref.invalidate(request),
        copy: copy,
        builder: (report) {
          final count = _opsInt(report, 'count');
          final priced = _opsInt(report, 'priced_count');
          final rows = _opsRows(report['rows']);
          return _Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _PanelTitle(copy('Delivery contribution')),
                const SizedBox(height: 6),
                Text(
                  '${copy('Deliveries with cost recorded')}  $priced / $count',
                ),
                _AmountRow(
                  copy('Delivery fees collected'),
                  _opsInt(report, 'fees'),
                ),
                _AmountRow(
                  copy('Recorded delivery expenses'),
                  _opsInt(report, 'actual_costs'),
                ),
                _AmountRow(
                  copy('Contribution on priced deliveries'),
                  _opsInt(report, 'contribution'),
                  strong: true,
                ),
                if (priced < count)
                  Text(
                    copy(
                      'Delivery fees without a recorded expense are excluded from contribution.',
                    ),
                  ),
                const SizedBox(height: 8),
                if (rows.isNotEmpty)
                  OutlinedButton.icon(
                    onPressed: () => _export(context, rows),
                    icon: const Icon(Icons.download_outlined),
                    label: Text(copy('Export delivery CSV')),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}
