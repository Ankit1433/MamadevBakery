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
                itemBuilder:
                    (context, index) =>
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
