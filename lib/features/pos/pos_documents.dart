import 'package:flutter/services.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../core/models.dart';
import 'offline_counter.dart';

enum PosPaper {
  narrow(58),
  wide(80);

  const PosPaper(this.millimeters);
  final int millimeters;

  PdfPageFormat get format => PdfPageFormat(
    millimeters * PdfPageFormat.mm,
    double.infinity,
    marginAll: 4 * PdfPageFormat.mm,
  );
}

bool printablePosBarcode(String value) =>
    RegExp(r'^[\x20-\x7e]{1,48}$').hasMatch(value.trim());

Future<pw.ThemeData> _theme() async {
  return pw.ThemeData.withFont(
    base: pw.Font.ttf(await rootBundle.load('assets/fonts/Roboto-Regular.ttf')),
    bold: pw.Font.ttf(await rootBundle.load('assets/fonts/Roboto-Bold.ttf')),
    fontFallback: [
      pw.Font.ttf(
        await rootBundle.load('assets/fonts/NotoSansGujarati-Regular.ttf'),
      ),
      pw.Font.ttf(
        await rootBundle.load('assets/fonts/NotoSansDevanagari-Regular.ttf'),
      ),
    ],
  );
}

Future<Uint8List> posBarcodeLabel(CounterItem product, PosPaper paper) async {
  if (!printablePosBarcode(product.barcode)) {
    throw const FormatException(
      'Enter a printable barcode of up to 48 characters.',
    );
  }

  final barcode = product.barcode.trim();
  final document = pw.Document();
  document.addPage(
    pw.Page(
      pageFormat: paper.format,
      theme: await _theme(),
      build: (_) => pw.Column(
        mainAxisSize: pw.MainAxisSize.min,
        crossAxisAlignment: pw.CrossAxisAlignment.stretch,
        children: [
          pw.Text(product.name, maxLines: 3),
          pw.SizedBox(height: 4),
          pw.BarcodeWidget(
            data: barcode,
            barcode: pw.Barcode.code128(),
            width: paper.format.availableWidth,
            height: 56,
            textStyle: const pw.TextStyle(fontSize: 8),
          ),
        ],
      ),
    ),
  );
  return document.save();
}

Future<Uint8List> posThermalReceipt(
  BakeryOrder order,
  String store,
  PosPaper paper, {
  String? paymentDescription,
  int accountAmount = 0,
  List<String> paymentDetails = const [],
}) => _receipt(
  store: store,
  title: 'Cash register receipt',
  reference: order.id,
  lines: [
    for (final line in order.lines)
      ('${line.quantity} × ${line.name}', line.total),
    if (order.quote.delivery > 0) ('Delivery', order.quote.delivery),
    if (order.quote.discount > 0) ('Discount', -order.quote.discount),
  ],
  total: order.quote.total,
  annotations: [
    order.createdAt.toLocal().toString(),
    paymentDescription ?? order.payment.label,
    ...paymentDetails,
    if (accountAmount > 0) 'Posted to account: ${money(accountAmount)}',
    if (order.status == OrderStatus.refunded) 'Refund recorded',
  ],
  paper: paper,
);

Future<Uint8List> posProvisionalReceipt(
  CounterDraft draft,
  String store,
  PosPaper paper,
) => _receipt(
  store: store,
  title: 'Provisional counter draft',
  reference: draft.id,
  lines: [
    for (final line in draft.lines)
      ('${line.quantity} × ${line.item.name}', line.item.price * line.quantity),
  ],
  total: draft.total,
  annotations: [
    draft.date.toLocal().toString(),
    'Estimated total. Check stock and price online before collecting payment.',
  ],
  paper: paper,
);

Future<Uint8List> posCreditNote(
  Map<String, dynamic> note,
  String store,
  PosPaper paper,
) {
  final lines = note['lines'] as List?;
  return _receipt(
    store: store,
    title: 'Counter credit note',
    reference: note['id'] as String,
    lines: [
      if (lines == null)
        ('Refund for sale ${note['order_id']}', note['amount'] as int)
      else
        for (final line in lines.cast<Map>())
          ('${line['quantity']} × ${line['name']}', line['amount'] as int),
    ],
    total: note['amount'] as int,
    annotations: [
      DateTime.parse(note['created_at'] as String).toLocal().toString(),
      if (lines != null) 'Original sale: ${note['order_id']}',
      if (note['settlement'] == 'udhar') 'Account settlement: Udhar',
      if (note['settlement'] == 'store_credit')
        'Account settlement: store credit',
      if (note['refund_tenders'] case final List rows)
        for (final row in rows.cast<Map>())
          '${row['method']}: ${money(row['amount'] as int)}',
      if (note['exchange_order_id'] case final String replacement)
        'Replacement sale: $replacement',
      if (note['cash_difference'] case final int difference)
        '${difference < 0 ? 'Cash refunded' : 'Cash collected'}: ${money(difference.abs())}',
      note['reason'] as String,
      'Internal refund record',
    ],
    paper: paper,
  );
}

Future<Uint8List> _receipt({
  required String store,
  required String title,
  required String reference,
  required List<(String, int)> lines,
  required int total,
  required List<String> annotations,
  required PosPaper paper,
}) async {
  final document = pw.Document(title: '$store $title');
  document.addPage(
    pw.Page(
      pageFormat: paper.format,
      theme: await _theme(),
      build: (_) => pw.Column(
        mainAxisSize: pw.MainAxisSize.min,
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Text(store, style: pw.TextStyle(fontWeight: pw.FontWeight.bold)),
          pw.Text(title),
          pw.Text(reference, style: const pw.TextStyle(fontSize: 8)),
          pw.Divider(),
          for (final (label, value) in lines)
            pw.Padding(
              padding: const pw.EdgeInsets.symmetric(vertical: 2),
              child: pw.Row(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.Expanded(
                    child: pw.Text(
                      label,
                      style: const pw.TextStyle(fontSize: 9),
                    ),
                  ),
                  pw.SizedBox(width: 4),
                  pw.Text(money(value), style: const pw.TextStyle(fontSize: 9)),
                ],
              ),
            ),
          pw.Divider(),
          pw.Text(
            'Total  ${money(total)}',
            style: pw.TextStyle(fontWeight: pw.FontWeight.bold),
          ),
          for (final annotation in annotations)
            pw.Text(annotation, style: const pw.TextStyle(fontSize: 8)),
        ],
      ),
    ),
  );
  return document.save();
}
