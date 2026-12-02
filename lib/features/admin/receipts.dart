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
      final bytes = await _receiptPdf(
        order,
        name: name,
        address: address,
        copy: widget.copy,
      );
      if (!mounted || ref.read(userProvider).valueOrNull?.isAdmin != true) {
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
}) async {
  final files = await Future.wait([
    rootBundle.load('assets/fonts/Roboto-Regular.ttf'),
    rootBundle.load('assets/fonts/Roboto-Bold.ttf'),
    rootBundle.load('assets/fonts/NotoSansGujarati-Regular.ttf'),
    rootBundle.load('assets/fonts/NotoSansDevanagari-Regular.ttf'),
  ]);
  final document = pw.Document(title: '$name — ${_orderNumber(order.id)}');
  final fallback = [pw.Font.ttf(files[2]), pw.Font.ttf(files[3])];
  final theme = pw.ThemeData.withFont(
    base: pw.Font.ttf(files[0]),
    bold: pw.Font.ttf(files[1]),
    fontFallback: fallback,
  );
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
              [line.name, line.quantity.toString(), money(line.total)],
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
        pw.Text('${copy(order.payment.label)} · ${_paymentLabel(order, copy)}'),
      ],
    ),
  );
  return document.save();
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
