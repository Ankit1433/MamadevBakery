part of 'admin.dart';

class _ReceiptButton extends ConsumerStatefulWidget {
  const _ReceiptButton({
    required this.order,
    required this.copy,
    this.enabled = true,
  });

  final BakeryOrder order;
  final _Copy copy;
  final bool enabled;

  @override
  ConsumerState<_ReceiptButton> createState() => _ReceiptButtonState();
}

class _ReceiptButtonState extends ConsumerState<_ReceiptButton> {
  bool _working = false;

  Future<void> _save() async {
    if (_working) return;
    setState(() => _working = true);
    final order = widget.order;
    final name = ref.read(storeNameProvider);
    final address = ref.read(storeAddressProvider);
    await _perform(context, () async {
      final retail = order.fulfillment == Fulfillment.counter
          ? await ref.read(_counterSaleTender(order.id).future)
          : null;
      final bytes = await _receiptPdf(
        order,
        retail: retail,
        name: name,
        address: address,
        copy: widget.copy,
      );
      final actor = ref.read(userProvider).valueOrNull;
      if (!mounted ||
          actor?.can(
                order.fulfillment == Fulfillment.counter ? 'counter' : 'orders',
              ) !=
              true) {
        return;
      }
      final number = _orderNumber(order.id).substring(1);
      await FilePicker.platform.saveFile(
        dialogTitle: widget.copy('Save receipt PDF'),
        fileName: 'bakery-receipt-$number.pdf',
        type: FileType.custom,
        allowedExtensions: const ['pdf'],
        bytes: bytes,
      );
    });
    if (mounted) setState(() => _working = false);
  }

  @override
  Widget build(BuildContext context) => TextButton(
    onPressed: _working || !widget.enabled ? null : _save,
    child: Text(widget.copy('Save receipt PDF')),
  );
}

Future<Uint8List> _receiptPdf(
  BakeryOrder order, {
  required String name,
  required String address,
  required _Copy copy,
  Map<String, dynamic>? retail,
}) async {
  final document = pw.Document(title: '$name — ${_orderNumber(order.id)}');
  final theme = await _receiptTheme();
  final quote = order.quote;
  document.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.a5,
      theme: theme,
      margin: const pw.EdgeInsets.all(28),
      build: (context) => [
        pw.Text(
          name,
          style: pw.TextStyle(fontSize: 20, fontWeight: pw.FontWeight.bold),
        ),
        if (address.isNotEmpty) pw.Text(address),
        pw.SizedBox(height: 12),
        pw.Text('${copy('Order')} ${_orderNumber(order.id)}'),
        pw.Text(order.id, style: const pw.TextStyle(fontSize: 9)),
        pw.Text(_dateTimeLabel(order.createdAt)),
        pw.Text(
          '${_relationLabel(order.fulfillment, copy)} · ${copy(order.status.label)}',
        ),
        pw.SizedBox(height: 16),
        pw.TableHelper.fromTextArray(
          headers: [copy('Product'), copy('Quantity'), copy('Total')],
          data: [
            for (final line in order.lines)
              ..._counterReceiptLines(line, retail),
          ],
          headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold),
          cellAlignments: {
            1: pw.Alignment.centerRight,
            2: pw.Alignment.centerRight,
          },
        ),
        pw.SizedBox(height: 10),
        pw.Text('${copy('Subtotal')}  ${money(quote.subtotal)}'),
        if (quote.delivery != 0)
          pw.Text('${copy('Delivery')}  ${money(quote.delivery)}'),
        if (quote.discount != 0)
          pw.Text('${copy('Discount')}  ${money(-quote.discount)}'),
        pw.Text(
          '${copy('Total')}  ${money(quote.total)}',
          style: pw.TextStyle(fontWeight: pw.FontWeight.bold),
        ),
        pw.SizedBox(height: 6),
        pw.Text(
          '${_retailTenderLabel(copy, retail?['tender'] as String? ?? order.payment.label)} · ${_paymentLabel(order, copy)}',
        ),
        for (final detail in _counterTenderPrintLines(copy, retail))
          pw.Text(detail),
        if (retail?['tender'] != 'mixed')
          if (retail?['paid_without_cash'] case final int amount
              when amount > 0)
            pw.Text('${copy('Posted to account')} ${money(amount)}'),
      ],
    ),
  );
  return document.save();
}

List<List<String>> _counterReceiptLines(
  OrderLine line,
  Map<String, dynamic>? retail,
) {
  final options = _retailRows(
    retail?['units'],
  ).where((unit) => unit['product_id'] == line.productId);
  if (options.isEmpty) {
    return [
      [line.name, line.quantity.toString(), money(line.total)],
    ];
  }
  return [
    for (final unit in options)
      [
        if ((unit['label'] as String).isEmpty)
          line.name
        else
          '${line.name} · ${unit['label']}',
        (unit['quantity'] as int).toString(),
        money(
          (unit['quantity'] as int) *
              (unit['base_quantity'] as int) *
              line.unitPrice,
        ),
      ],
  ];
}

Future<pw.ThemeData> _receiptTheme() async {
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

bool get _canUseCameraScanner =>
    const bool.fromEnvironment('ENABLE_CAMERA_SCANNER') &&
    !kIsWeb &&
    (defaultTargetPlatform == TargetPlatform.android ||
        defaultTargetPlatform == TargetPlatform.iOS);

class _CameraBarcodeDialog extends StatefulWidget {
  const _CameraBarcodeDialog({required this.copy});
  final _Copy copy;

  @override
  State<_CameraBarcodeDialog> createState() => _CameraBarcodeDialogState();
}

class _CameraBarcodeDialogState extends State<_CameraBarcodeDialog> {
  bool _returned = false;

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.copy('Scan barcode')),
    content: SizedBox(
      width: 360,
      height: 280,
      child: MobileScanner(
        fit: BoxFit.cover,
        onDetect: (capture) {
          final code = capture.barcodes
              .map((code) => code.rawValue?.trim() ?? '')
              .where((value) => value.isNotEmpty)
              .firstOrNull;
          if (code != null && !_returned && mounted) {
            _returned = true;
            Navigator.pop(context, code);
          }
        },
        errorBuilder: (context, _) => Center(
          child: Text(
            widget.copy(
              'Camera unavailable. Type the barcode or use a keyboard scanner.',
            ),
          ),
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(widget.copy('Cancel')),
      ),
    ],
  );
}

class _CounterPdfMenu extends ConsumerWidget {
  const _CounterPdfMenu({required this.order, required this.copy});
  final BakeryOrder order;
  final _Copy copy;

  @override
  Widget build(BuildContext context, WidgetRef ref) =>
      PopupMenuButton<({PosPaper paper, bool print})>(
        tooltip: copy('Save thermal receipt'),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 12),
          child: Text(copy('Thermal receipt')),
        ),
        itemBuilder: (_) => [
          for (final paper in PosPaper.values)
            PopupMenuItem(
              value: (paper: paper, print: false),
              child: Text('${paper.millimeters} mm PDF'),
            ),
          if (supportsAndroidReceiptPrinting)
            for (final paper in PosPaper.values)
              PopupMenuItem(
                value: (paper: paper, print: true),
                child: Text('${copy('Print')} ${paper.millimeters} mm'),
              ),
        ],
        onSelected: (option) => _perform(context, () async {
          final paper = option.paper;
          final retail = await ref.read(_counterSaleTender(order.id).future);
          final bytes = await posThermalReceipt(
            order,
            ref.read(storeNameProvider),
            paper,
            paymentDescription: retail == null
                ? null
                : _retailTenderLabel(copy, retail['tender'] as String),
            accountAmount: retail?['tender'] == 'mixed'
                ? 0
                : retail?['paid_without_cash'] as int? ?? 0,
            paymentDetails: _counterTenderPrintLines(copy, retail),
          );
          if (!context.mounted ||
              ref.read(userProvider).valueOrNull?.can('counter') != true) {
            return;
          }
          if (option.print) {
            final started = await printAndroidReceipt(
              bytes,
              title: 'Receipt ${_orderNumber(order.id)}',
              widthMm: paper.millimeters,
            );
            if (!started) {
              throw const BakeryException(
                'Android printing is unavailable on this device.',
              );
            }
          } else {
            await _savePosPdf(
              'receipt-${order.id}-${paper.millimeters}.pdf',
              bytes,
            );
          }
        }),
      );
}

final _creditNote = FutureProvider.autoDispose
    .family<Map<String, dynamic>?, String>((ref, id) async {
      final client = ref.watch(connectedClientProvider);
      if (client == null) return null;
      final data = await client.rpc(
        'get_counter_credit_note',
        params: {'p_order_id': id},
      );
      return data == null ? null : Map<String, dynamic>.from(data as Map);
    });

class _CounterCreditNoteButton extends ConsumerWidget {
  const _CounterCreditNoteButton({required this.id, required this.copy});
  final String id;
  final _Copy copy;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final note = ref.watch(_creditNote(id)).valueOrNull;
    if (note == null) return const SizedBox.shrink();
    return TextButton(
      onPressed: () => _perform(context, () async {
        final bytes = await posCreditNote(
          note,
          ref.read(storeNameProvider),
          PosPaper.wide,
        );
        if (!context.mounted ||
            ref.read(userProvider).valueOrNull?.can('returns') != true) {
          return;
        }
        await _savePosPdf('credit-note-${note['id']}.pdf', bytes);
      }),
      child: Text(copy('Save credit note PDF')),
    );
  }
}

class _CounterReturnDialog extends StatefulWidget {
  const _CounterReturnDialog({required this.order, required this.copy});
  final BakeryOrder order;
  final _Copy copy;

  @override
  State<_CounterReturnDialog> createState() => _CounterReturnDialogState();
}

class _CounterReturnDialogState extends State<_CounterReturnDialog> {
  final _form = GlobalKey<FormState>();
  final _reason = TextEditingController();

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text(widget.copy('Record counter return')),
    content: Form(
      key: _form,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${money(widget.order.quote.total)} · ${widget.copy(widget.order.payment.label)}',
          ),
          const SizedBox(height: 8),
          Text(
            widget.copy(
              'Record the return after refunding the full amount. Stock is unchanged.',
            ),
          ),
          const SizedBox(height: 12),
          TextFormField(
            controller: _reason,
            maxLength: 200,
            maxLines: 2,
            decoration: InputDecoration(
              labelText: widget.copy('Return reason'),
            ),
            validator: (text) => text == null || text.trim().isEmpty
                ? widget.copy('Enter a reason.')
                : null,
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(widget.copy('Back')),
      ),
      FilledButton(
        onPressed: () {
          if (_form.currentState?.validate() ?? false) {
            Navigator.pop(context, _reason.text.trim());
          }
        },
        child: Text(widget.copy('Record refund')),
      ),
    ],
  );
}
