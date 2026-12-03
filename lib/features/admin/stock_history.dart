part of 'admin.dart';

final _stockHistoryProvider = FutureProvider.autoDispose
    .family<List<InventoryMovement>, String>(
      (ref, productId) =>
          ref.watch(repositoryProvider).inventoryMovements(productId),
    );

class _StockHistory extends ConsumerWidget {
  const _StockHistory({required this.product, required this.copy});

  final Product product;
  final _Copy copy;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final history = _stockHistoryProvider(product.id);
    return AlertDialog(
      title: Text('${copy('Stock history')} · ${product.name}'),
      content: SizedBox(
        width: 480,
        child: _Read(
          copy: copy,
          value: ref.watch(history),
          retry: () => ref.invalidate(history),
          builder: (movements) {
            if (movements.isEmpty) {
              return _Empty(
                copy('No stock movements yet.'),
                icon: Icons.history,
              );
            }
            final newestFirst = [...movements]
              ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
            return ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * 0.55,
              ),
              child: ListView.separated(
                itemCount: newestFirst.length,
                shrinkWrap: true,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (context, index) =>
                    _MovementTile(movement: newestFirst[index], copy: copy),
              ),
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(copy('Close')),
        ),
      ],
    );
  }
}

class _MovementTile extends StatelessWidget {
  const _MovementTile({required this.movement, required this.copy});

  final InventoryMovement movement;
  final _Copy copy;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final delta = movement.delta;
    final expiry = movement.expiresAt;
    final kind = copy(switch (movement.kind) {
      'adjustment' => 'Stock adjustment',
      'sale' => 'Stock sold',
      'restore' => 'Stock restored',
      _ => movement.kind,
    });
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(kind, style: Theme.of(context).textTheme.titleSmall),
                Text(
                  movement.kind == 'adjustment'
                      ? movement.reason
                      : copy(movement.reason),
                ),
                Text(_dateTimeLabel(movement.createdAt)),
                if (expiry != null)
                  Text('${copy('Batch expiry date')} · ${_dateLabel(expiry)}'),
                if (movement.orderId.isNotEmpty)
                  Text('${copy('Order')} ${_orderNumber(movement.orderId)}'),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Text(
            delta > 0 ? '+$delta' : '$delta',
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
              color: delta > 0 ? colorScheme.primary : colorScheme.error,
            ),
          ),
        ],
      ),
    );
  }
}

final _stockBatchProvider = FutureProvider.autoDispose
    .family<List<_OpsRow>, String>((ref, productId) async {
      final client = ref.watch(connectedClientProvider);
      if (client == null) return [];
      return _opsRows(
        await client.rpc(
          'list_shop_inventory_batches',
          params: {'p_product_id': productId},
        ),
      );
    });

final _stockCountsProvider = FutureProvider.autoDispose
    .family<List<_OpsRow>?, String>((ref, productId) async {
      final client = ref.watch(connectedClientProvider);
      if (client == null) return null;
      try {
        return _opsRows(
          await client.rpc(
            'list_shop_stock_counts',
            params: {'p_product_id': productId},
          ),
        );
      } on PostgrestException catch (error) {
        if (error.code == 'PGRST202' || error.code == '42883') return null;
        rethrow;
      }
    });

class _StockBatches extends ConsumerWidget {
  const _StockBatches({required this.product, required this.copy});

  final Product product;
  final _Copy copy;

  Future<void> _disposeBatch(
    BuildContext context,
    WidgetRef ref,
    _OpsRow batch,
  ) async {
    final client = ref.read(connectedClientProvider);
    if (client == null) return;
    final saved = await _showAdminDialog<bool>(
      context: context,
      builder: (_) => _StockDisposalForm(
        batch: batch,
        copy: copy,
        save: (values) async {
          await client.rpc('discard_shop_inventory', params: values);
        },
      ),
    );
    if (saved == true && context.mounted) {
      ref.invalidate(_stockBatchProvider(product.id));
      ref.invalidate(_stockHistoryProvider(product.id));
      _refreshProducts(ref);
    }
  }

  Future<void> _countBatch(
    BuildContext context,
    WidgetRef ref,
    _OpsRow batch,
  ) async {
    final client = ref.read(connectedClientProvider);
    if (client == null) return;
    final saved = await _showAdminDialog<bool>(
      context: context,
      builder: (_) => _StockCountForm(
        copy: copy,
        batch: batch,
        save: (values) async {
          await client.rpc('submit_shop_stock_count', params: values);
        },
      ),
    );
    if (saved == true && context.mounted) {
      ref.invalidate(_stockCountsProvider(product.id));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = _stockBatchProvider(product.id);
    final supportsCounts =
        ref.watch(_stockCountsProvider(product.id)).valueOrNull != null;
    return AlertDialog(
      title: Text('${copy('Stock batches')} · ${product.name}'),
      content: SizedBox(
        width: 480,
        child: _Read(
          copy: copy,
          value: ref.watch(provider),
          retry: () => ref.invalidate(provider),
          builder: (batches) {
            if (batches.isEmpty) return _Empty(copy('No stock batches.'));
            return ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * 0.55,
              ),
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: batches.length,
                separatorBuilder: (_, _) => const Divider(height: 1),
                itemBuilder: (context, index) {
                  final batch = batches[index];
                  return ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      '${copy('Batch')} ${_orderNumber(batch['batch_id'] as String)} · '
                      '${copy('Units')} ${_opsInt(batch, 'quantity')}',
                    ),
                    subtitle: Text(
                      [
                        if (batch['invoice_number'] != null)
                          '${copy('Invoice number')} ${batch['invoice_number']}',
                        if (batch['expires_at'] case final String expiry)
                          '${copy(batch['expired'] == true ? 'Expired' : 'Batch expiry date')} '
                              '${_dateLabel(DateTime.parse(expiry))}',
                      ].join(' · '),
                    ),
                    trailing: Wrap(
                      children: [
                        if (supportsCounts)
                          IconButton(
                            tooltip: copy('Submit physical count'),
                            onPressed: () => _countBatch(context, ref, batch),
                            icon: const Icon(Icons.fact_check_outlined),
                          ),
                        IconButton(
                          tooltip: copy('Discard stock'),
                          onPressed: () => _disposeBatch(context, ref, batch),
                          icon: const Icon(Icons.remove_circle_outline),
                        ),
                      ],
                    ),
                  );
                },
              ),
            );
          },
        ),
      ),
      actions: [
        if (supportsCounts)
          TextButton(
            onPressed: () => _showAdminDialog<void>(
              context: context,
              builder: (_) => _StockCountReview(copy: copy, product: product),
            ),
            child: Text(copy('Review counts')),
          ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(copy('Close')),
        ),
      ],
    );
  }
}

class _StockCountForm extends StatefulWidget {
  const _StockCountForm({
    required this.copy,
    required this.batch,
    required this.save,
  });

  final _Copy copy;
  final _OpsRow batch;
  final Future<void> Function(_OpsRow) save;

  @override
  State<_StockCountForm> createState() => _StockCountFormState();
}

class _StockCountFormState extends State<_StockCountForm> {
  final _units = TextEditingController();
  final _note = TextEditingController();
  final _id = _OperationRequestId();

  @override
  void dispose() {
    _units.dispose();
    _note.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final copy = widget.copy;
    final expected = _opsInt(widget.batch, 'quantity');
    return _AdminForm(
      title: copy('Submit physical count'),
      copy: copy,
      fields: [
        Text('${copy('Units in this batch')} $expected'),
        TextFormField(
          controller: _units,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(labelText: copy('Counted units')),
          validator: (value) {
            final count = int.tryParse(value?.trim() ?? '');
            if (count == null || count < 0 || count > 1000000) {
              return copy('Enter a non-negative whole number.');
            }
            return null;
          },
        ),
        _input(_note, copy, 'Notes', required: true),
      ],
      onSave: () {
        final data = <String, Object?>{
          'p_batch_id': widget.batch['batch_id'],
          'p_expected': expected,
          'p_counted': int.parse(_units.text.trim()),
          'p_note': _note.text.trim(),
        };
        return widget.save({...data, 'p_id': _id.forData(data)});
      },
    );
  }
}

class _StockCountReview extends ConsumerWidget {
  const _StockCountReview({required this.copy, required this.product});

  final _Copy copy;
  final Product product;

  Future<void> _review(
    BuildContext context,
    WidgetRef ref,
    _OpsRow count,
    String decision,
  ) async {
    final client = ref.read(connectedClientProvider);
    if (client == null) return;
    final saved = await _perform(context, () async {
      await client.rpc(
        'review_shop_stock_count',
        params: {'p_id': count['id'], 'p_decision': decision},
      );
    });
    if (saved && context.mounted) {
      ref.invalidate(_stockCountsProvider(product.id));
      ref.invalidate(_stockBatchProvider(product.id));
      ref.invalidate(_stockHistoryProvider(product.id));
      ref.invalidate(_valuationSnapshot);
      _refreshProducts(ref);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final provider = _stockCountsProvider(product.id);
    return AlertDialog(
      title: Text(copy('Review counts')),
      content: SizedBox(
        width: 480,
        child: _Read(
          value: ref.watch(provider),
          retry: () => ref.invalidate(provider),
          copy: copy,
          builder: (counts) {
            if (counts == null || counts.isEmpty) {
              return _Empty(copy('No physical counts yet.'));
            }
            return SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final count in counts)
                    ExpansionTile(
                      tilePadding: EdgeInsets.zero,
                      title: Text(
                        '${copy('Batch')} ${_orderNumber(count['batch_id'] as String)}',
                      ),
                      subtitle: Text(
                        '${copy('Counted units')} ${count['counted']} / ${count['expected']} · ${copy(count['decision'] as String)}',
                      ),
                      expandedCrossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(count['note'] as String),
                        if (count['decision'] == 'pending')
                          Wrap(
                            spacing: 8,
                            children: [
                              if (count['submitted_by_me'] != true)
                                FilledButton.tonal(
                                  onPressed: () =>
                                      _review(context, ref, count, 'approved'),
                                  child: Text(copy('Approve count')),
                                ),
                              TextButton(
                                onPressed: () =>
                                    _review(context, ref, count, 'rejected'),
                                child: Text(copy('Reject count')),
                              ),
                            ],
                          ),
                      ],
                    ),
                ],
              ),
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(copy('Close')),
        ),
      ],
    );
  }
}

class _StockDisposalForm extends StatefulWidget {
  const _StockDisposalForm({
    required this.batch,
    required this.copy,
    required this.save,
  });

  final _OpsRow batch;
  final _Copy copy;
  final Future<void> Function(_OpsRow) save;

  @override
  State<_StockDisposalForm> createState() => _StockDisposalFormState();
}

class _StockDisposalFormState extends State<_StockDisposalForm> {
  final _quantity = TextEditingController(text: '1');
  final _notes = TextEditingController();
  final _request = _OperationRequestId();
  late String _reason = widget.batch['expired'] == true ? 'expired' : 'damaged';

  @override
  void dispose() {
    _quantity.dispose();
    _notes.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final copy = widget.copy;
    final available = _opsInt(widget.batch, 'quantity');
    return _AdminForm(
      title: copy('Discard stock'),
      copy: copy,
      saveLabel: 'Discard stock',
      fields: [
        Text('${copy('Units in this batch')} $available'),
        TextFormField(
          controller: _quantity,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(labelText: copy('Quantity')),
          validator: (value) {
            final units = int.tryParse(value?.trim() ?? '') ?? 0;
            return units < 1 || units > available || units > 1000000
                ? copy('Enter a valid quantity from this batch.')
                : null;
          },
        ),
        DropdownButtonFormField<String>(
          initialValue: _reason,
          decoration: InputDecoration(labelText: copy('Reason')),
          items: [
            DropdownMenuItem(value: 'damaged', child: Text(copy('Damaged'))),
            if (widget.batch['expired'] == true)
              DropdownMenuItem(value: 'expired', child: Text(copy('Expired'))),
          ],
          onChanged: (value) {
            if (value != null) setState(() => _reason = value);
          },
        ),
        TextFormField(
          controller: _notes,
          maxLength: 150,
          decoration: InputDecoration(labelText: copy('Notes')),
        ),
      ],
      onSave: () {
        final values = <String, Object?>{
          'p_batch_id': widget.batch['batch_id'],
          'p_quantity': int.parse(_quantity.text.trim()),
          'p_reason': _reason,
          'p_note': _notes.text.trim(),
        };
        return widget.save({
          ...values,
          'p_request_id': _request.forData(values),
        });
      },
    );
  }
}
