part of 'admin.dart';

class _ShopSettings extends ConsumerWidget {
  const _ShopSettings({required this.copy});
  final _Copy copy;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final client = ref.watch(connectedClientProvider);
    if (client == null) return _ConnectOperations(copy: copy);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Heading(
          title: copy('Store settings'),
          subtitle: copy(
            'Manage what customers see and when they can place online orders.',
          ),
        ),
        _Read(
          value: ref.watch(storefrontProvider),
          retry: () => ref.invalidate(storefrontProvider),
          copy: copy,
          builder: (settings) => _Panel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _PanelTitle(settings.name),
                const SizedBox(height: 8),
                Text(settings.address),
                if (settings.hours.isNotEmpty) Text(settings.hours),
                if (settings.whatsApp.isNotEmpty)
                  Text('WhatsApp  +${settings.whatsApp}'),
                const SizedBox(height: 8),
                Text(
                  copy(
                    settings.acceptingOrders
                        ? 'Accepting online orders'
                        : 'Online orders paused',
                  ),
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  icon: const Icon(Icons.edit_outlined),
                  label: Text(copy('Edit storefront settings')),
                  onPressed: () async {
                    final saved = await _showAdminDialog<bool>(
                      context: context,
                      builder: (_) => _StorefrontForm(
                        settings: settings,
                        copy: copy,
                        save: (data) async {
                          await client.rpc(
                            'save_storefront_settings',
                            params: {'p_settings': data},
                          );
                        },
                      ),
                    );
                    if (saved == true && context.mounted) {
                      ref.invalidate(storefrontProvider);
                    }
                  },
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 14),
        _Zones(copy: copy),
      ],
    );
  }
}

class _StorefrontForm extends StatefulWidget {
  const _StorefrontForm({
    required this.settings,
    required this.copy,
    required this.save,
  });
  final StorefrontSettings settings;
  final _Copy copy;
  final Future<void> Function(_OpsRow) save;

  @override
  State<_StorefrontForm> createState() => _StorefrontFormState();
}

class _StorefrontFormState extends State<_StorefrontForm> {
  late final _name = TextEditingController(text: widget.settings.name);
  late final _address = TextEditingController(text: widget.settings.address);
  late final _whatsApp = TextEditingController(text: widget.settings.whatsApp);
  late final _hours = TextEditingController(text: widget.settings.hours);
  late final _expiryDays = TextEditingController(
    text: widget.settings.expiryAlertDays.toString(),
  );
  late bool _accepting = widget.settings.acceptingOrders;

  @override
  void dispose() {
    for (final field in [_name, _address, _whatsApp, _hours, _expiryDays]) {
      field.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final copy = widget.copy;
    return _AdminForm(
      title: copy('Edit storefront settings'),
      copy: copy,
      onSave: () => widget.save({
        'name': _name.text.trim(),
        'address': _address.text.trim(),
        'whatsapp': _whatsApp.text.trim(),
        'hours': _hours.text.trim(),
        'accepting_orders': _accepting,
        'expiry_alert_days': int.parse(_expiryDays.text.trim()),
      }),
      fields: [
        _input(_name, copy, 'Bakery name', required: true),
        _input(_address, copy, 'Store address', required: true, lines: 2),
        TextFormField(
          controller: _whatsApp,
          keyboardType: TextInputType.phone,
          decoration: InputDecoration(
            labelText: copy('WhatsApp with country code (digits only)'),
          ),
          validator: (value) {
            final number = value?.trim() ?? '';
            return number.isNotEmpty &&
                    !RegExp(r'^[1-9][0-9]{6,14}$').hasMatch(number)
                ? copy('Enter a valid international phone number.')
                : null;
          },
        ),
        _input(_hours, copy, 'Published business hours', lines: 3),
        TextFormField(
          controller: _expiryDays,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(labelText: copy('Expiry alert days')),
          validator: (value) {
            final days = int.tryParse(value?.trim() ?? '');
            return days == null || days < 1 || days > 90
                ? copy('Enter a number from 1 to 90.')
                : null;
          },
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(copy('Accepting online orders')),
          subtitle: Text(
            copy(
              'Counter billing stays available while online ordering is paused.',
            ),
          ),
          value: _accepting,
          onChanged: (value) => setState(() => _accepting = value),
        ),
      ],
    );
  }
}

const _importHeader = [
  'name',
  'category',
  'barcode',
  'price_paise',
  'mrp_paise',
  'cost_paise',
];

class _ProductImport extends StatefulWidget {
  const _ProductImport({
    required this.copy,
    required this.preview,
    required this.upload,
  });
  final _Copy copy;
  final Future<void> Function(List<_OpsRow>) preview;
  final Future<void> Function(List<_OpsRow>) upload;

  @override
  State<_ProductImport> createState() => _ProductImportState();
}

class _ProductImportState extends State<_ProductImport> {
  List<_OpsRow> _rows = [];
  String? _error;
  String _fileName = '';
  bool _picking = false;

  Future<void> _pick() async {
    if (_picking) return;
    setState(() => _picking = true);
    try {
      final selection = await FilePicker.platform.pickFiles(
        allowMultiple: false,
        type: FileType.custom,
        allowedExtensions: const ['csv', 'xlsx'],
        withData: false,
        withReadStream: true,
      );
      if (selection == null || !mounted) return;
      final file = selection.files.single;
      final workbook = file.extension?.toLowerCase() == 'xlsx';
      final fileLimit = workbook ? catalogueWorkbookMaxBytes : 250000;
      final bytes = await _readBoundedImport(file, fileLimit);
      if (bytes == null) {
        throw FormatException(
          widget.copy('Choose a CSV up to 250 KB or XLSX up to 512 KB.'),
        );
      }
      final rows = workbook
          ? _catalogueRows(readCatalogueWorkbook(bytes))
          : _parseImport(utf8.decode(bytes));
      await widget.preview(rows);
      if (!mounted) return;
      setState(() {
        _rows = rows;
        _fileName = file.name;
        _error = null;
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _rows = [];
          _fileName = '';
          _error = error.toString();
        });
      }
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final copy = widget.copy;
    return _AdminForm(
      title: copy('Import catalogue'),
      copy: copy,
      onSave: () {
        if (_rows.isEmpty || _picking) {
          throw BakeryException(copy('Choose a valid import file first.'));
        }
        return widget.upload(_rows);
      },
      fields: [
        Text(
          copy(
            'Import creates inactive products. Existing barcodes and stock are preserved.',
          ),
        ),
        SelectableText(_importHeader.join(',')),
        Text(copy('Use existing category names and integer values in paise.')),
        Text(
          copy(
            'For Excel, use one sheet with barcodes stored as text and paste values instead of formulas.',
          ),
        ),
        Wrap(
          spacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: _picking ? null : _pick,
              icon: const Icon(Icons.upload_file_outlined),
              label: Text(copy('Choose CSV or XLSX')),
            ),
            TextButton(
              onPressed: () => _perform(
                context,
                () => Clipboard.setData(
                  ClipboardData(
                    text:
                        '${_importHeader.join(',')}\nSample Bread,Bread & buns,8901234567890,4500,5000,2600\n',
                  ),
                ),
              ),
              child: Text(copy('Copy CSV sample')),
            ),
          ],
        ),
        if (_error != null)
          Text(
            _error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        if (_fileName.isNotEmpty)
          Text('$_fileName · ${_rows.length} ${copy('products')}'),
        if (_rows.any((row) => _opsInt(row, 'cost') > _opsInt(row, 'price')))
          Text(
            _inventoryCopy(
              copy,
              'Some selling prices are below cost. Review them before activating products.',
            ),
          ),
        for (final row in _rows.take(5))
          Text(
            '${row['name']} · ${row['category']} · ${money(_opsInt(row, 'price'))}',
          ),
      ],
    );
  }
}

Future<Uint8List?> _readBoundedImport(PlatformFile file, int limit) async {
  if (file.size > limit) return null;
  if (file.bytes case final bytes?) {
    return bytes.length <= limit ? bytes : null;
  }
  final stream = file.readStream;
  if (stream == null) return null;
  final bytes = <int>[];
  await for (final chunk in stream) {
    if (chunk.length > limit - bytes.length) return null;
    bytes.addAll(chunk);
  }
  return Uint8List.fromList(bytes);
}

List<_OpsRow> _parseImport(String source) =>
    _catalogueRows(_readImportCsv(source));

List<List<String>> _readImportCsv(String source) {
  final input = source.startsWith('\uFEFF') ? source.substring(1) : source;
  final records = <List<String>>[];
  var record = <String>[];
  var value = StringBuffer();
  var quoted = false;
  var closingQuote = false;
  void addValue() {
    record.add(value.toString());
    value = StringBuffer();
    closingQuote = false;
  }

  void addRecord() {
    addValue();
    if (record.any((field) => field.trim().isNotEmpty)) records.add(record);
    record = [];
    if (records.length > 201) {
      throw const FormatException('Import up to 200 products per file.');
    }
  }

  for (var i = 0; i < input.length; i++) {
    final character = input[i];
    if (quoted) {
      if (character != '"') {
        value.write(character);
      } else if (i + 1 < input.length && input[i + 1] == '"') {
        value.write('"');
        i++;
      } else {
        quoted = false;
        closingQuote = true;
      }
      continue;
    }
    if (character == ',') {
      addValue();
    } else if (character == '\r' || character == '\n') {
      addRecord();
      if (character == '\r' && i + 1 < input.length && input[i + 1] == '\n') {
        i++;
      }
    } else if (character == '"' && value.isEmpty && !closingQuote) {
      quoted = true;
    } else if (closingQuote || character == '"') {
      throw FormatException(
        'Row ${records.length + 1} has invalid quotation marks.',
      );
    } else {
      value.write(character);
    }
  }
  if (quoted) {
    throw const FormatException('The CSV has an unfinished quoted field.');
  }
  if (record.isNotEmpty || value.isNotEmpty || closingQuote) addRecord();
  return records;
}

List<_OpsRow> _catalogueRows(List<List<String>> records) {
  if (records.isEmpty ||
      records.first.length != _importHeader.length ||
      !_importHeader.asMap().entries.every(
        (pair) => pair.value == records.first[pair.key],
      )) {
    throw const FormatException('The header must match the sample exactly.');
  }
  if (records.length == 1) {
    throw const FormatException('The file contains no products.');
  }

  final rows = <_OpsRow>[];
  final barcodes = <String>{};
  final controlCharacters = RegExp(r'[\x00-\x1f\x7f]');
  for (final (index, fields) in records.skip(1).indexed) {
    final number = index + 2;
    if (fields.length != _importHeader.length) {
      throw FormatException('Row $number needs six columns.');
    }
    final [name, category, barcode, priceText, mrpText, costText] = fields
        .map((field) => field.trim())
        .toList();
    int? wholePaise(String value) =>
        RegExp(r'^[0-9]+$').hasMatch(value) ? int.tryParse(value) : null;
    final price = wholePaise(priceText);
    final mrp = wholePaise(mrpText);
    final cost = wholePaise(costText);
    if (name.isEmpty ||
        name.length > 140 ||
        category.isEmpty ||
        category.length > 120 ||
        controlCharacters.hasMatch(name) ||
        controlCharacters.hasMatch(category) ||
        !RegExp(r'^[0-9A-Za-z][0-9A-Za-z._-]{1,79}$').hasMatch(barcode) ||
        price == null ||
        price < 1 ||
        mrp == null ||
        mrp < price ||
        mrp > 100000000 ||
        cost == null ||
        cost > 100000000) {
      throw FormatException(
        'Check the name, category, barcode and paise amounts in row $number.',
      );
    }
    if (!barcodes.add(barcode)) {
      throw FormatException('Row $number repeats barcode $barcode.');
    }
    rows.add({
      'name': name,
      'category': category,
      'barcode': barcode,
      'price': price,
      'mrp': mrp,
      'cost': cost,
    });
  }
  return rows;
}
