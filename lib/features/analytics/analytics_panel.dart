import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/models.dart';
import '../../core/providers.dart';
import '../pos/offline_counter.dart' show newCounterDraftId;

part 'analytics_export.dart';
part 'analytics_copy.dart';
part 'owner_daily_summary.dart';
part 'business_editions_copy.dart';
part 'shop_payment_reminders.dart';

typedef _Row = Map<String, dynamic>;
typedef _Range = ({String from, String to, String period});

const _windows = [
  ('Today', 1),
  ('Last 7 days', 7),
  ('Last 30 days', 30),
  ('Last 365 days', 365),
];
const _periods = {
  'day': 'Daily',
  'week': 'Weekly',
  'month': 'Monthly',
  'year': 'Yearly',
};

_Row _row(Object? value) =>
    value is Map ? Map<String, dynamic>.from(value) : {};
List<_Row> _rows(Object? value) =>
    value is List ? value.map<_Row>(_row).toList() : [];
int _integer(Object? value) => (value as num?)?.toInt() ?? 0;
String _day(DateTime value) => value.toIso8601String().substring(0, 10);

DateTime _suratToday() {
  final local = DateTime.now().toUtc().add(
    const Duration(hours: 5, minutes: 30),
  );
  return DateTime.utc(local.year, local.month, local.day);
}

bool _missingRpc(PostgrestException error) =>
    error.code == 'PGRST202' || error.code == '42883';

final _analyticsProvider = FutureProvider.autoDispose.family<_Row?, _Range>((
  ref,
  range,
) async {
  final client = ref.watch(connectedClientProvider);
  if (client == null) return null;
  try {
    return _row(
      await client.rpc(
        'get_bakery_analytics',
        params: {
          'p_from': range.from,
          'p_to': range.to,
          'p_period': range.period,
        },
      ),
    );
  } on PostgrestException catch (error) {
    if (_missingRpc(error)) return null;
    rethrow;
  }
});

class AnalyticsPanel extends ConsumerStatefulWidget {
  const AnalyticsPanel({this.gujarati = false, this.languageCode, super.key});

  final bool gujarati;
  final String? languageCode;

  @override
  ConsumerState<AnalyticsPanel> createState() => _AnalyticsPanelState();
}

class _AnalyticsPanelState extends ConsumerState<AnalyticsPanel> {
  int _days = 30;
  String _period = 'week';
  bool _busy = false;

  _Range get _range {
    final today = _suratToday();
    return (
      from: _day(today.subtract(Duration(days: _days - 1))),
      to: _day(today),
      period: _period,
    );
  }

  String get _language =>
      widget.languageCode ??
      (widget.gujarati ? 'gu' : Localizations.localeOf(context).languageCode);

  String _copy(String english) => _translateAnalytics(_language, english);

  String _amount(Object? value) =>
      value == null ? _copy('Unavailable') : money(_integer(value));

  Future<void> _perform(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(_copy('The analytics action failed. Try again.')),
        ),
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _setEnabled(bool enabled) async {
    final client = ref.read(connectedClientProvider);
    if (client == null) return;
    await _perform(() async {
      await client.rpc(
        'set_bakery_analytics_enabled',
        params: {'p_enabled': enabled},
      );
      if (mounted) {
        ref.invalidate(_analyticsProvider(_range));
        ref.invalidate(_ownerSummaryProvider);
      }
    });
  }

  Future<void> _editTarget(_Row target) async {
    final client = ref.read(connectedClientProvider);
    final month = target['month'];
    if (_busy || client == null || month is! String) return;
    final next = await showDialog<int>(
      context: context,
      builder: (context) => _TargetDialog(
        month: month,
        targetPaise: _integer(target['goal']),
        copy: _copy,
      ),
    );
    if (!mounted || next == null) return;
    await _perform(() async {
      await client.rpc(
        'set_bakery_sales_target',
        params: {'p_month': month, 'p_target_paise': next == 0 ? null : next},
      );
      if (mounted) ref.invalidate(_analyticsProvider(_range));
    });
  }

  Future<void> _export(_Row report, {required bool pdf}) async {
    await _perform(() async {
      final bytes = pdf
          ? await _analyticsPdf(report, _copy)
          : _analyticsCsv(report);
      if (!mounted || ref.read(userProvider).valueOrNull?.isAdmin != true) {
        return;
      }
      final extension = pdf ? 'pdf' : 'csv';
      await FilePicker.platform.saveFile(
        dialogTitle: _copy(pdf ? 'Save PDF summary' : 'Export CSV'),
        fileName: 'bakery-analytics-${report['to']}.$extension',
        type: FileType.custom,
        allowedExtensions: [extension],
        bytes: bytes,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    // The connected RPC separately checks staff authorization on every call.
    if (ref.watch(userProvider).valueOrNull?.isAdmin != true) {
      return const SizedBox.shrink();
    }
    final range = _range;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          _copy('Business analytics'),
          style: Theme.of(context).textTheme.headlineSmall,
        ),
        const SizedBox(height: 12),
        ref
            .watch(_analyticsProvider(range))
            .when(
              skipLoadingOnRefresh: false,
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (error, stack) => _notice(
                'Could not load analytics.',
                action: 'Retry',
                onAction: () {
                  ref.invalidate(_analyticsProvider(range));
                },
              ),
              data: (report) {
                if (report == null) {
                  return _notice(
                    'Analytics needs a connected store with the analytics migration.',
                  );
                }
                if (report['enabled'] != true) {
                  return _notice(
                    'Business analytics is off.',
                    action: 'Enable analytics',
                    onAction: () => _setEnabled(true),
                  );
                }
                return _report(report);
              },
            ),
      ],
    );
  }

  Widget _notice(String message, {String? action, VoidCallback? onAction}) =>
      Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 12,
            children: [
              Text(_copy(message)),
              if (action != null)
                OutlinedButton(
                  onPressed: _busy ? null : onAction,
                  child: Text(_copy(action)),
                ),
            ],
          ),
        ),
      );

  Widget _report(_Row report) {
    final summary = _row(report['summary']);
    final target = _row(report['target']);
    final delivery = _row(report['delivery']);
    final trend = _rows(report['trend']).reversed.toList();
    final largestSale = trend.fold(1, (largest, period) {
      final sale = _integer(period['net_sales']).abs();
      return sale > largest ? sale : largest;
    });
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(_copy('Completed sales and recorded refunds in Surat time.')),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            for (final (label, days) in _windows)
              ChoiceChip(
                label: Text(_copy(label)),
                selected: _days == days,
                onSelected: _busy ? null : (_) => setState(() => _days = days),
              ),
            DropdownButton<String>(
              value: _period,
              items: [
                for (final entry in _periods.entries)
                  DropdownMenuItem(
                    value: entry.key,
                    child: Text(_copy(entry.value)),
                  ),
              ],
              onChanged: _busy
                  ? null
                  : (value) => setState(() {
                      if (value != null) _period = value;
                    }),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            OutlinedButton.icon(
              onPressed: _busy ? null : () => _export(report, pdf: false),
              icon: const Icon(Icons.download_outlined),
              label: Text(_copy('Export CSV')),
            ),
            OutlinedButton.icon(
              onPressed: _busy ? null : () => _export(report, pdf: true),
              icon: const Icon(Icons.picture_as_pdf_outlined),
              label: Text(_copy('Save PDF summary')),
            ),
            TextButton(
              onPressed: _busy ? null : () => _setEnabled(false),
              child: Text(_copy('Turn off analytics')),
            ),
          ],
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 12,
          runSpacing: 8,
          children: [
            _metric('Net sales', _amount(summary['net_sales'])),
            _metric('Prior period', _amount(summary['previous_net_sales'])),
            _metric(
              'Gross margin before refunds',
              _amount(summary['gross_margin']),
            ),
            _metric(
              'Estimated operating result',
              _amount(summary['operating_result']),
            ),
            _metric(
              'Recorded operating expenses',
              _amount(summary['operating_expenses']),
            ),
            _metric('Completed sales', '${_integer(summary['orders'])}'),
          ],
        ),
        if (summary['operating_result'] == null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              _copy(
                'The operating estimate needs an expense ledger and a recorded cost for each selected delivery.',
              ),
            ),
          ),
        const SizedBox(height: 12),
        OwnerDailySummaryCard(languageCode: _language),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Wrap(
              spacing: 12,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  '${_copy('Monthly sales target')} · ${target['month'] ?? ''}',
                ),
                Text(
                  '${_amount(target['achieved'])} / ${_amount(target['goal'])}',
                ),
                OutlinedButton(
                  onPressed: _busy ? null : () => _editTarget(target),
                  child: Text(_copy('Edit target')),
                ),
              ],
            ),
          ),
        ),
        _section(
          'Sales trends',
          trend,
          (item) => (
            '${item['period']}',
            '${_amount(item['net_sales'])} · ${_integer(item['orders'])} ${_copy('orders')}',
          ),
          expanded: true,
          bar: (item) => _integer(item['net_sales']) / largestSale,
        ),
        _section(
          'Product performance',
          _rows(report['products']),
          _productLine,
          detail: 'Product and category sales and margins are before refunds.',
        ),
        _section(
          'Category performance',
          _rows(report['categories']),
          _productLine,
          detail: 'Product and category sales and margins are before refunds.',
        ),
        _section(
          'Peak hours',
          _rows(report['peak_hours']),
          (item) => (
            '${'${item['hour']}'.padLeft(2, '0')}:00',
            '${item['orders']} ${_copy('orders')}',
          ),
        ),
        _section(
          'Weekday activity',
          _rows(report['weekdays']),
          (item) => (
            _copy(_weekdays[_integer(item['weekday']) - 1]),
            '${item['orders']} ${_copy('orders')}',
          ),
        ),
        _section(
          'Delivery contribution',
          [delivery],
          (item) => (
            _amount(item['contribution']),
            '${item['priced']} / ${item['delivered']} ${_copy('deliveries priced')}',
          ),
          detail:
              'Contribution uses recorded delivery costs and related refunds.',
        ),
        _section(
          'Inventory health',
          _rows(report['inventory']),
          _inventoryLine,
          detail:
              'Stock is current. Turnover and expiry losses cover the selected period.',
        ),
        _section(
          'Seven-day demand estimate',
          _rows(report['forecasts']),
          _forecastLine,
          detail: report['forecast_method'] == 'expiry_aware_28d'
              ? 'Uses 28 complete days. Suggested purchases exclude stock expiring within seven days. Check open supplier orders before purchasing.'
              : 'Uses 28 complete days. Estimates require 14 store selling days and 7 selling days for the product.',
        ),
        _section(
          'Customer segments · 90 days',
          _rows(report['segments']),
          (item) =>
              (_copy(_segments[item['segment']] ?? ''), '${item['customers']}'),
          detail:
              'Groups use recency, order count and amounts paid. The report shows counts only.',
        ),
        _section(
          'Frequently bought together',
          _rows(report['pairs']),
          (item) => (
            '${item['first']} + ${item['second']}',
            '${item['together']} ${_copy('orders')}',
          ),
          detail:
              'A pair must appear together in at least three completed paid orders.',
        ),
      ],
    );
  }

  Widget _metric(String label, String value) => ConstrainedBox(
    constraints: const BoxConstraints(minWidth: 132, maxWidth: 240),
    child: Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_copy(label)),
            Text(value, style: Theme.of(context).textTheme.titleMedium),
          ],
        ),
      ),
    ),
  );

  Widget _section(
    String name,
    List<_Row> rows,
    (String, String) Function(_Row) render, {
    String? detail,
    bool expanded = false,
    double Function(_Row)? bar,
  }) => Card(
    child: ExpansionTile(
      key: PageStorageKey(name),
      title: Text(_copy(name)),
      initiallyExpanded: expanded,
      childrenPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (detail != null) Text(_copy(detail)),
        if (rows.isEmpty) Text(_copy('No activity in this period.')),
        for (final row in rows.take(16))
          _reportRow(render(row), bar?.call(row)),
        if (rows.length > 16)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(_copy('The CSV contains more rows.')),
          ),
      ],
    ),
  );

  Widget _reportRow((String, String) line, double? bar) => Padding(
    padding: const EdgeInsets.only(top: 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(line.$1, style: Theme.of(context).textTheme.titleSmall),
        Text(line.$2),
        if (bar != null)
          ExcludeSemantics(
            child: LinearProgressIndicator(
              value: bar.abs(),
              color: bar < 0 ? Theme.of(context).colorScheme.error : null,
            ),
          ),
      ],
    ),
  );

  (String, String) _productLine(_Row item) => (
    '${item['name']}',
    '${item['units']} ${_copy('units')} · ${_amount(item['merchandise'])} · '
        '${_copy('margin')} ${_amount(item['margin'])}',
  );

  (String, String) _inventoryLine(_Row item) => (
    '${item['name']}',
    [
      '${item['available']} ${_copy('available')}',
      if (item['low'] == true) _copy('Low stock'),
      if (item['dead_stock'] == true) _copy('Dead stock'),
      if (_integer(item['at_risk_units']) > 0)
        '${item['at_risk_units']} ${_copy('expiring in seven days')}',
      if (_integer(item['expired']) > 0)
        '${item['expired']} ${_copy('expired')}',
      if (_integer(item['expiry_loss']) > 0)
        '${_copy('Estimated expiry loss')} ${_amount(item['estimated_expiry_loss_paise'])}',
      if (item['turnover'] != null) '${_copy('Turnover')} ${item['turnover']}×',
    ].join(' · '),
  );

  (String, String) _forecastLine(_Row item) => (
    '${item['name']}',
    item['expected_week'] == null
        ? _copy('Insufficient sales history')
        : '${_copy('Expected units')} ${item['expected_week']} · ${_copy('Suggested purchase')} ${item['suggested_purchase']}',
  );
}

class _TargetDialog extends StatefulWidget {
  const _TargetDialog({
    required this.month,
    required this.targetPaise,
    required this.copy,
  });

  final String month;
  final int targetPaise;
  final String Function(String) copy;

  @override
  State<_TargetDialog> createState() => _TargetDialogState();
}

class _TargetDialogState extends State<_TargetDialog> {
  final _form = GlobalKey<FormState>();
  int _amount = 0;

  @override
  Widget build(BuildContext context) {
    final copy = widget.copy;
    final saved = widget.targetPaise;
    return AlertDialog(
      title: Text(copy('Monthly sales target')),
      content: Form(
        key: _form,
        child: TextFormField(
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          initialValue: saved == 0
              ? ''
              : '${saved ~/ 100}.${'${saved % 100}'.padLeft(2, '0')}',
          decoration: InputDecoration(
            labelText: copy('Target in rupees'),
            helperText: widget.month,
          ),
          validator: (text) => (_parseHundredths(text) ?? 0) > 0
              ? null
              : copy('Enter a positive rupee amount.'),
          onSaved: (text) => _amount = _parseHundredths(text) ?? 0,
        ),
      ),
      actions: [
        if (saved > 0)
          TextButton(
            onPressed: () => Navigator.pop(context, 0),
            child: Text(copy('Clear target')),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(copy('Cancel')),
        ),
        FilledButton(
          onPressed: () {
            if (!_form.currentState!.validate()) return;
            _form.currentState!.save();
            Navigator.pop(context, _amount);
          },
          child: Text(copy('Save')),
        ),
      ],
    );
  }
}
