part of 'admin.dart';

enum _OrderFilter {
  all('All'),
  pending('Pending'),
  complete('Completed'),
  cancelled('Cancelled');

  const _OrderFilter(this.label);
  final String label;

  bool matches(BakeryOrder order) => switch (this) {
    all => true,
    pending => _isOpen(order),
    complete => _isSale(order),
    cancelled =>
      order.status == OrderStatus.cancelled ||
          order.status == OrderStatus.refunded,
  };
}

class _Orders extends ConsumerStatefulWidget {
  const _Orders({
    required this.copy,
    required this.onlineRefundAction,
    this.startPending = false,
  });
  final Widget Function(BakeryOrder order)? onlineRefundAction;
  final _Copy copy;
  final bool startPending;

  @override
  ConsumerState<_Orders> createState() => _OrdersState();
}

class _OrdersState extends ConsumerState<_Orders> {
  late _OrderFilter _filter = widget.startPending
      ? _OrderFilter.pending
      : _OrderFilter.all;
  String _query = '';
  int _visible = 35;

  @override
  Widget build(BuildContext context) {
    final copy = widget.copy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Heading(
          title: copy('Orders'),
          subtitle: copy('Review and fulfill customer orders.'),
        ),
        TextField(
          onChanged: (value) =>
              setState(() => _query = value.trim().toLowerCase()),
          decoration: InputDecoration(
            hintText: copy('Search orders'),
            prefixIcon: const Icon(Icons.search),
          ),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          children: [
            for (final filter in _OrderFilter.values)
              ChoiceChip(
                label: Text(copy(filter.label)),
                selected: _filter == filter,
                onSelected: (_) => setState(() => _filter = filter),
              ),
          ],
        ),
        const SizedBox(height: 12),
        _Read(
          value: ref.watch(adminOrdersProvider),
          retry: () => ref.invalidate(adminOrdersProvider),
          copy: copy,
          builder: (orders) {
            final shown =
                orders
                    .where(
                      (order) =>
                          _filter.matches(order) &&
                          '${_orderNumber(order.id)} ${order.id} ${order.customer} ${order.phone} ${order.address}'
                              .toLowerCase()
                              .contains(_query),
                    )
                    .toList()
                  ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
            if (shown.isEmpty) {
              return _Panel(child: _Empty(copy('No orders match.')));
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
                    _OrderTile(
                      order: shown[index],
                      copy: copy,
                      onTap: () => _showOrder(
                        context,
                        shown[index],
                        copy,
                        widget.onlineRefundAction,
                      ),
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

class _OrderTile extends StatelessWidget {
  const _OrderTile({
    required this.order,
    required this.copy,
    required this.onTap,
  });

  final BakeryOrder order;
  final _Copy copy;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final textTheme = Theme.of(context).textTheme;
    return InkWell(
      key: ValueKey('admin-order-${order.id}'),
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 3),
        child: Row(
          children: [
            Icon(switch (order.fulfillment) {
              Fulfillment.pickup => Icons.shopping_bag_outlined,
              Fulfillment.counter => Icons.point_of_sale_outlined,
              _ => Icons.local_shipping_outlined,
            }, color: Theme.of(context).colorScheme.primary),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(_orderNumber(order.id), style: textTheme.titleSmall),
                  Text(
                    [
                      if (order.customer.isNotEmpty) order.customer,
                      _relationLabel(order.fulfillment, copy),
                    ].join(' · '),
                    style: textTheme.bodySmall,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(copy(order.status.label), style: textTheme.labelSmall),
                ],
              ),
            ),
            const SizedBox(width: 6),
            Text(money(order.quote.total), style: textTheme.titleSmall),
            const SizedBox(width: 5),
            const Icon(Icons.chevron_right, size: 19),
          ],
        ),
      ),
    );
  }
}

Future<void> _showOrder(
  BuildContext context,
  BakeryOrder order,
  _Copy copy,
  Widget Function(BakeryOrder order)? onlineRefundAction,
) => _showAdminDialog<void>(
  context: context,
  builder: (_) => _OrderDialog(
    initial: order,
    copy: copy,
    onlineRefundAction: onlineRefundAction,
  ),
);

class _OrderDialog extends ConsumerStatefulWidget {
  const _OrderDialog({
    required this.initial,
    required this.copy,
    required this.onlineRefundAction,
  });
  final Widget Function(BakeryOrder order)? onlineRefundAction;

  final BakeryOrder initial;
  final _Copy copy;

  @override
  ConsumerState<_OrderDialog> createState() => _OrderDialogState();
}

class _OrderDialogState extends ConsumerState<_OrderDialog> {
  bool _busy = false;

  Future<void> _action(
    Future<void> Function() execute, {
    String? title,
    String? confirmation,
  }) async {
    if (_busy) return;
    if (confirmation != null) {
      final confirmed = await _showAdminDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title!),
          content: Text(confirmation),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(widget.copy('Cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(title),
            ),
          ],
        ),
      );
      if (confirmed != true || !mounted || _busy) return;
    }
    setState(() => _busy = true);
    await _perform(context, execute, success: widget.copy('Saved.'));
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _counterReturn(BakeryOrder order) async {
    if (_busy) return;
    final reason = await _showAdminDialog<String>(
      context: context,
      builder: (_) => _CounterReturnDialog(order: order, copy: widget.copy),
    );
    if (reason == null || !mounted) return;
    await _action(() async {
      final client = ref.read(connectedClientProvider);
      if (client == null) {
        throw const BakeryException('Reconnect to record the return.');
      }
      await client.rpc(
        'record_counter_return',
        params: {'p_order_id': order.id, 'p_reason': reason},
      );
      if (mounted) {
        ref.invalidate(adminOrdersProvider);
        ref.invalidate(_creditNote(order.id));
      }
    });
  }

  String _actionLabel(OrderStatus status) => widget.copy(switch (status) {
    OrderStatus.confirmed => 'Accept order',
    OrderStatus.cancelled => 'Cancel order',
    OrderStatus.refunded => 'Record refund',
    _ => status.label,
  });

  @override
  Widget build(BuildContext context) {
    final copy = widget.copy;
    final orders = ref.watch(adminOrdersProvider).valueOrNull;
    final order =
        orders?.where((order) => order.id == widget.initial.id).firstOrNull ??
        widget.initial;
    final repository = ref.read(repositoryProvider);
    final theme = Theme.of(context);
    final isDelivery =
        order.fulfillment == Fulfillment.delivery ||
        order.fulfillment == Fulfillment.society;
    final onlinePayment =
        order.fulfillment != Fulfillment.counter &&
        order.payment != PaymentMethod.cash;
    final awaitingCapture = onlinePayment && !order.paid;
    final onlineRefund =
        onlinePayment &&
            order.paid &&
            (order.status == OrderStatus.delivered ||
                order.status == OrderStatus.cancelled)
        ? widget.onlineRefundAction?.call(order)
        : null;
    final allowDelivery = isDelivery && _isOpen(order) && !awaitingCapture;
    final allowPayment =
        order.payment == PaymentMethod.cash &&
        !order.paid &&
        order.status != OrderStatus.cancelled &&
        order.status != OrderStatus.refunded;
    final advancedCounter =
        advancedPosBuild &&
        order.fulfillment == Fulfillment.counter &&
        ref.watch(_advancedPosEnabled).valueOrNull == true;
    final retailCounter =
        order.fulfillment == Fulfillment.counter &&
        ref.watch(_retailCounterEnabled).valueOrNull == true;
    final allowCounterReturn =
        advancedCounter &&
        !retailCounter &&
        order.paid &&
        order.status == OrderStatus.delivered;
    final statusActions = nextOrderStatuses(order).where(
      (status) =>
          (!awaitingCapture || status == OrderStatus.cancelled) &&
          (!(onlinePayment || allowCounterReturn || retailCounter) ||
              status != OrderStatus.refunded),
    );
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        scrollable: true,
        title: Text(_orderNumber(order.id)),
        content: SizedBox(
          width: 500,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '${copy(order.status.label)} · ${_relationLabel(order.fulfillment, copy)}',
                style: theme.textTheme.titleSmall,
              ),
              const SizedBox(height: 6),
              Text(_dateTimeLabel(order.createdAt)),
              for (final field in [
                order.customer,
                order.phone,
                order.address,
                order.slot,
                order.instructions,
              ])
                if (field.isNotEmpty) Text(field),
              if (order.rider.isNotEmpty)
                Text('${copy('Delivery rider')}  ${order.rider}'),
              if (order.courierReference.isNotEmpty)
                Text('${copy('Courier reference')}  ${order.courierReference}'),
              if (isDelivery) _DeliveryCostEditor(order: order, copy: copy),
              const Divider(height: 26),
              for (final line in order.lines)
                _AmountRow('${line.quantity} × ${line.name}', line.total),
              const SizedBox(height: 8),
              _AmountRow(copy('Subtotal'), order.quote.subtotal),
              if (order.quote.delivery > 0)
                _AmountRow(copy('Delivery'), order.quote.delivery),
              if (order.quote.discount > 0)
                _AmountRow(copy('Discount'), -order.quote.discount),
              _AmountRow(copy('Order total'), order.quote.total, strong: true),
              const SizedBox(height: 10),
              Text(
                '${copy(order.payment.label)} · ${_paymentLabel(order, copy)}',
              ),
              if (statusActions.isNotEmpty ||
                  allowDelivery ||
                  allowPayment ||
                  onlineRefund != null ||
                  allowCounterReturn) ...[
                const Divider(height: 24),
                _PanelTitle(copy('Actions')),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final status in statusActions)
                      OutlinedButton(
                        key: ValueKey('admin-status-${status.name}'),
                        onPressed: _busy
                            ? null
                            : () => _action(
                                () async {
                                  await repository.updateOrder(
                                    order.id,
                                    status,
                                  );
                                  if (mounted &&
                                      status == OrderStatus.cancelled) {
                                    _refreshProducts(ref);
                                  }
                                },
                                title: _actionLabel(status),
                                confirmation: switch (status) {
                                  OrderStatus.cancelled => copy(
                                    'Cancel this order and restore the stock.',
                                  ),
                                  OrderStatus.refunded => copy(
                                    'Record a refund after returning the money to the customer.',
                                  ),
                                  _ => null,
                                },
                              ),
                        child: Text(_actionLabel(status)),
                      ),
                    if (onlineRefund != null) onlineRefund,
                    if (allowCounterReturn)
                      OutlinedButton(
                        onPressed: _busy ? null : () => _counterReturn(order),
                        child: Text(copy('Record counter return')),
                      ),
                    if (allowPayment)
                      OutlinedButton(
                        onPressed: _busy
                            ? null
                            : () => _action(
                                () => repository.markPaid(order.id),
                                title: copy('Confirm payment'),
                                confirmation: copy(
                                  'Confirm that the payment was received.',
                                ),
                              ),
                        child: Text(copy('Mark as paid')),
                      ),
                    if (allowDelivery)
                      OutlinedButton(
                        onPressed: _busy
                            ? null
                            : () => _showAdminDialog<bool>(
                                context: context,
                                builder: (_) => _DispatchEditor(
                                  order: order,
                                  copy: copy,
                                  onSave: (rider, reference) =>
                                      repository.assignDelivery(
                                        order.id,
                                        rider,
                                        reference,
                                      ),
                                ),
                              ),
                        child: Text(
                          copy(
                            order.rider.isEmpty
                                ? 'Assign delivery'
                                : 'Update delivery',
                          ),
                        ),
                      ),
                  ],
                ),
              ],
              if (retailCounter) ...[
                const Divider(height: 25),
                _RetailReturns(order: order, copy: copy),
              ],
              if (order.history.isNotEmpty) ...[
                const Divider(height: 25),
                _PanelTitle(copy('Status history')),
                for (final event in order.history)
                  Padding(
                    padding: const EdgeInsets.only(top: 5),
                    child: Text(
                      '${copy(event.status.label)} · ${_dateTimeLabel(event.at)}',
                    ),
                  ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _busy
                ? null
                : () => _perform(
                    context,
                    () => Clipboard.setData(
                      ClipboardData(
                        text: _orderSummary(
                          order,
                          copy,
                          storeName: ref.read(storeNameProvider),
                        ),
                      ),
                    ),
                    success: copy('Order summary copied.'),
                  ),
            child: Text(copy('Copy order summary')),
          ),
          _ReceiptButton(order: order, copy: copy, enabled: !_busy),
          if ((advancedCounter || retailCounter) && !_busy)
            _CounterPdfMenu(order: order, copy: copy),
          if (retailCounter && !_busy)
            _RetailInvoiceButton(orderId: order.id, copy: copy),
          if (advancedCounter && order.status == OrderStatus.refunded && !_busy)
            _CounterCreditNoteButton(id: order.id, copy: copy),
          FilledButton(
            onPressed: _busy ? null : () => Navigator.pop(context),
            child: Text(copy('Close')),
          ),
        ],
      ),
    );
  }
}

class _DispatchEditor extends StatefulWidget {
  const _DispatchEditor({
    required this.order,
    required this.copy,
    required this.onSave,
  });
  final BakeryOrder order;
  final _Copy copy;
  final Future<void> Function(String, String) onSave;

  @override
  State<_DispatchEditor> createState() => _DispatchEditorState();
}

class _DispatchEditorState extends State<_DispatchEditor> {
  late final _rider = TextEditingController(text: widget.order.rider);
  late final _reference = TextEditingController(
    text: widget.order.courierReference,
  );

  @override
  void dispose() {
    _rider.dispose();
    _reference.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _AdminForm(
    copy: widget.copy,
    title: widget.copy('Assign delivery'),
    onSave: () {
      if (_rider.text.trim().isEmpty && _reference.text.trim().isEmpty) {
        throw BakeryException(
          widget.copy('Enter a rider or courier reference.'),
        );
      }
      return widget.onSave(_rider.text.trim(), _reference.text.trim());
    },
    fields: [
      _input(_rider, widget.copy, 'Delivery rider'),
      _input(_reference, widget.copy, 'Courier reference'),
    ],
  );
}

class _AmountRow extends StatelessWidget {
  const _AmountRow(this.label, this.amount, {this.strong = false});
  final String label;
  final int amount;
  final bool strong;

  @override
  Widget build(BuildContext context) {
    final style = strong
        ? Theme.of(
            context,
          ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)
        : Theme.of(context).textTheme.bodyMedium;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Expanded(child: Text(label, style: style)),
          const SizedBox(width: 8),
          Text(money(amount), style: style),
        ],
      ),
    );
  }
}

String _paymentLabel(BakeryOrder order, _Copy copy) => copy(
  order.status == OrderStatus.refunded
      ? 'Refunded'
      : order.paid
      ? 'Paid'
      : order.status == OrderStatus.cancelled
      ? 'Cancelled'
      : 'Payment due',
);

String _orderSummary(
  BakeryOrder order,
  _Copy copy, {
  required String storeName,
}) => [
  storeName,
  '${_orderNumber(order.id)} · ${_dateTimeLabel(order.createdAt)}',
  _relationLabel(order.fulfillment, copy),
  copy(order.status.label),
  if (order.customer.isNotEmpty) order.customer,
  if (order.phone.isNotEmpty) order.phone,
  if (order.address.isNotEmpty) order.address,
  for (final line in order.lines)
    '${line.quantity} × ${line.name}  ${money(line.total)}',
  if (order.quote.delivery > 0)
    '${copy('Delivery')}  ${money(order.quote.delivery)}',
  if (order.quote.discount > 0)
    '${copy('Discount')}  ${money(-order.quote.discount)}',
  '${copy('Total')}  ${money(order.quote.total)}',
  '${copy(order.payment.label)} · ${_paymentLabel(order, copy)}',
].join('\n');
