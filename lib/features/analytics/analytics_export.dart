part of 'analytics_panel.dart';

const _summaryLabels = {
  'merchandise': 'Merchandise after discounts',
  'delivery': 'Delivery fees',
  'refunds': 'Recorded refunds',
  'net_sales': 'Net sales',
  'previous_net_sales': 'Prior period',
  'gross_margin': 'Gross margin before refunds',
  'operating_expenses': 'Recorded operating expenses',
  'operating_result': 'Estimated operating result',
};

Uint8List _analyticsCsv(_Row report) {
  final rows = <List<Object?>>[
    ['section', 'row', 'metric', 'value'],
    ['range', 1, 'from', report['from']],
    ['range', 1, 'to', report['to']],
    ['range', 1, 'prior_from', report['previous_from']],
    ['range', 1, 'prior_to', report['previous_to']],
    [
      'forecast_method',
      1,
      'basis',
      report['forecast_method'] == 'expiry_aware_28d'
          ? '28 complete days; 7 product selling days; 14 store selling days; suggested purchases exclude batches expiring within seven days'
          : '28 complete days; 7 product selling days; 14 store selling days',
    ],
  ];
  for (final section in [
    'summary',
    'target',
    'delivery',
    'trend',
    'products',
    'categories',
    'peak_hours',
    'weekdays',
    'inventory',
    'forecasts',
    'segments',
    'pairs',
  ]) {
    final data = report[section];
    final records = data is List ? _rows(data) : [_row(data)];
    for (var index = 0; index < records.length; index++) {
      for (final field in records[index].entries) {
        rows.add([section, index + 1, field.key, field.value]);
      }
    }
  }
  final encoded = rows.map((line) => line.map(_csvCell).join(',')).join('\r\n');
  return Uint8List.fromList(utf8.encode('$encoded\r\n'));
}

String _csvCell(Object? value) {
  final raw = value?.toString() ?? '';
  final protect =
      value is String &&
      (RegExp(r'^\s*[=+\-@]').hasMatch(raw) ||
          raw.startsWith('\n') ||
          raw.startsWith('\r') ||
          raw.startsWith('\t'));
  final safe = protect ? "'$raw" : raw;
  return '"${safe.replaceAll('"', '""')}"';
}

Future<pw.ThemeData> _analyticsPdfTheme() async {
  final regular = await rootBundle.load('assets/fonts/Roboto-Regular.ttf');
  final bold = await rootBundle.load('assets/fonts/Roboto-Bold.ttf');
  final gujarati = await rootBundle.load(
    'assets/fonts/NotoSansGujarati-Regular.ttf',
  );
  final hindi = await rootBundle.load(
    'assets/fonts/NotoSansDevanagari-Regular.ttf',
  );
  return pw.ThemeData.withFont(
    base: pw.Font.ttf(regular),
    bold: pw.Font.ttf(bold),
    fontFallback: [pw.Font.ttf(gujarati), pw.Font.ttf(hindi)],
  );
}

Future<Uint8List> _analyticsPdf(
  _Row report,
  String Function(String) copy,
) async {
  final theme = await _analyticsPdfTheme();
  final document = pw.Document(title: copy('Business analytics'));
  final summary = _row(report['summary']);
  String formatMoney(Object? value) =>
      value == null ? copy('Unavailable') : money(_integer(value));
  document.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      theme: theme,
      maxPages: 24,
      build: (context) => [
        pw.Text(
          copy('Business analytics'),
          style: pw.TextStyle(fontSize: 22, fontWeight: pw.FontWeight.bold),
        ),
        pw.SizedBox(height: 8),
        pw.Text('${report['from']} – ${report['to']}'),
        pw.Text(copy('Completed sales and recorded refunds in Surat time.')),
        pw.Text(copy('Internal management report')),
        pw.SizedBox(height: 12),
        pw.TableHelper.fromTextArray(
          data: [
            for (final item in _summaryLabels.entries)
              [copy(item.value), formatMoney(summary[item.key])],
          ],
        ),
        pw.SizedBox(height: 14),
        pw.Text(
          copy('Sales trends'),
          style: pw.TextStyle(fontWeight: pw.FontWeight.bold),
        ),
        pw.SizedBox(height: 8),
        pw.TableHelper.fromTextArray(
          headers: [copy('Period'), copy('Net sales'), copy('Completed sales')],
          data: [
            for (final period in _rows(report['trend']))
              [
                period['period'],
                formatMoney(period['net_sales']),
                period['orders'],
              ],
          ],
        ),
      ],
    ),
  );
  return document.save();
}

Future<Uint8List> _dailyBusinessPdf(
  String day,
  Iterable<(String, String)> rows,
  String Function(String) copy,
) async {
  final theme = await _analyticsPdfTheme();
  final title = copy('Daily shop summary');
  final document = pw.Document(title: title);
  document.addPage(
    pw.MultiPage(
      theme: theme,
      build: (context) => [
        pw.Text(
          title,
          style: pw.TextStyle(fontSize: 22, fontWeight: pw.FontWeight.bold),
        ),
        pw.Text('$day · ${copy('Surat time')}'),
        pw.SizedBox(height: 12),
        pw.TableHelper.fromTextArray(
          data: [
            for (final (label, value) in rows) [label, value],
          ],
        ),
        pw.SizedBox(height: 8),
        pw.Text(copy('Internal management report')),
      ],
    ),
  );
  return document.save();
}

Future<bool> _openWhatsAppDraft(String text) => launchUrl(
  Uri.https('wa.me', '/', {'text': text}),
  mode: LaunchMode.externalApplication,
);
