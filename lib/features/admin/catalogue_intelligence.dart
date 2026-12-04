part of 'admin.dart';

typedef _CatalogueCodes = ({
  String sku,
  List<String> barcodes,
  String location,
});

final _inventoryCodesProvider =
    FutureProvider.autoDispose<Map<String, _CatalogueCodes>?>((ref) async {
      final client = ref.watch(connectedClientProvider);
      if (client == null) return null;
      try {
        final rows = _opsRows(await client.rpc('list_counter_catalogue_codes'));
        return {
          for (final row in rows)
            row['product_id'] as String: (
              sku: row['sku'] as String,
              barcodes: (row['barcodes'] as List).whereType<String>().toList(),
              location: [row['storage_location'], row['rack'], row['shelf']]
                  .whereType<String>()
                  .where((value) => value.isNotEmpty)
                  .join(' · '),
            ),
        };
      } on PostgrestException catch (error) {
        if (_inventoryRpcMissing(error)) return null;
        rethrow;
      }
    });

final _inventoryDetailsProvider = FutureProvider.autoDispose
    .family<_OpsRow?, String?>((ref, productId) async {
      final client = ref.watch(connectedClientProvider);
      if (client == null) return null;
      try {
        return _opsRow(
          await client.rpc(
            'get_product_inventory_details',
            params: {'p_product_id': productId},
          ),
        );
      } on PostgrestException catch (error) {
        if (_inventoryRpcMissing(error)) return null;
        rethrow;
      }
    });

bool _inventoryRpcMissing(PostgrestException error) =>
    error.code == 'PGRST202' || error.code == '42883';

Future<bool?> _showInventoryProductEditor(
  BuildContext context,
  WidgetRef ref,
  _Copy copy,
  List<Category> categories, {
  Product? product,
  String initialBarcode = '',
}) async {
  if (categories.isEmpty) return false;
  final saved = await _showAdminDialog<bool>(
    context: context,
    builder: (_) => Consumer(
      builder: (dialog, editRef, _) {
        final details = _inventoryDetailsProvider(product?.id);
        final repository = editRef.watch(repositoryProvider);
        return editRef
            .watch(details)
            .when(
              loading: () => const AlertDialog(
                content: Center(
                  heightFactor: 2,
                  child: CircularProgressIndicator(),
                ),
              ),
              error: (error, _) => AlertDialog(
                content: _Retry(
                  error: error,
                  retry: () => editRef.invalidate(details),
                  copy: copy,
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.of(dialog).pop(),
                    child: Text(copy('Close')),
                  ),
                ],
              ),
              data: (inventory) {
                final snapshot = inventory?['product'];
                return _ProductEditor(
                  copy: copy,
                  categories: categories,
                  product: snapshot is Map
                      ? readProduct(_opsRow(snapshot))
                      : product,
                  initialBarcode: initialBarcode,
                  inventory: inventory,
                  onUpload: repository.uploadImage,
                  onSave: (item, values, acceptedWarning) async {
                    final client = editRef.read(connectedClientProvider);
                    if (client == null || inventory == null) {
                      await repository.saveProduct(item);
                      return;
                    }
                    try {
                      await client.rpc(
                        'save_inventory_product',
                        params: {
                          'p_product': writeProduct(item),
                          'p_details': values,
                          'p_accept_margin_warning': acceptedWarning,
                        },
                      );
                    } on PostgrestException catch (error) {
                      throw BakeryException(
                        _inventoryCopy(copy, error.message),
                      );
                    }
                  },
                );
              },
            );
      },
    ),
  );
  if (context.mounted && saved == true) {
    _refreshProducts(ref);
    ref.invalidate(_inventoryCodesProvider);
    ref.invalidate(_inventoryDetailsProvider(product?.id));
  }
  return saved;
}

class _InventoryBarcodeEntry extends StatefulWidget {
  const _InventoryBarcodeEntry({required this.copy});

  final _Copy copy;

  @override
  State<_InventoryBarcodeEntry> createState() => _InventoryBarcodeEntryState();
}

class _InventoryBarcodeEntryState extends State<_InventoryBarcodeEntry> {
  final _code = TextEditingController();
  final _form = GlobalKey<FormState>();

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  void _open() {
    if (_form.currentState!.validate()) {
      Navigator.of(context).pop(_code.text.trim());
    }
  }

  @override
  Widget build(BuildContext context) {
    final copy = widget.copy;
    return AlertDialog(
      title: Text(_inventoryCopy(copy, 'Scan product')),
      content: SizedBox(
        width: 360,
        child: Form(
          key: _form,
          child: TextFormField(
            controller: _code,
            autofocus: true,
            maxLength: 80,
            onFieldSubmitted: (_) => _open(),
            decoration: InputDecoration(labelText: copy('Barcode')),
            validator: (value) =>
                (value?.trim().isEmpty ?? true) ? copy('Required') : null,
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(copy('Cancel')),
        ),
        if (_canUseCameraScanner)
          OutlinedButton.icon(
            onPressed: () async {
              final code = await _showAdminDialog<String>(
                context: context,
                builder: (_) => _CameraBarcodeDialog(copy: copy),
              );
              if (context.mounted && code != null) {
                Navigator.of(context).pop(code);
              }
            },
            icon: const Icon(Icons.qr_code_scanner),
            label: Text(copy('Scan barcode')),
          ),
        FilledButton(
          onPressed: _open,
          child: Text(_inventoryCopy(copy, 'Open product')),
        ),
      ],
    );
  }
}

class _InventoryBulkBarcodes extends StatefulWidget {
  const _InventoryBulkBarcodes({required this.copy, required this.save});

  final _Copy copy;
  final Future<void> Function(List<_OpsRow>) save;

  @override
  State<_InventoryBulkBarcodes> createState() => _InventoryBulkBarcodesState();
}

class _InventoryBulkBarcodesState extends State<_InventoryBulkBarcodes> {
  final _data = TextEditingController();

  @override
  void dispose() {
    _data.dispose();
    super.dispose();
  }

  List<_OpsRow> _readRows() {
    final copy = widget.copy;
    if (_data.text.length > 25000) {
      throw BakeryException(
        _inventoryCopy(copy, 'Use 1 to 200 SKU and barcode pairs.'),
      );
    }
    final rows = _readImportCsv(_data.text);
    if (rows.length < 2 ||
        rows.length > 201 ||
        rows.first.join(',') != 'sku,barcode') {
      throw BakeryException(
        _inventoryCopy(copy, 'Use 1 to 200 SKU and barcode pairs.'),
      );
    }
    final assigned = <String>{};
    final result = <_OpsRow>[];
    final pattern = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,79}$');
    for (final row in rows.skip(1)) {
      if (row.length != 2) {
        throw BakeryException(
          _inventoryCopy(copy, 'Enter each valid barcode once.'),
        );
      }
      final sku = row.first.trim().toUpperCase();
      final barcode = row.last.trim();
      if (!RegExp(r'^MB-[0-9]+$').hasMatch(sku) ||
          !pattern.hasMatch(barcode) ||
          !assigned.add(barcode)) {
        throw BakeryException(
          _inventoryCopy(copy, 'Enter each valid barcode once.'),
        );
      }
      result.add({'sku': sku, 'barcode': barcode});
    }
    return result;
  }

  Future<void> _save() async {
    try {
      await widget.save(_readRows());
    } on PostgrestException catch (error) {
      throw BakeryException(_inventoryCopy(widget.copy, error.message));
    }
  }

  @override
  Widget build(BuildContext context) {
    final copy = widget.copy;
    return _AdminForm(
      copy: copy,
      title: _inventoryCopy(copy, 'Assign barcodes'),
      onSave: _save,
      fields: [
        Text(
          _inventoryCopy(
            copy,
            'Paste SKU and barcode pairs to add alternate barcodes.',
          ),
        ),
        const SelectableText('sku,barcode\nMB-1,00123456789'),
        OutlinedButton.icon(
          onPressed: () => _perform(context, () async {
            final selection = await FilePicker.platform.pickFiles(
              type: FileType.custom,
              allowedExtensions: const ['csv'],
              withData: false,
              withReadStream: true,
            );
            if (selection == null || !mounted) return;
            final bytes = await _readBoundedImport(
              selection.files.single,
              25000,
            );
            if (!mounted) return;
            if (bytes == null) {
              throw BakeryException(
                _inventoryCopy(copy, 'Use 1 to 200 SKU and barcode pairs.'),
              );
            }
            _data.text = utf8.decode(bytes);
          }),
          icon: const Icon(Icons.upload_file_outlined),
          label: Text(copy('Choose CSV')),
        ),
        TextFormField(
          controller: _data,
          minLines: 5,
          maxLines: 9,
          decoration: const InputDecoration(labelText: 'CSV'),
        ),
      ],
    );
  }
}

class _InventoryProductHistoryActions extends StatelessWidget {
  const _InventoryProductHistoryActions({
    required this.copy,
    required this.product,
    required this.details,
  });

  final _Copy copy;
  final Product product;
  final _OpsRow details;

  @override
  Widget build(BuildContext context) {
    final codes = <String>{
      product.barcode,
      ...((details['additional_barcodes'] as List?)?.whereType<String>() ??
          const []),
    }.where(printablePosBarcode);
    return Wrap(
      spacing: 10,
      runSpacing: 8,
      children: [
        OutlinedButton.icon(
          onPressed: () => _showAdminDialog<void>(
            context: context,
            builder: (_) =>
                _InventoryPriceHistory(copy: copy, details: details),
          ),
          icon: const Icon(Icons.history),
          label: Text(_inventoryCopy(copy, 'Price and cost history')),
        ),
        if (codes.isNotEmpty)
          PopupMenuButton<String>(
            tooltip: _inventoryCopy(copy, 'Save barcode label'),
            onSelected: (code) => _perform(context, () async {
              final label = await posBarcodeLabel(
                CounterItem(product.id, product.name, product.price, code),
                PosPaper.wide,
              );
              await FilePicker.platform.saveFile(
                dialogTitle: _inventoryCopy(copy, 'Save barcode label'),
                fileName: 'barcode-${details['sku']}.pdf',
                type: FileType.custom,
                allowedExtensions: const ['pdf'],
                bytes: label,
              );
            }),
            itemBuilder: (_) => [
              for (final code in codes)
                PopupMenuItem(value: code, child: Text(code)),
            ],
            child: Padding(
              padding: const EdgeInsets.all(10),
              child: Text(_inventoryCopy(copy, 'Save barcode label')),
            ),
          ),
      ],
    );
  }
}

class _InventoryPriceHistory extends StatelessWidget {
  const _InventoryPriceHistory({required this.copy, required this.details});

  final _Copy copy;
  final _OpsRow details;

  String _actor(_OpsRow row) =>
      (row['actor_name'] ?? row['actor_id'] ?? '').toString();

  String _effectiveAt(_OpsRow row) {
    final timestamp = DateTime.tryParse(row['effective_at'] as String? ?? '');
    if (timestamp == null) return '';
    return _dateTimeLabel(timestamp);
  }

  @override
  Widget build(BuildContext context) {
    final history = _opsRows(details['price_history']);
    final purchases = _opsRows(details['purchase_costs']);
    return AlertDialog(
      title: Text(_inventoryCopy(copy, 'Price and cost history')),
      scrollable: true,
      content: SizedBox(
        width: 470,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final change in history)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  '${copy('Selling price (₹)')} ${money(_opsInt(change, 'price'))}',
                ),
                subtitle: Text(
                  [
                    '${copy('MRP (₹)')} ${money(_opsInt(change, 'mrp'))}',
                    '${copy('Purchase cost (₹)')} ${money(_opsInt(change, 'unit_cost'))}',
                    if (change['margin_bps'] case final num margin)
                      '${_inventoryCopy(copy, 'Gross margin')} ${margin < 0 ? '-' : ''}${_amountText(margin.toInt().abs())}%',
                    _effectiveAt(change),
                    if (change['origin'] == 'baseline')
                      _inventoryCopy(copy, 'Opening record'),
                    if (_actor(change).isNotEmpty) _actor(change),
                  ].where((text) => text.isNotEmpty).join(' · '),
                ),
              ),
            const Divider(),
            _PanelTitle(_inventoryCopy(copy, 'Received purchase costs')),
            if (purchases.isEmpty)
              Text(_inventoryCopy(copy, 'No purchase costs recorded yet.')),
            for (final row in purchases)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  '${money(_opsInt(row, 'unit_cost'))} · ${_opsInt(row, 'quantity')} ${copy('Units')}',
                ),
                subtitle: Text(
                  [
                    row['purchased_on'].toString(),
                    if (_actor(row).isNotEmpty) _actor(row),
                  ].join(' · '),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(copy('Close')),
        ),
      ],
    );
  }
}

final _inventoryReorderProvider = FutureProvider.autoDispose<List<_OpsRow>>((
  ref,
) async {
  final client = ref.watch(connectedClientProvider);
  if (client == null) return [];
  return _opsRows(await client.rpc('get_inventory_reorder_list'));
});

class _InventoryReorderDialog extends ConsumerWidget {
  const _InventoryReorderDialog({required this.copy});

  final _Copy copy;

  @override
  Widget build(BuildContext context, WidgetRef ref) => AlertDialog(
    title: Text(_inventoryCopy(copy, 'Reorder and expiry')),
    content: SizedBox(
      width: 430,
      height: math.min(MediaQuery.sizeOf(context).height * .55, 430),
      child: _Read(
        value: ref.watch(_inventoryReorderProvider),
        retry: () => ref.invalidate(_inventoryReorderProvider),
        copy: copy,
        builder: (rows) => rows.isEmpty
            ? _Empty(
                _inventoryCopy(copy, 'No low or expiring stock to review.'),
              )
            : ListView.builder(
                shrinkWrap: true,
                itemCount: rows.length,
                itemBuilder: (_, index) {
                  final row = rows[index];
                  return ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text('${row['product']} · ${row['sku']}'),
                    subtitle: Text(
                      '${copy('Available')} ${row['available']} · '
                      '${_inventoryCopy(copy, 'Expiring soon')} ${row['expiring']} · '
                      '${_inventoryCopy(copy, 'Suggested reorder')} ${row['suggested_units']}',
                    ),
                  );
                },
              ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: Text(copy('Close')),
      ),
    ],
  );
}

String _inventoryCopy(_Copy copy, String label) {
  final translation = _inventoryCopyLabels[label];
  if (translation == null) return copy(label);
  if (copy.hindi) return translation.$2;
  return copy.gujarati ? translation.$1 : label;
}

const _inventoryCopyLabels = <String, (String, String)>{
  'Reorder and expiry': ('ફરી ખરીદી અને સમાપ્તિ', 'दोबारा खरीद और समाप्ति'),
  'No low or expiring stock to review.': (
    'તપાસવા માટે ઓછો કે સમાપ્તિ નજીકનો માલ નથી.',
    'समीक्षा के लिए कम या जल्द समाप्त होने वाला स्टॉक नहीं है।',
  ),
  'Expiring soon': ('સમાપ્તિ નજીક', 'जल्द समाप्त होगा'),
  'Suggested reorder': ('સૂચવેલ ખરીદી', 'सुझाई गई दोबारा खरीद'),
  'Scan product': ('ઉત્પાદન સ્કૅન કરો', 'उत्पाद स्कैन करें'),
  'Assign barcodes': ('બારકોડ ઉમેરો', 'बारकोड जोड़ें'),
  'Open product': ('ઉત્પાદન ખોલો', 'उत्पाद खोलें'),
  'Shelf': ('છાજલી', 'शेल्फ़'),
  'Rack': ('રૅક', 'रैक'),
  'Storage location': ('સંગ્રહ સ્થાન', 'भंडारण स्थान'),
  'Margin target (%)': ('નફાનું લક્ષ્ય (%)', 'मार्जिन लक्ष्य (%)'),
  'Enter a percentage from 0 to 100.': (
    '૦ થી ૧૦૦ સુધીની ટકાવારી લખો.',
    '0 से 100 तक का प्रतिशत दर्ज करें।',
  ),
  'The price is below cost or below the margin target.': (
    'ભાવ ખર્ચ કરતાં ઓછો છે અથવા નફાનું લક્ષ્ય પૂરું થતું નથી.',
    'कीमत लागत से कम है या मार्जिन लक्ष्य पूरा नहीं होता।',
  ),
  'I reviewed this price.': (
    'મેં આ ભાવ તપાસ્યો છે.',
    'मैंने यह कीमत जाँच ली है।',
  ),
  'Review this price before saving.': (
    'સાચવતા પહેલાં ભાવ તપાસો.',
    'सहेजने से पहले कीमत जाँचें।',
  ),
  'Additional barcodes': ('વધારાના બારકોડ', 'अतिरिक्त बारकोड'),
  'Enter one barcode per line.': (
    'દરેક લાઇન પર એક બારકોડ લખો.',
    'हर पंक्ति में एक बारकोड दर्ज करें।',
  ),
  'Enter each valid barcode once.': (
    'દરેક માન્ય બારકોડ એક વાર જ લખો.',
    'हर वैध बारकोड एक बार दर्ज करें।',
  ),
  'Enter a valid primary barcode.': (
    'માન્ય મુખ્ય બારકોડ લખો.',
    'वैध मुख्य बारकोड दर्ज करें।',
  ),
  'Save barcode label': ('બારકોડ લેબલ સાચવો', 'बारकोड लेबल सहेजें'),
  'Opening record': ('શરૂઆતની નોંધ', 'शुरुआती रिकॉर्ड'),
  'Price and cost history': ('ભાવ અને ખર્ચનો ઇતિહાસ', 'कीमत और लागत का इतिहास'),
  'Gross margin': ('કુલ નફાનું પ્રમાણ', 'सकल मार्जिन'),
  'Received purchase costs': ('મળેલી ખરીદીનો ખર્ચ', 'प्राप्त खरीद की लागत'),
  'No purchase costs recorded yet.': (
    'ખરીદીનો ખર્ચ હજી નોંધાયો નથી.',
    'अभी खरीद की लागत दर्ज नहीं हुई है।',
  ),
  'Paste SKU and barcode pairs to add alternate barcodes.': (
    'વધારાના બારકોડ ઉમેરવા SKU અને બારકોડની જોડીઓ પેસ્ટ કરો.',
    'अतिरिक्त बारकोड जोड़ने के लिए SKU और बारकोड के जोड़े पेस्ट करें।',
  ),
  'Use 1 to 200 SKU and barcode pairs.': (
    '૧ થી ૨૦૦ SKU અને બારકોડની જોડીઓ આપો.',
    '1 से 200 SKU और बारकोड के जोड़े दें।',
  ),
  'Use a valid SKU and one unique barcode per row.': (
    'દરેક પંક્તિમાં માન્ય SKU અને અલગ બારકોડ આપો.',
    'हर पंक्ति में वैध SKU और अलग बारकोड दें।',
  ),
  'A barcode already belongs to another product.': (
    'એક બારકોડ પહેલેથી અન્ય ઉત્પાદનનો છે.',
    'एक बारकोड पहले से दूसरे उत्पाद का है।',
  ),
  'This barcode already belongs to another product.': (
    'આ બારકોડ પહેલેથી અન્ય ઉત્પાદનનો છે.',
    'यह बारकोड पहले से दूसरे उत्पाद का है।',
  ),
  'Use at most 12 additional barcodes per product.': (
    'એક ઉત્પાદન માટે વધુમાં વધુ ૧૨ વધારાના બારકોડ આપો.',
    'एक उत्पाद के लिए अधिकतम 12 अतिरिक्त बारकोड दें।',
  ),
  'A product with this name, brand, pack size and category already exists.': (
    'આ નામ, બ્રાન્ડ, પૅક સાઇઝ અને શ્રેણીનું ઉત્પાદન પહેલેથી છે.',
    'इस नाम, ब्रांड, पैक साइज़ और श्रेणी वाला उत्पाद पहले से है।',
  ),
  'Product details changed. Reopen the product and try again.': (
    'ઉત્પાદનની વિગતો બદલાઈ છે. ફરી ખોલીને પ્રયાસ કરો.',
    'उत्पाद का विवरण बदल गया है। इसे फिर खोलकर कोशिश करें।',
  ),
  'Confirm the below-cost or low-margin product price.': (
    'ઓછા ભાવ અથવા નફાની પુષ્ટિ કરો.',
    'कम कीमत या मार्जिन की पुष्टि करें।',
  ),
};
