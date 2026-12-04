part of 'admin.dart';

class _Catalogue extends ConsumerStatefulWidget {
  const _Catalogue({
    required this.copy,
    this.inventory = false,
    this.startWithLowStock = false,
  });

  final _Copy copy;
  final bool inventory, startWithLowStock;

  @override
  ConsumerState<_Catalogue> createState() => _CatalogueState();
}

class _CatalogueState extends ConsumerState<_Catalogue> {
  String _query = '';
  late bool _onlyLow = widget.startWithLowStock;
  bool _exportingStock = false;
  int _visible = 35;

  Future<void> _product(List<Category> categories, [Product? product]) =>
      _showInventoryProductEditor(
        context,
        ref,
        widget.copy,
        categories,
        product: product,
      );

  Future<void> _scanProduct(List<Category> categories) async {
    final code = await _showAdminDialog<String>(
      context: context,
      builder: (_) => _InventoryBarcodeEntry(copy: widget.copy),
    );
    if (code == null || !mounted) return;
    Product? matched;
    final searched = await _perform(context, () async {
      final codes = await ref.read(_inventoryCodesProvider.future);
      if (!mounted) return;
      final products = await ref.read(adminProductsProvider.future);
      matched = products
          .where(
            (product) =>
                product.barcode == code ||
                (codes?[product.id]?.barcodes.contains(code) ?? false),
          )
          .firstOrNull;
    });
    if (!mounted || !searched) return;
    await _showInventoryProductEditor(
      context,
      ref,
      widget.copy,
      categories,
      product: matched,
      initialBarcode: code,
    );
  }

  Future<void> _bulkBarcodes(SupabaseClient client) async {
    final saved = await _showAdminDialog<bool>(
      context: context,
      builder: (_) => _InventoryBulkBarcodes(
        copy: widget.copy,
        save: (rows) async {
          await client.rpc(
            'bulk_assign_product_barcodes',
            params: {'p_rows': rows},
          );
        },
      ),
    );
    if (mounted && saved == true) ref.invalidate(_inventoryCodesProvider);
  }

  Future<void> _category([Category? category]) async {
    final repository = ref.read(repositoryProvider);
    final saved = await _showAdminDialog<bool>(
      context: context,
      builder: (_) => _CategoryEditor(
        copy: widget.copy,
        category: category,
        onSave: repository.saveCategory,
      ),
    );
    if (saved == true && mounted) ref.invalidate(categoriesProvider);
  }

  Future<void> _stock(Product product) async {
    final repository = ref.read(repositoryProvider);
    final saved = await _showAdminDialog<bool>(
      context: context,
      builder: (_) => _StockEditor(
        copy: widget.copy,
        product: product,
        onSave: (delta, reason, expiry) => repository.adjustStock(
          product.id,
          delta,
          reason,
          expiresAt: expiry,
        ),
      ),
    );
    if (saved == true && mounted) _refreshProducts(ref);
  }

  Future<void> _import(SupabaseClient client) async {
    final saved = await _showAdminDialog<bool>(
      context: context,
      builder: (_) => _ProductImport(
        copy: widget.copy,
        preview: (rows) async {
          try {
            await client.rpc('preview_shop_products', params: {'p_rows': rows});
          } on PostgrestException catch (error) {
            if (error.code != 'PGRST202' && error.code != '42883') rethrow;
          }
        },
        upload: (rows) async {
          await client.rpc('import_shop_products', params: {'p_rows': rows});
        },
      ),
    );
    if (saved == true && mounted) _refreshProducts(ref);
  }

  Future<void> _openingStock(SupabaseClient client) async {
    final request = _OperationRequestId();
    final saved = await _showAdminDialog<bool>(
      context: context,
      builder: (_) => _OpeningStockImport(
        copy: widget.copy,
        submit: (rows, preview) async {
          try {
            await client.rpc(
              'import_shop_opening_stock',
              params: {
                'p_request_id': request.forData({'rows': rows}),
                'p_rows': rows,
                'p_preview': preview,
              },
            );
          } on PostgrestException catch (error) {
            if (error.code != 'PGRST202' && error.code != '42883') rethrow;
            throw BakeryException(
              widget.copy('Opening stock import requires a database update.'),
            );
          }
        },
      ),
    );
    if (saved == true && mounted) _refreshProducts(ref);
  }

  Future<void> _history(Product product) => _showAdminDialog<void>(
    context: context,
    builder: (_) => _StockHistory(product: product, copy: widget.copy),
  );

  Future<void> _batches(Product product) => _showAdminDialog<void>(
    context: context,
    builder: (_) => _StockBatches(product: product, copy: widget.copy),
  );

  Future<void> _exportInventory(SupabaseClient client) async {
    setState(() => _exportingStock = true);
    final copy = widget.copy;
    try {
      final batches = _opsRows(await client.rpc('list_shop_inventory_batches'));
      if (!mounted) return;
      final rows = <List<Object>>[
        [
          'product_id',
          'product',
          'category',
          'barcode',
          'active',
          'batch_id',
          'batch_quantity',
          'expired',
          'expires_at_ist',
          'received_at_ist',
          'supplier_invoice',
          'product_low_stock_threshold',
        ],
        for (final batch in batches)
          [
            batch['product_id'] as String,
            batch['product'] as String,
            batch['category'] as String,
            batch['barcode'] as String,
            batch['active'] == true,
            batch['batch_id'] as String? ?? '',
            _opsInt(batch, 'quantity'),
            batch['expired'] == true,
            if (batch['expires_at'] case final String expiry)
              _dateTimeLabel(DateTime.parse(expiry))
            else
              '',
            if (batch['received_at'] case final String received)
              _dateTimeLabel(DateTime.parse(received))
            else
              '',
            batch['invoice_number'] as String? ?? '',
            _opsInt(batch, 'low_stock'),
          ],
      ];
      final csv = rows.map((row) => row.map(_csvCell).join(',')).join('\r\n');
      final saved = await FilePicker.platform.saveFile(
        dialogTitle: copy('Export stock CSV'),
        fileName: 'bakery-inventory-${_isoDay(_todayInSurat())}.csv',
        type: FileType.custom,
        allowedExtensions: const ['csv'],
        bytes: Uint8List.fromList(utf8.encode('$csv\r\n')),
      );
      if (mounted && saved != null) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(copy('CSV exported.'))));
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(error.toString())));
      }
    } finally {
      if (mounted) setState(() => _exportingStock = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final copy = widget.copy;
    final inventory = widget.inventory;
    final categories = ref.watch(categoriesProvider);
    final client = ref.watch(connectedClientProvider);
    final codes = ref.watch(_inventoryCodesProvider).valueOrNull;
    final canViewValuation =
        ref.watch(userProvider).valueOrNull?.can('reports') == true;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Heading(
          title: copy(inventory ? 'Inventory' : 'Products'),
          subtitle: copy(
            inventory
                ? 'Review availability and record stock changes.'
                : 'Manage catalogue listings and categories.',
          ),
          actions: [
            if (inventory && client != null)
              FilledButton.icon(
                onPressed: () => _openingStock(client),
                icon: const Icon(Icons.upload_file_outlined),
                label: Text(copy('Import opening stock')),
              ),
            if (inventory && codes != null)
              OutlinedButton.icon(
                onPressed: () => _showAdminDialog<void>(
                  context: context,
                  builder: (_) => _InventoryReorderDialog(copy: copy),
                ),
                icon: const Icon(Icons.playlist_add_check),
                label: Text(_inventoryCopy(copy, 'Reorder and expiry')),
              ),
            if (inventory && client != null && canViewValuation)
              OutlinedButton.icon(
                onPressed: () => _showAdminDialog<void>(
                  context: context,
                  builder: (_) => _ShopStockValuation(copy: copy),
                ),
                icon: const Icon(Icons.query_stats_outlined),
                label: Text(copy('Stock value and reorder')),
              ),
            if (inventory && client != null)
              OutlinedButton.icon(
                onPressed: _exportingStock
                    ? null
                    : () => _exportInventory(client),
                icon: const Icon(Icons.download_outlined),
                label: Text(copy('Export stock CSV')),
              ),
            if (inventory)
              OutlinedButton.icon(
                onPressed: () => _refreshProducts(ref),
                icon: const Icon(Icons.refresh),
                label: Text(copy('Refresh stock')),
              ),
            if (!inventory) ...[
              if (categories.valueOrNull?.isNotEmpty == true)
                OutlinedButton.icon(
                  onPressed: () => _scanProduct(categories.valueOrNull!),
                  icon: const Icon(Icons.qr_code_scanner),
                  label: Text(_inventoryCopy(copy, 'Scan product')),
                ),
              if (client != null && codes != null)
                OutlinedButton.icon(
                  onPressed: () => _bulkBarcodes(client),
                  icon: const Icon(Icons.playlist_add_outlined),
                  label: Text(_inventoryCopy(copy, 'Assign barcodes')),
                ),
              if (client != null)
                OutlinedButton.icon(
                  onPressed: () => _import(client),
                  icon: const Icon(Icons.upload_file_outlined),
                  label: Text(copy('Import catalogue')),
                ),
              OutlinedButton.icon(
                onPressed: () => _category(),
                icon: const Icon(Icons.create_new_folder_outlined),
                label: Text(copy('Add category')),
              ),
              FilledButton.icon(
                onPressed: categories.valueOrNull?.isNotEmpty == true
                    ? () => _product(categories.valueOrNull!)
                    : null,
                icon: const Icon(Icons.add),
                label: Text(copy('Add product')),
              ),
            ],
          ],
        ),
        if (inventory) _OwnerHelp.inventory(copy),
        if (!inventory)
          _Read(
            value: categories,
            retry: () => ref.invalidate(categoriesProvider),
            copy: copy,
            builder: (values) => _Panel(
              padding: EdgeInsets.zero,
              child: ExpansionTile(
                key: const PageStorageKey('staff-catalogue-categories'),
                title: Text(copy('Categories')),
                shape: const Border(),
                collapsedShape: const Border(),
                childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                children: [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      children: [
                        for (final category in values)
                          ActionChip(
                            avatar: const Icon(Icons.edit_outlined, size: 16),
                            label: Text(category.name),
                            onPressed: () => _category(category),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: TextField(
                onChanged: (value) =>
                    setState(() => _query = value.trim().toLowerCase()),
                decoration: InputDecoration(
                  hintText: copy('Search products'),
                  prefixIcon: const Icon(Icons.search),
                ),
              ),
            ),
            if (inventory) ...[
              const SizedBox(width: 8),
              FilterChip(
                label: Text(copy('Low stock')),
                selected: _onlyLow,
                onSelected: (selected) => setState(() => _onlyLow = selected),
              ),
            ],
          ],
        ),
        const SizedBox(height: 14),
        _Read(
          value: ref.watch(adminProductsProvider),
          retry: () => ref.invalidate(adminProductsProvider),
          copy: copy,
          builder: (products) {
            final names = {
              for (final category in categories.valueOrNull ?? <Category>[])
                category.id: category.name,
            };
            final shown =
                products.where((product) {
                  final category = names[product.categoryId] ?? '';
                  final barcodeData = codes?[product.id];
                  final identifiers =
                      '${barcodeData?.sku ?? ''} ${barcodeData?.barcodes.join(' ') ?? ''}';
                  return (!_onlyLow ||
                          (product.active &&
                              product.stock <= product.lowStock)) &&
                      '${product.name} ${product.brand} ${product.barcode} $category $identifiers'
                          .toLowerCase()
                          .contains(_query);
                }).toList()..sort(
                  (a, b) =>
                      a.name.toLowerCase().compareTo(b.name.toLowerCase()),
                );
            if (shown.isEmpty) {
              return _Panel(child: _Empty(copy('No products match.')));
            }
            return _Panel(
              padding: const EdgeInsets.symmetric(horizontal: 14),
              child: Column(
                children: [
                  for (
                    var index = 0;
                    index < math.min(shown.length, _visible);
                    index++
                  ) ...[
                    if (index > 0)
                      Divider(height: 1, color: _borderColor(context)),
                    _ProductTile(
                      product: shown[index],
                      category: names[shown[index].categoryId] ?? '',
                      sku: codes?[shown[index].id]?.sku ?? '',
                      location: codes?[shown[index].id]?.location ?? '',
                      inventory: inventory,
                      copy: copy,
                      edit: categories.valueOrNull?.isNotEmpty == true
                          ? () =>
                                _product(categories.valueOrNull!, shown[index])
                          : null,
                      adjust: () => _stock(shown[index]),
                      history: inventory ? () => _history(shown[index]) : null,
                      batches: inventory && client != null
                          ? () => _batches(shown[index])
                          : null,
                    ),
                  ],
                  if (shown.length > _visible)
                    TextButton(
                      onPressed: () => setState(() => _visible += 35),
                      child: Text(copy('Show more')),
                    ),
                ],
              ),
            );
          },
        ),
      ],
    );
  }
}

class _ProductTile extends StatelessWidget {
  const _ProductTile({
    required this.product,
    required this.category,
    required this.sku,
    required this.location,
    required this.inventory,
    required this.copy,
    required this.edit,
    required this.adjust,
    required this.history,
    required this.batches,
  });

  final Product product;
  final String category, sku, location;
  final bool inventory;
  final _Copy copy;
  final VoidCallback? edit, history, batches;
  final VoidCallback adjust;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final isLow = product.active && product.stock <= product.lowStock;
    final expiry = product.expiresAt == null
        ? null
        : _dateLabel(product.expiresAt!);
    final facts = [
      if (category.isNotEmpty) category,
      if (product.size.isNotEmpty) product.size,
      if (sku.isNotEmpty) sku,
      if (inventory && location.isNotEmpty) location,
      if (!inventory) money(product.price),
      if (inventory) '${copy('Stock')} ${product.stock}',
      if (inventory && expiry != null) expiry,
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          _AdminImage(product.image),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  product.name,
                  style: text.titleSmall,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(
                  facts.join(' · '),
                  style: text.bodySmall,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                if (isLow || !product.active)
                  Text(
                    copy(product.active ? 'Low stock' : 'Inactive'),
                    style: text.labelSmall?.copyWith(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
              ],
            ),
          ),
          if (!inventory)
            IconButton(
              tooltip: copy('Edit product'),
              icon: const Icon(Icons.edit_outlined),
              onPressed: edit,
            ),
          if (history != null)
            IconButton(
              tooltip: copy('Stock history'),
              icon: const Icon(Icons.history_outlined),
              onPressed: history,
            ),
          if (batches != null)
            IconButton(
              tooltip: copy('Stock batches'),
              icon: const Icon(Icons.layers_outlined),
              onPressed: batches,
            ),
          IconButton(
            tooltip: copy('Adjust stock'),
            icon: const Icon(Icons.inventory_2_outlined),
            onPressed: adjust,
          ),
        ],
      ),
    );
  }
}

class _AdminImage extends StatelessWidget {
  const _AdminImage(this.image);
  final String image;

  @override
  Widget build(BuildContext context) {
    final fallback = ColoredBox(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: const Icon(Icons.bakery_dining_outlined, size: 22),
    );
    Widget onError(BuildContext context, Object error, StackTrace? stack) =>
        fallback;
    final inline = image.startsWith('data:') ? Uri.tryParse(image)?.data : null;
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: SizedBox.square(
        dimension: 47,
        child: switch (image) {
          _ when inline != null && inline.mimeType.startsWith('image/') =>
            Image.memory(
              inline.contentAsBytes(),
              fit: BoxFit.cover,
              errorBuilder: onError,
            ),
          _ when image.startsWith('assets/') => Image.asset(
            image,
            fit: BoxFit.cover,
            errorBuilder: onError,
          ),
          _ when image.startsWith('https://') || image.startsWith('http://') =>
            Image.network(image, fit: BoxFit.cover, errorBuilder: onError),
          _ => fallback,
        },
      ),
    );
  }
}

class _AdminForm extends StatefulWidget {
  const _AdminForm({
    required this.copy,
    required this.title,
    required this.fields,
    required this.onSave,
    this.saveLabel = 'Save',
  });

  final _Copy copy;
  final String title, saveLabel;
  final List<Widget> fields;
  final Future<void> Function() onSave;

  @override
  State<_AdminForm> createState() => _AdminFormState();
}

class _AdminFormState extends State<_AdminForm> {
  final _form = GlobalKey<FormState>();
  bool _saving = false;
  String? _error;

  Future<void> _save() async {
    if (_saving || !_form.currentState!.validate()) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.onSave();
      if (mounted) Navigator.of(context).pop(true);
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = error.toString();
          _saving = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_saving,
    child: AlertDialog(
      title: Text(widget.title),
      scrollable: true,
      content: SizedBox(
        width: 490,
        child: Form(
          key: _form,
          child: IgnorePointer(
            ignoring: _saving,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final field in widget.fields)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: field,
                  ),
                if (_error case final error?)
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      error,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: Text(widget.copy('Cancel')),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: _saving
              ? Semantics(liveRegion: true, child: Text(widget.copy('Saving…')))
              : Text(widget.copy(widget.saveLabel)),
        ),
      ],
    ),
  );
}

class _ProductEditor extends StatefulWidget {
  const _ProductEditor({
    required this.copy,
    required this.categories,
    required this.product,
    required this.initialBarcode,
    required this.inventory,
    required this.onSave,
    required this.onUpload,
  });

  final _Copy copy;
  final List<Category> categories;
  final Product? product;
  final String initialBarcode;
  final _OpsRow? inventory;
  final Future<void> Function(Product, _OpsRow, bool) onSave;
  final Future<String> Function(String, Uint8List) onUpload;

  @override
  State<_ProductEditor> createState() => _ProductEditorState();
}

class _ProductEditorState extends State<_ProductEditor> {
  late final Map<String, TextEditingController> _fields;
  late String _category;
  late bool _vegetarian, _active, _featured;
  bool _uploading = false;
  bool _marginReviewed = false;
  String? _storedImage;

  @override
  void initState() {
    super.initState();
    final product = widget.product;
    final details = widget.inventory;
    final image = product?.image ?? '';
    if (image.startsWith('data:')) _storedImage = image;
    _fields = {
      'Name': TextEditingController(text: product?.name),
      'Brand': TextEditingController(text: product?.brand),
      'Pack size': TextEditingController(text: product?.size),
      'Description': TextEditingController(text: product?.description),
      'Ingredients': TextEditingController(text: product?.ingredients),
      'Allergens': TextEditingController(text: product?.allergens),
      'Selling price (₹)': TextEditingController(
        text: _amountText(product?.price),
      ),
      'MRP (₹)': TextEditingController(text: _amountText(product?.mrp)),
      'Purchase cost (₹)': TextEditingController(
        text: _amountText(product?.cost ?? 0),
      ),
      'Low-stock alert at': TextEditingController(
        text: '${product?.lowStock ?? 5}',
      ),
      'Barcode': TextEditingController(
        text: product?.barcode ?? widget.initialBarcode,
      ),
      if (details != null) ...{
        'Additional barcodes': TextEditingController(
          text: (details['additional_barcodes'] as List?)?.join('\n'),
        ),
        'Shelf': TextEditingController(text: details['shelf'] as String?),
        'Rack': TextEditingController(text: details['rack'] as String?),
        'Storage location': TextEditingController(
          text: details['storage_location'] as String?,
        ),
        'Margin target (%)': TextEditingController(
          text: _amountText(_opsInt(details, 'margin_threshold_bps')),
        ),
      },
      'Image URL or asset path': TextEditingController(
        text: _storedImage == null ? image : '',
      ),
    };
    _category =
        widget.categories.any((category) => category.id == product?.categoryId)
        ? product!.categoryId
        : widget.categories.first.id;
    _vegetarian = product?.vegetarian ?? true;
    _active = product?.active ?? widget.initialBarcode.isEmpty;
    _featured = product?.featured ?? false;
  }

  @override
  void dispose() {
    for (final controller in _fields.values) {
      controller.dispose();
    }
    super.dispose();
  }

  String _value(String label) => _fields[label]!.text.trim();

  bool get _needsMarginReview {
    final price = _parsePaise(_value('Selling price (₹)'));
    final cost = _parsePaise(_value('Purchase cost (₹)'));
    final target = _fields['Margin target (%)'] == null
        ? 0
        : _parsePaise(_value('Margin target (%)'));
    if (price == null || cost == null || target == null || cost == 0) {
      return false;
    }
    return (price != widget.product?.price ||
            cost != widget.product?.cost ||
            target != _opsInt(widget.inventory ?? {}, 'margin_threshold_bps') ||
            (_active && widget.product?.active == false)) &&
        (price - cost) * 10000 < price * target;
  }

  void _priceChanged(String _) => setState(() => _marginReviewed = false);

  List<String> _extraBarcodes(String value) => value
      .split(RegExp(r'[\r\n,]+'))
      .map((text) => text.trim())
      .where((text) => text.isNotEmpty)
      .toList();

  Future<void> _upload() async {
    if (_uploading) return;
    setState(() => _uploading = true);
    await _perform(context, () async {
      final selected = await FilePicker.platform.pickFiles(
        type: FileType.image,
        withData: true,
      );
      if (!mounted || selected == null) return;
      final file = selected.files.single;
      if (file.size > 5 * 1024 * 1024) {
        throw const BakeryException('Choose an image smaller than 5 MB.');
      }
      final bytes = file.bytes;
      if (bytes == null) {
        throw const BakeryException('The selected image could not be read.');
      }
      final image = await widget.onUpload(file.name, bytes);
      if (!mounted) return;
      if (image.startsWith('data:')) {
        _fields['Image URL or asset path']!.clear();
        setState(() => _storedImage = image);
      } else {
        _fields['Image URL or asset path']!.text = image;
        setState(() => _storedImage = null);
      }
    });
    if (mounted) setState(() => _uploading = false);
  }

  Future<void> _save() async {
    if (_uploading) {
      throw const BakeryException('Wait for the image upload to finish.');
    }
    final existing = widget.product;
    final price = _parsePaise(_value('Selling price (₹)'))!;
    final mrp = _parsePaise(_value('MRP (₹)'))!;
    if (mrp < price) {
      throw BakeryException(
        widget.copy('MRP must be at least the selling price.'),
      );
    }
    if (_needsMarginReview && !_marginReviewed) {
      throw BakeryException(
        _inventoryCopy(widget.copy, 'Review this price before saving.'),
      );
    }
    await widget.onSave(
      Product(
        id: existing?.id ?? '',
        name: _value('Name'),
        categoryId: _category,
        price: price,
        mrp: mrp,
        cost: _parsePaise(_value('Purchase cost (₹)'))!,
        stock: existing?.stock ?? 0,
        lowStock: int.parse(_value('Low-stock alert at')),
        description: _value('Description'),
        brand: _value('Brand'),
        size: _value('Pack size'),
        image: _storedImage ?? _value('Image URL or asset path'),
        ingredients: _value('Ingredients'),
        allergens: _value('Allergens'),
        barcode: _value('Barcode'),
        vegetarian: _vegetarian,
        active: _active,
        featured: _featured,
        expiresAt: existing?.expiresAt,
      ),
      {
        if (widget.inventory != null) ...{
          'revision': widget.inventory?['revision'],
          'margin_threshold_bps': _parsePaise(_value('Margin target (%)')),
          'shelf': _value('Shelf'),
          'rack': _value('Rack'),
          'storage_location': _value('Storage location'),
          'additional_barcodes': _extraBarcodes(_value('Additional barcodes')),
        },
      },
      _marginReviewed,
    );
  }

  @override
  Widget build(BuildContext context) {
    final copy = widget.copy;
    return _AdminForm(
      copy: copy,
      title: copy(widget.product == null ? 'Add product' : 'Edit product'),
      onSave: _save,
      fields: [
        for (final label in ['Name', 'Brand', 'Pack size'])
          _input(_fields[label]!, copy, label, required: label == 'Name'),
        DropdownButtonFormField<String>(
          initialValue: _category,
          decoration: InputDecoration(labelText: copy('Category')),
          isExpanded: true,
          items: [
            for (final category in widget.categories)
              DropdownMenuItem(
                value: category.id,
                child: Text(category.name, overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: (value) => setState(() => _category = value!),
        ),
        for (final label in [
          'Selling price (₹)',
          'MRP (₹)',
          'Purchase cost (₹)',
        ])
          _paiseInput(_fields[label]!, copy, label, onChanged: _priceChanged),
        if (widget.inventory != null) ...[
          TextFormField(
            controller: _fields['Margin target (%)'],
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              labelText: _inventoryCopy(copy, 'Margin target (%)'),
            ),
            onChanged: _priceChanged,
            validator: (value) {
              final target = _parsePaise(value ?? '');
              return target != null && target >= 0 && target <= 10000
                  ? null
                  : _inventoryCopy(copy, 'Enter a percentage from 0 to 100.');
            },
          ),
          if (widget.inventory?['sku'] case final String sku)
            SelectableText('SKU · $sku'),
          for (final label in ['Shelf', 'Rack', 'Storage location'])
            TextFormField(
              controller: _fields[label],
              decoration: InputDecoration(
                labelText: _inventoryCopy(copy, label),
              ),
              maxLength: label == 'Storage location' ? 120 : 80,
            ),
          TextFormField(
            controller: _fields['Additional barcodes'],
            minLines: 2,
            maxLines: 4,
            decoration: InputDecoration(
              labelText: _inventoryCopy(copy, 'Additional barcodes'),
              helperText: _inventoryCopy(copy, 'Enter one barcode per line.'),
            ),
            validator: (value) {
              final codes = _extraBarcodes(value ?? '');
              final pattern = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,79}$');
              return codes.length > 12 ||
                      codes.toSet().length != codes.length ||
                      codes.any(
                        (code) =>
                            !pattern.hasMatch(code) ||
                            code == _value('Barcode'),
                      )
                  ? _inventoryCopy(copy, 'Enter each valid barcode once.')
                  : null;
            },
          ),
          if (widget.product != null)
            _InventoryProductHistoryActions(
              copy: copy,
              product: widget.product!,
              details: widget.inventory!,
            ),
        ],
        if (_needsMarginReview)
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(
              _inventoryCopy(
                copy,
                'The price is below cost or below the margin target.',
              ),
            ),
            subtitle: Text(_inventoryCopy(copy, 'I reviewed this price.')),
            value: _marginReviewed,
            onChanged: (value) =>
                setState(() => _marginReviewed = value == true),
          ),
        TextFormField(
          controller: _fields['Low-stock alert at'],
          keyboardType: TextInputType.number,
          decoration: InputDecoration(labelText: copy('Low-stock alert at')),
          validator: (value) {
            final count = int.tryParse(value?.trim() ?? '');
            return count == null || count < 0 || count > 1000000
                ? copy('Enter a non-negative whole number.')
                : null;
          },
        ),
        TextFormField(
          controller: _fields['Barcode'],
          decoration: InputDecoration(
            labelText: copy('Barcode'),
            suffixIcon: _canUseCameraScanner
                ? IconButton(
                    tooltip: copy('Scan barcode'),
                    icon: const Icon(Icons.qr_code_scanner),
                    onPressed: () async {
                      final code = await _showAdminDialog<String>(
                        context: context,
                        builder: (_) => _CameraBarcodeDialog(copy: copy),
                      );
                      if (mounted && code != null) {
                        _fields['Barcode']!.text = code;
                      }
                    },
                  )
                : null,
          ),
        ),
        for (final label in ['Description', 'Ingredients', 'Allergens'])
          _input(_fields[label]!, copy, label, lines: 2),
        TextFormField(
          controller: _fields['Image URL or asset path'],
          decoration: InputDecoration(
            labelText: copy('Image URL or asset path'),
          ),
          onChanged: (_) {
            if (_storedImage != null) setState(() => _storedImage = null);
          },
        ),
        if (_storedImage != null)
          Row(
            children: [
              _AdminImage(_storedImage!),
              const SizedBox(width: 8),
              Expanded(child: Text(copy('Image uploaded'))),
              IconButton(
                tooltip: copy('Remove image'),
                onPressed: () => setState(() => _storedImage = null),
                icon: const Icon(Icons.close),
              ),
            ],
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            onPressed: _uploading ? null : _upload,
            icon: const Icon(Icons.upload_outlined),
            label: Text(copy('Upload image')),
          ),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(copy('Vegetarian')),
          value: _vegetarian,
          onChanged: (value) => setState(() => _vegetarian = value),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(copy('Featured')),
          value: _featured,
          onChanged: (value) => setState(() => _featured = value),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(copy('Active')),
          value: _active,
          onChanged: (value) => setState(() {
            _active = value;
            _marginReviewed = false;
          }),
        ),
      ],
    );
  }
}

class _CategoryEditor extends StatefulWidget {
  const _CategoryEditor({
    required this.copy,
    required this.category,
    required this.onSave,
  });

  final _Copy copy;
  final Category? category;
  final Future<void> Function(Category) onSave;

  @override
  State<_CategoryEditor> createState() => _CategoryEditorState();
}

class _CategoryEditorState extends State<_CategoryEditor> {
  late final _name = TextEditingController(text: widget.category?.name);
  late final _image = TextEditingController(text: widget.category?.image);

  @override
  void dispose() {
    _name.dispose();
    _image.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _AdminForm(
    copy: widget.copy,
    title: widget.copy(
      widget.category == null ? 'Add category' : 'Edit category',
    ),
    onSave: () => widget.onSave(
      Category(
        widget.category?.id ?? '',
        _name.text.trim(),
        image: _image.text.trim(),
      ),
    ),
    fields: [
      _input(_name, widget.copy, 'Name', required: true),
      _input(_image, widget.copy, 'Image URL or asset path'),
    ],
  );
}

class _StockEditor extends StatefulWidget {
  const _StockEditor({
    required this.copy,
    required this.product,
    required this.onSave,
  });

  final _Copy copy;
  final Product product;
  final Future<void> Function(int, String, DateTime?) onSave;

  @override
  State<_StockEditor> createState() => _StockEditorState();
}

class _StockEditorState extends State<_StockEditor> {
  final _quantity = TextEditingController();
  final _reason = TextEditingController();
  DateTime? _expiry;

  @override
  void dispose() {
    _quantity.dispose();
    _reason.dispose();
    super.dispose();
  }

  Future<void> _pickExpiry() async {
    final now = DateTime.now();
    final selected = await showDatePicker(
      context: context,
      initialDate: _expiry ?? now,
      firstDate: DateTime(now.year - 1),
      lastDate: DateTime(now.year + 10),
    );
    if (selected != null && mounted) {
      setState(
        () =>
            _expiry = DateTime.utc(selected.year, selected.month, selected.day),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final copy = widget.copy;
    return _AdminForm(
      copy: copy,
      title: '${copy('Adjust stock')} · ${widget.product.name}',
      onSave: () {
        final delta = int.parse(_quantity.text.trim());
        return widget.onSave(delta, _reason.text.trim(), _expiry);
      },
      fields: [
        Text('${copy('Stock')}  ${widget.product.stock}'),
        Text(
          copy(
            'Add stock with a positive quantity. Enter a negative quantity to remove stock.',
          ),
        ),
        TextFormField(
          controller: _quantity,
          keyboardType: const TextInputType.numberWithOptions(signed: true),
          decoration: InputDecoration(labelText: copy('Quantity change')),
          validator: (value) {
            final quantity = int.tryParse(value?.trim() ?? '');
            return quantity == null || quantity == 0 || quantity.abs() > 1000000
                ? copy('Enter a non-zero whole number.')
                : null;
          },
        ),
        _input(_reason, copy, 'Reason', required: true),
        Wrap(
          spacing: 6,
          children: [
            OutlinedButton.icon(
              onPressed: _pickExpiry,
              icon: const Icon(Icons.event_outlined),
              label: Text(
                _expiry == null
                    ? copy('Select expiry date')
                    : _dateLabel(_expiry!),
              ),
            ),
            if (_expiry != null)
              IconButton(
                tooltip: copy('Clear expiry date'),
                onPressed: () => setState(() => _expiry = null),
                icon: const Icon(Icons.close),
              ),
          ],
        ),
      ],
    );
  }
}

class _Zones extends ConsumerWidget {
  const _Zones({required this.copy});
  final _Copy copy;

  Future<void> _edit(
    BuildContext context,
    WidgetRef ref, [
    DeliveryZone? zone,
  ]) async {
    final repository = ref.read(repositoryProvider);
    final client = ref.read(connectedClientProvider);
    int? freeDelivery;
    if (client != null && zone != null) {
      final loaded = await _perform(context, () async {
        final result = await client
            .from('delivery_zones')
            .select('free_delivery_threshold')
            .eq('id', zone.id)
            .single();
        freeDelivery = (result['free_delivery_threshold'] as num?)?.toInt();
      });
      if (!loaded || !context.mounted) return;
    }
    final saved = await _showAdminDialog<bool>(
      context: context,
      builder: (_) => _ZoneEditor(
        copy: copy,
        zone: zone,
        freeDelivery: freeDelivery,
        editFreeDelivery: client != null,
        onSave: (value, threshold) async {
          if (client == null) {
            await repository.saveZone(value);
          } else {
            await client.rpc(
              'save_zone',
              params: {
                'p_zone': {
                  'id': value.id,
                  'name': value.name,
                  'minimum': value.minimum,
                  'fee': value.fee,
                  'areas': value.areas,
                  'active': value.active,
                  'preorder_only': value.preorderOnly,
                  'free_delivery_threshold': threshold,
                },
              },
            );
          }
        },
      ),
    );
    if (saved == true && context.mounted) {
      ref.invalidate(zonesProvider);
      ref.invalidate(adminZonesProvider);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      _Heading(
        title: copy('Delivery zones'),
        subtitle: copy(
          'Configure where the shop delivers and what it charges.',
        ),
        actions: [
          FilledButton.icon(
            onPressed: () => _edit(context, ref),
            icon: const Icon(Icons.add),
            label: Text(copy('Add zone')),
          ),
        ],
      ),
      _Read(
        value: ref.watch(adminZonesProvider),
        retry: () => ref.invalidate(adminZonesProvider),
        copy: copy,
        builder: (zones) => zones.isEmpty
            ? _Panel(child: _Empty(copy('No delivery zones configured.')))
            : Column(
                children: [
                  for (final zone in zones)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: _Panel(
                        child: Row(
                          children: [
                            const Icon(Icons.location_on_outlined),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    zone.name,
                                    style: Theme.of(
                                      context,
                                    ).textTheme.titleMedium,
                                  ),
                                  if (zone.areas.isNotEmpty) Text(zone.areas),
                                  Text(
                                    '${copy('Minimum order (₹)')} ${money(zone.minimum)} · ${copy('Delivery fee (₹)')} ${money(zone.fee)}',
                                  ),
                                  Text(
                                    [
                                      copy(zone.active ? 'Active' : 'Inactive'),
                                      if (zone.preorderOnly)
                                        copy('Preorder only'),
                                    ].join(' · '),
                                  ),
                                ],
                              ),
                            ),
                            IconButton(
                              tooltip: copy('Edit zone'),
                              onPressed: () => _edit(context, ref, zone),
                              icon: const Icon(Icons.edit_outlined),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
      ),
    ],
  );
}

class _ZoneEditor extends StatefulWidget {
  const _ZoneEditor({
    required this.copy,
    required this.zone,
    required this.freeDelivery,
    required this.editFreeDelivery,
    required this.onSave,
  });
  final _Copy copy;
  final DeliveryZone? zone;
  final int? freeDelivery;
  final bool editFreeDelivery;
  final Future<void> Function(DeliveryZone, int?) onSave;

  @override
  State<_ZoneEditor> createState() => _ZoneEditorState();
}

class _ZoneEditorState extends State<_ZoneEditor> {
  late final _name = TextEditingController(text: widget.zone?.name);
  late final _areas = TextEditingController(text: widget.zone?.areas);
  late final _minimum = TextEditingController(
    text: _amountText(widget.zone?.minimum ?? 0),
  );
  late final _fee = TextEditingController(
    text: _amountText(widget.zone?.fee ?? 0),
  );
  late final _freeDelivery = TextEditingController(
    text: _amountText(widget.freeDelivery),
  );
  late bool _active = widget.zone?.active ?? true;
  late bool _preorderOnly = widget.zone?.preorderOnly ?? false;

  @override
  void dispose() {
    for (final field in [_name, _areas, _minimum, _fee, _freeDelivery]) {
      field.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final copy = widget.copy;
    return _AdminForm(
      copy: copy,
      title: copy(widget.zone == null ? 'Add zone' : 'Edit zone'),
      onSave: () => widget.onSave(
        DeliveryZone(
          widget.zone?.id ?? '',
          _name.text.trim(),
          _parsePaise(_minimum.text)!,
          _parsePaise(_fee.text)!,
          areas: _areas.text.trim(),
          active: _active,
          preorderOnly: _preorderOnly,
        ),
        _parsePaise(_freeDelivery.text),
      ),
      fields: [
        _input(_name, copy, 'Name', required: true),
        _input(_areas, copy, 'Service areas', required: true, lines: 2),
        _paiseInput(_minimum, copy, 'Minimum order (₹)'),
        _paiseInput(_fee, copy, 'Delivery fee (₹)'),
        if (widget.editFreeDelivery)
          TextFormField(
            controller: _freeDelivery,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              labelText: copy('Free delivery threshold (₹)'),
              helperText: copy('Leave blank to keep the normal fee.'),
            ),
            validator: (value) {
              final input = value?.trim() ?? '';
              return input.isNotEmpty && _parsePaise(input) == null
                  ? copy('Enter a valid amount with up to two decimals.')
                  : null;
            },
          ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(copy('Active')),
          value: _active,
          onChanged: (value) => setState(() => _active = value),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(copy('Preorder only')),
          value: _preorderOnly,
          onChanged: (value) => setState(() => _preorderOnly = value),
        ),
      ],
    );
  }
}

String _amountText(int? paise) => paise == null
    ? ''
    : '${paise ~/ 100}.${(paise % 100).toString().padLeft(2, '0')}';

int? _parsePaise(String value) {
  final match = RegExp(r'^(\d{1,7})(?:\.(\d{1,2}))?$').firstMatch(value.trim());
  if (match == null) return null;
  return int.parse(match[1]!) * 100 +
      int.parse((match[2] ?? '').padRight(2, '0'));
}

TextFormField _input(
  TextEditingController controller,
  _Copy copy,
  String label, {
  bool required = false,
  int lines = 1,
}) => TextFormField(
  controller: controller,
  maxLines: lines,
  decoration: InputDecoration(labelText: copy(label)),
  validator: required
      ? (value) => value?.trim().isEmpty != false ? copy('Required') : null
      : null,
);

TextFormField _paiseInput(
  TextEditingController controller,
  _Copy copy,
  String label, {
  ValueChanged<String>? onChanged,
}) => TextFormField(
  controller: controller,
  keyboardType: const TextInputType.numberWithOptions(decimal: true),
  onChanged: onChanged,
  decoration: InputDecoration(labelText: copy(label)),
  validator: (value) => _parsePaise(value ?? '') == null
      ? copy('Enter a valid amount with up to two decimals.')
      : null,
);

const _openingStockHeader = 'barcode,quantity,expiry_date';

class _OpeningStockImport extends StatefulWidget {
  const _OpeningStockImport({required this.copy, required this.submit});

  final _Copy copy;
  final Future<void> Function(List<_OpsRow> rows, bool preview) submit;

  @override
  State<_OpeningStockImport> createState() => _OpeningStockImportState();
}

class _OpeningStockImportState extends State<_OpeningStockImport> {
  List<_OpsRow> _rows = [];
  bool _checking = false;
  String? _error;

  Future<void> _choose() async {
    if (_checking) return;
    setState(() => _checking = true);
    try {
      final files = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['csv'],
        withData: false,
        withReadStream: true,
      );
      if (files == null || !mounted) return;
      final bytes = await _readBoundedImport(files.files.single, 25000);
      if (bytes == null) {
        throw FormatException(widget.copy('Choose a stock CSV up to 25 KB.'));
      }
      final rows = _parseOpeningStock(utf8.decode(bytes), widget.copy);
      await widget.submit(rows, true);
      if (!mounted) return;
      setState(() {
        _rows = rows;
        _error = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _rows = [];
        _error = error is FormatException
            ? error.message.toString()
            : error.toString();
      });
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final copy = widget.copy;
    return _AdminForm(
      title: copy('Import opening stock'),
      copy: copy,
      onSave: () {
        if (_checking || _rows.isEmpty) {
          throw BakeryException(
            copy('Choose and preview a valid stock CSV first.'),
          );
        }
        return widget.submit(_rows, false);
      },
      fields: [
        Text(
          copy(
            'Count each new product before entering its opening stock. Use stock adjustments for products with an existing history.',
          ),
        ),
        Text(
          copy(
            'Use catalogue barcodes and whole quantities in the product’s base unit. An optional expiry date uses YYYY-MM-DD in Surat time.',
          ),
        ),
        SelectableText(_openingStockHeader),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: _checking ? null : _choose,
              icon: const Icon(Icons.upload_file_outlined),
              label: Text(
                copy(_checking ? 'Checking stock file…' : 'Choose CSV'),
              ),
            ),
            TextButton(
              onPressed: () => _perform(
                context,
                () => Clipboard.setData(
                  const ClipboardData(
                    text: '$_openingStockHeader\n8901234567890,12,\n',
                  ),
                ),
              ),
              child: Text(copy('Copy CSV sample')),
            ),
          ],
        ),
        if (_error case final error?)
          Semantics(
            liveRegion: true,
            child: Text(
              error,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        if (_rows.isNotEmpty)
          ExpansionTile(
            title: Text('${copy('Validated stock rows')} (${_rows.length})'),
            initiallyExpanded: _rows.length <= 5,
            childrenPadding: const EdgeInsets.only(bottom: 10),
            children: [
              for (final row in _rows)
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(
                    '${row['barcode']} · ${row['quantity']} ${copy('Units')}${row['expiry_date'] == null ? '' : " · ${row['expiry_date']}"}',
                  ),
                ),
            ],
          ),
      ],
    );
  }
}

List<_OpsRow> _parseOpeningStock(String source, _Copy copy) {
  final records = _readImportCsv(source);
  if (records.length < 2 ||
      records.first.join(',') != _openingStockHeader ||
      records.first.length != 3) {
    throw FormatException(
      copy('Use the sample header and include at least one stock row.'),
    );
  }
  final rows = <_OpsRow>[];
  final barcodes = <String>{};
  final barcodePattern = RegExp(r'^[0-9A-Za-z][0-9A-Za-z._-]{1,79}$');
  final expiryPattern = RegExp(r'^[0-9]{4}-[0-9]{2}-[0-9]{2}$');
  for (final (index, row) in records.skip(1).indexed) {
    final rowNumber = index + 2;
    if (row.length != 3) {
      throw FormatException(
        '${copy('Use three columns in each stock row.')} (${copy('Row')} $rowNumber)',
      );
    }
    final [barcode, quantityText, expiry] = row
        .map((cell) => cell.trim())
        .toList();
    final quantity = int.tryParse(quantityText);
    final expiryDate = DateTime.tryParse(expiry);
    if (!barcodePattern.hasMatch(barcode) ||
        !barcodes.add(barcode) ||
        quantity == null ||
        !RegExp(r'^[0-9]{1,6}$').hasMatch(quantityText) ||
        quantity < 1 ||
        (expiry.isNotEmpty &&
            (!expiryPattern.hasMatch(expiry) ||
                expiryDate == null ||
                _isoDay(expiryDate) != expiry))) {
      throw FormatException(
        '${copy('Check the barcode, quantity and expiry date. Use each barcode once.')} (${copy('Row')} $rowNumber)',
      );
    }
    rows.add({
      'barcode': barcode,
      'quantity': quantity,
      if (expiry.isNotEmpty) 'expiry_date': expiry,
    });
  }
  return rows;
}
