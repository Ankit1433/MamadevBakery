part of 'analytics_panel.dart';

final _ownerSummaryProvider = FutureProvider.autoDispose.family<_Row?, String>((
  ref,
  day,
) async {
  final client = ref.watch(connectedClientProvider);
  if (client == null) return null;
  try {
    return _row(
      await client.rpc('get_bakery_owner_day', params: {'p_day': day}),
    );
  } on PostgrestException catch (error) {
    if (_missingRpc(error)) return null;
    rethrow;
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
