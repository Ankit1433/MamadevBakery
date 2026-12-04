part of 'analytics_panel.dart';

final _ownerSummaryProvider = FutureProvider.autoDispose.family<_Row?, String>((
  ref,
  day,
) async {
  final client = ref.watch(connectedClientProvider);
  if (client == null) return null;
  try {
    return _row(
      await client.rpc('get_bakery_business_day', params: {'p_day': day}),
    );
  } on PostgrestException catch (error) {
    if (!_missingRpc(error)) rethrow;
    try {
      return _row(
        await client.rpc('get_bakery_owner_day', params: {'p_day': day}),
      );
    } on PostgrestException catch (legacyError) {
      if (_missingRpc(legacyError)) return null;
      rethrow;
    }
  }
});

int? _parseHundredths(String? text) {
  final value = text?.trim() ?? '';
  if (!RegExp(r'^\d{1,9}(\.\d{1,2})?$').hasMatch(value)) return null;
  final pieces = value.split('.');
  return int.parse(pieces.first) * 100 +
      int.parse((pieces.length > 1 ? pieces[1] : '').padRight(2, '0'));
}

String _decimalAmount(int hundredths) {
  final value = hundredths.abs();
  final whole = value ~/ 100;
  final fraction = (value % 100).toString().padLeft(2, '0');
  return '${hundredths < 0 ? '-' : ''}$whole.$fraction';
}

typedef _DailyGoals = ({int? revenue, int? margin});

class OwnerDailySummaryCard extends ConsumerStatefulWidget {
  const OwnerDailySummaryCard({this.languageCode, super.key});

  final String? languageCode;

  @override
  ConsumerState<OwnerDailySummaryCard> createState() =>
      _OwnerDailySummaryCardState();
}

class _OwnerDailySummaryCardState extends ConsumerState<OwnerDailySummaryCard> {
  bool _yesterday = false;
  bool _saving = false;

  String _copy(String english) => _translateAnalytics(
    widget.languageCode ?? Localizations.localeOf(context).languageCode,
    english,
  );

  Future<void> _export(String day, _Row data, {required bool asPdf}) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final rows = _dailyBusinessRows(data, _copy);
      if (asPdf) {
        final bytes = await _dailyBusinessPdf(day, rows, _copy);
        if (!mounted || ref.read(userProvider).valueOrNull?.isAdmin != true) {
          return;
        }
        await FilePicker.platform.saveFile(
          fileName: 'bakery-daily-summary-$day.pdf',
          type: FileType.custom,
          allowedExtensions: const ['pdf'],
          bytes: bytes,
        );
      } else {
        final draft = [
          _copy('Daily shop summary'),
          '$day · ${_copy('Surat time')}',
          for (final (label, value) in rows) '$label  $value',
        ].join('\n');
        if (!await _openWhatsAppDraft(draft)) {
          throw StateError('WhatsApp unavailable');
        }
      }
    } catch (problem, stack) {
      debugPrint('PDF fixture error: $problem $stack');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(_copy('Could not export the summary. Try again.')),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _editGoals(String day, _Row record) async {
    final client = ref.read(connectedClientProvider);
    if (_saving || client == null) return;
    final goals = await showDialog<_DailyGoals>(
      context: context,
      builder: (_) => _DailyGoalsDialog(
        goals: (
          revenue: (record['revenue_goal_paise'] as num?)?.toInt(),
          margin: (record['margin_goal_bps'] as num?)?.toInt(),
        ),
        day: day,
        copy: _copy,
      ),
    );
    if (!mounted || goals == null) return;
    setState(() => _saving = true);
    try {
      await client.rpc(
        'set_bakery_owner_day_goals',
        params: {
          'p_day': day,
          'p_revenue_goal_paise': goals.revenue,
          'p_margin_goal_bps': goals.margin,
        },
      );
      if (mounted) ref.invalidate(_ownerSummaryProvider(day));
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(_copy('The analytics action failed. Try again.')),
        ),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (ref.watch(userProvider).valueOrNull?.isAdmin != true ||
        ref.watch(connectedClientProvider) == null) {
      return const SizedBox.shrink();
    }
    final today = _suratToday();
    final day = _day(
      _yesterday ? today.subtract(const Duration(days: 1)) : today,
    );
    final snapshot = ref.watch(_ownerSummaryProvider(day));
    return snapshot.when(
      loading: () => const SizedBox.shrink(),
      error: (_, _) => Card(
        child: ListTile(
          title: Text(_copy('Could not load the daily summary.')),
          trailing: IconButton(
            tooltip: _copy('Retry'),
            onPressed: () => ref.invalidate(_ownerSummaryProvider(day)),
            icon: const Icon(Icons.refresh),
          ),
        ),
      ),
      data: (summary) {
        if (summary == null || summary['enabled'] != true) {
          return const SizedBox.shrink();
        }
        return _summary(day, summary);
      },
    );
  }

  Widget _summary(String day, _Row data) {
    final revenue = _integer(data['net_revenue_paise']);
    final margin = (data['gross_margin_bps'] as num?)?.toInt();
    final revenueGoal = (data['revenue_goal_paise'] as num?)?.toInt();
    final marginGoal = (data['margin_goal_bps'] as num?)?.toInt();
    final lowStock = _integer(data['low_stock_products']);
    final expiry = _integer(data['expiring_products']);
    final deadStock = _integer(data['dead_stock_products']);
    final unpricedDeliveries = _integer(data['unpriced_deliveries']);
    final needsFulfilment = _integer(data['open_orders']);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _copy('Daily shop summary'),
              style: Theme.of(context).textTheme.titleLarge,
            ),
            Text('$day · ${_copy('Surat time')}'),
            if (data['partial_day'] == true)
              Text(_copy('Today’s totals are still in progress.')),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                ChoiceChip(
                  label: Text(_copy('Today')),
                  selected: !_yesterday,
                  onSelected: (selected) {
                    if (selected) setState(() => _yesterday = false);
                  },
                ),
                ChoiceChip(
                  label: Text(_copy('Yesterday')),
                  selected: _yesterday,
                  onSelected: (selected) {
                    if (selected) setState(() => _yesterday = true);
                  },
                ),
                OutlinedButton(
                  onPressed: _saving ? null : () => _editGoals(day, data),
                  child: Text(_copy('Edit daily goals')),
                ),
                IconButton(
                  tooltip: _copy('Refresh summary'),
                  onPressed: () => ref.invalidate(_ownerSummaryProvider(day)),
                  icon: const Icon(Icons.refresh),
                ),
              ],
            ),
            const SizedBox(height: 8),
            if (data.containsKey('gross_sales_paise')) ...[
              _BusinessDayDetails(data: data, copy: _copy),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: _saving
                        ? null
                        : () => _export(day, data, asPdf: true),
                    icon: const Icon(Icons.picture_as_pdf_outlined),
                    label: Text(_copy('Export daily PDF')),
                  ),
                  OutlinedButton.icon(
                    onPressed: _saving
                        ? null
                        : () => _export(day, data, asPdf: false),
                    icon: const Icon(Icons.chat_bubble_outline),
                    label: Text(_copy('Share via WhatsApp')),
                  ),
                ],
              ),
              const SizedBox(height: 8),
            ],
            Text(
              _copy('Recorded results'),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            Text('${_copy('Net sales')} · ${money(revenue)}'),
            Text(
              '${_copy('Recorded refunds')} · ${money(_integer(data['refunds_paise']))}',
            ),
            Text(
              '${_copy('Completed sales')} · ${_integer(data['completed_orders'])}',
            ),
            Text(
              '${_copy('Gross margin after refunds')} · '
              '${margin == null ? _copy('Unavailable without positive net merchandise sales') : '${_decimalAmount(margin)}%'}',
            ),
            if (revenueGoal != null)
              Text('${_copy('Revenue goal')} · ${money(revenueGoal)}'),
            if (revenueGoal != null && revenue < revenueGoal)
              Text(
                '${_copy('Revenue remaining')} · ${money(revenueGoal - revenue)}',
              ),
            if (marginGoal != null)
              Text(
                '${_copy('Gross margin goal')} · ${_decimalAmount(marginGoal)}%',
              ),
            if (marginGoal != null && margin != null && margin < marginGoal)
              Text(
                _copy(
                  'Gross margin is below goal. Review product costs and discounts.',
                ),
              ),
            if (revenueGoal == null && marginGoal == null)
              Text(_copy('Set a revenue or margin goal for this day.')),
            const SizedBox(height: 8),
            Text(
              _copy('Shop actions'),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            Text(_copy('Stock and open orders reflect the current shop.')),
            if (needsFulfilment > 0)
              Text(
                '$needsFulfilment · ${_copy('Orders to review in Fulfilment')}',
              ),
            if (lowStock > 0)
              Text(
                '$lowStock · ${_copy('Low-stock products to review in Inventory')}',
              ),
            if (expiry > 0)
              Text(
                '$expiry · ${_copy('Products with units expiring within seven days')}',
              ),
            if (deadStock > 0)
              Text(
                '$deadStock · ${_copy('Products with older stock and no sales in 30 days')}',
              ),
            if (unpricedDeliveries > 0)
              Text(
                '$unpricedDeliveries · ${_copy('Deliveries missing a recorded cost')}',
              ),
            if (needsFulfilment +
                    lowStock +
                    expiry +
                    deadStock +
                    unpricedDeliveries ==
                0)
              Text(_copy('There are no alerts in these checks.')),
          ],
        ),
      ),
    );
  }
}

class _DailyGoalsDialog extends StatefulWidget {
  const _DailyGoalsDialog({
    required this.goals,
    required this.day,
    required this.copy,
  });

  final _DailyGoals goals;
  final String day;
  final String Function(String) copy;

  @override
  State<_DailyGoalsDialog> createState() => _DailyGoalsDialogState();
}

class _DailyGoalsDialogState extends State<_DailyGoalsDialog> {
  final _form = GlobalKey<FormState>();
  int? _revenue;
  int? _margin;

  Widget _field({
    required String label,
    required int? value,
    required int minimum,
    required int maximum,
    required String error,
    required ValueChanged<int?> save,
  }) => TextFormField(
    keyboardType: const TextInputType.numberWithOptions(decimal: true),
    textInputAction: TextInputAction.next,
    initialValue: value == null ? null : _decimalAmount(value),
    decoration: InputDecoration(labelText: widget.copy(label)),
    validator: (text) {
      if (text == null || text.trim().isEmpty) return null;
      final parsed = _parseHundredths(text);
      return parsed == null || parsed < minimum || parsed > maximum
          ? widget.copy(error)
          : null;
    },
    onSaved: (text) => save(_parseHundredths(text)),
  );

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text(widget.copy('Edit daily goals')),
    content: Form(
      key: _form,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(widget.day),
          Text(widget.copy('Leave a goal blank to clear it.')),
          _field(
            label: 'Revenue goal in rupees',
            value: widget.goals.revenue,
            minimum: 1,
            maximum: 100000000000,
            error: 'Enter a positive rupee amount.',
            save: (value) => _revenue = value,
          ),
          _field(
            label: 'Gross margin goal (%)',
            value: widget.goals.margin,
            minimum: 0,
            maximum: 10000,
            error: 'Enter a percentage from 0 to 100.',
            save: (value) => _margin = value,
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(widget.copy('Cancel')),
      ),
      FilledButton(
        onPressed: () {
          if (!_form.currentState!.validate()) return;
          _form.currentState!.save();
          Navigator.pop(context, (revenue: _revenue, margin: _margin));
        },
        child: Text(widget.copy('Save')),
      ),
    ],
  );
}

const _businessDayMetrics = {
  'gross_sales_paise': 'Total sales before refunds',
  'counter_sales_paise': 'Counter sales before refunds',
  'online_sales_paise': 'Online orders before refunds',
  'gross_profit_paise': 'Gross profit after refunds',
  'recorded_expenses_paise': 'Recorded operating expenses',
  'estimated_operating_profit_paise': 'Estimated operating profit',
  'cash_collections_paise': 'Cash collected',
  'upi_collections_paise': 'UPI collected',
  'card_collections_paise': 'Card collected',
  'udhar_outstanding_paise': 'Customer Udhar outstanding',
  'suppliers_outstanding_paise': 'Supplier invoices outstanding',
  'payment_returns_paise': 'Recorded returns and refunds',
};

List<(String, String)> _dailyBusinessRows(
  _Row data,
  String Function(String) copy,
) => [
  for (final entry in _businessDayMetrics.entries)
    (
      copy(entry.value),
      data[entry.key] == null
          ? copy('Unavailable')
          : money(_integer(data[entry.key])),
    ),
  (copy('Net sales'), money(_integer(data['net_revenue_paise']))),
  (copy('Recorded refunds'), money(_integer(data['refunds_paise']))),
  (copy('Return and refund events'), '${_integer(data['return_count'])}'),
  (copy('Orders to review in Fulfilment'), '${_integer(data['open_orders'])}'),
  (
    copy('Low-stock products to review in Inventory'),
    '${_integer(data['low_stock_products'])}',
  ),
  (
    copy('Products with units expiring within seven days'),
    '${_integer(data['expiring_products'])}',
  ),
  (
    copy('Revenue goal'),
    data['revenue_goal_paise'] == null
        ? copy('Unavailable')
        : money(_integer(data['revenue_goal_paise'])),
  ),
  (
    copy('Gross margin goal'),
    data['margin_goal_bps'] == null
        ? copy('Unavailable')
        : '${_decimalAmount(_integer(data['margin_goal_bps']))}%',
  ),
];

class _BusinessDayDetails extends StatelessWidget {
  const _BusinessDayDetails({required this.data, required this.copy});
  final _Row data;
  final String Function(String) copy;

  @override
  Widget build(BuildContext context) => ExpansionTile(
    tilePadding: EdgeInsets.zero,
    expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
    title: Text(copy('Sales, collections and balances')),
    children: [
      for (final entry in _businessDayMetrics.entries)
        Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: Text(
            '${copy(entry.value)} · ${data[entry.key] == null ? copy('Unavailable') : money(_integer(data[entry.key]))}',
          ),
        ),
      Text(
        '${copy('Return and refund events')} · ${_integer(data['return_count'])}',
      ),
    ],
  );
}
