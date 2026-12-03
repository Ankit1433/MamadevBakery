part of 'admin.dart';

class _Dashboard extends ConsumerWidget {
  const _Dashboard({
    required this.copy,
    required this.onSelect,
    required this.onlineRefundAction,
  });
  final Widget Function(BakeryOrder order)? onlineRefundAction;

  final _Copy copy;
  final ValueChanged<_Section> onSelect;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final current = DateTime.now();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Heading(
          title: copy('Today at the bakery'),
          subtitle:
              '${_dateLabel(current)} · ${ref.watch(storeAddressProvider)}',
        ),
        _Read(
          value: ref.watch(adminOrdersProvider),
          retry: () => ref.invalidate(adminOrdersProvider),
          copy: copy,
          builder: (orders) {
            final today = _storeDay(current);
            final todayOrders = orders
                .where((order) => _storeDay(order.createdAt) == today)
                .toList();
            final sales = orders
                .where(
                  (order) =>
                      _isSale(order) && _storeDay(_completedAt(order)) == today,
                )
                .toList();
            final summary = _SalesTotals(sales);
            final latest =
                orders
                    .where((order) => order.fulfillment != Fulfillment.counter)
                    .toList()
                  ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _MetricGrid(
                  values: [
                    (
                      copy('Today’s revenue'),
                      money(summary.revenue),
                      Icons.currency_rupee,
                      const Color(0xFFF9DCCA),
                    ),
                    (
                      copy('Today’s orders'),
                      todayOrders.length.toString(),
                      Icons.receipt_long_outlined,
                      const Color(0xFFF3E4CB),
                    ),
                    (
                      copy('Pending orders'),
                      orders.where(_isOpen).length.toString(),
                      Icons.schedule,
                      const Color(0xFFF7E0BC),
                    ),
                    (
                      copy('Completed orders'),
                      sales.length.toString(),
                      Icons.task_alt,
                      const Color(0xFFDDE9D9),
                    ),
                    (
                      copy('Estimated gross profit'),
                      money(summary.grossProfit),
                      Icons.trending_up,
                      const Color(0xFFE8DFF0),
                    ),
                  ],
                ),
                const SizedBox(height: 18),
                _TwoPanels(
                  leftWeight: 3,
                  rightWeight: 2,
                  left: _WeeklyChart(orders: orders, today: today, copy: copy),
                  right: _BestSellers(
                    sales: orders.where(
                      (order) =>
                          _isSale(order) &&
                          !_storeDay(
                            _completedAt(order),
                          ).isBefore(today.subtract(const Duration(days: 6))),
                    ),
                    copy: copy,
                  ),
                ),
                const SizedBox(height: 18),
                _TwoPanels(
                  leftWeight: 3,
                  rightWeight: 2,
                  left: _Panel(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(child: _PanelTitle(copy('Latest orders'))),
                            Flexible(
                              child: Align(
                                alignment: AlignmentDirectional.centerEnd,
                                child: TextButton(
                                  onPressed: () => onSelect(_Section.orders),
                                  child: Text(copy('View orders')),
                                ),
                              ),
                            ),
                          ],
                        ),
                        if (latest.isEmpty) _Empty(copy('No orders yet.')),
                        for (final order in latest.take(5))
                          _OrderTile(
                            order: order,
                            copy: copy,
                            onTap: () => _showOrder(
                              context,
                              order,
                              copy,
                              onlineRefundAction,
                            ),
                          ),
                      ],
                    ),
                  ),
                  right: _StockAlerts(
                    copy: copy,
                    today: today,
                    onTap: () => onSelect(_Section.inventory),
                  ),
                ),
              ],
            );
          },
        ),
      ],
    );
  }
}

class _MetricGrid extends StatelessWidget {
  const _MetricGrid({required this.values});

  final List<(String, String, IconData, Color)> values;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      const gap = 12.0;
      final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
      final minimumColumnWidth = 150 * math.max(1.0, textScale);
      final maxColumns = math.max(
        1,
        ((constraints.maxWidth + gap) / minimumColumnWidth).floor(),
      );
      final columns = math.min(values.length, maxColumns);
      final width = (constraints.maxWidth - gap * (columns - 1)) / columns;
      return Wrap(
        spacing: gap,
        runSpacing: gap,
        children: [
          for (final (title, value, icon, color) in values)
            SizedBox(
              width: width,
              child: _Panel(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: color,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Icon(
                        icon,
                        size: 19,
                        color: BakeryColors.chocolate,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(title, style: Theme.of(context).textTheme.bodySmall),
                    const SizedBox(height: 3),
                    Text(
                      value,
                      style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      );
    },
  );
}

class _TwoPanels extends StatelessWidget {
  const _TwoPanels({
    required this.left,
    required this.right,
    this.leftWeight = 1,
    this.rightWeight = 1,
  });

  final Widget left;
  final Widget right;
  final int leftWeight, rightWeight;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => constraints.maxWidth >= 690
        ? Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(flex: leftWeight, child: left),
              const SizedBox(width: 16),
              Expanded(flex: rightWeight, child: right),
            ],
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [left, const SizedBox(height: 16), right],
          ),
  );
}

class _PanelTitle extends StatelessWidget {
  const _PanelTitle(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: Theme.of(
      context,
    ).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
  );
}

class _WeeklyChart extends StatelessWidget {
  const _WeeklyChart({
    required this.orders,
    required this.today,
    required this.copy,
  });
  final List<BakeryOrder> orders;
  final DateTime today;
  final _Copy copy;

  @override
  Widget build(BuildContext context) {
    final dates = List.generate(
      7,
      (index) => today.subtract(Duration(days: 6 - index)),
    );
    final week = {for (final date in dates) date: (online: 0, counter: 0)};
    for (final order in orders.where(_isSale)) {
      final day = _storeDay(_completedAt(order));
      final sales = week[day];
      if (sales == null) continue;
      week[day] = order.fulfillment == Fulfillment.counter
          ? (online: sales.online, counter: sales.counter + order.quote.total)
          : (online: sales.online + order.quote.total, counter: sales.counter);
    }
    final chartMaximum = week.values.fold(
      0,
      (max, value) => math.max(max, value.online + value.counter),
    );
    final onlineTotal = week.values.fold(
      0,
      (total, value) => total + value.online,
    );
    final counterTotal = week.values.fold(
      0,
      (total, value) => total + value.counter,
    );
    final days = copy.gujarati
        ? const ['સોમ', 'મંગળ', 'બુધ', 'ગુરુ', 'શુક્ર', 'શનિ', 'રવિ']
        : const ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    return _Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _PanelTitle(copy('Sales this week')),
          const SizedBox(height: 10),
          Wrap(
            spacing: 14,
            runSpacing: 5,
            children: [
              _ChartLegend(
                color: const Color(0xFFCF6447),
                label: '${copy('Online sales')}  ${money(onlineTotal)}',
              ),
              _ChartLegend(
                color: const Color(0xFFC79765),
                label: '${copy('Counter sales')}  ${money(counterTotal)}',
              ),
            ],
          ),
          const SizedBox(height: 16),
          if (chartMaximum == 0)
            _Empty(
              copy('No completed sales in this period.'),
              icon: Icons.bar_chart,
            )
          else
            Row(
              children: [
                for (final entry in week.entries)
                  Expanded(
                    child: Tooltip(
                      message:
                          '${_dateLabel(entry.key)} · ${money(entry.value.online + entry.value.counter)}',
                      child: Semantics(
                        label:
                            '${days[entry.key.weekday - 1]} ${money(entry.value.online + entry.value.counter)}',
                        child: ExcludeSemantics(
                          child: Column(
                            children: [
                              SizedBox(
                                height: 94,
                                width: 20,
                                child: Column(
                                  mainAxisAlignment: MainAxisAlignment.end,
                                  children: [
                                    Container(
                                      height:
                                          entry.value.counter /
                                          chartMaximum *
                                          88,
                                      color: const Color(0xFFC79765),
                                    ),
                                    Container(
                                      height:
                                          entry.value.online /
                                          chartMaximum *
                                          88,
                                      color: const Color(0xFFCF6447),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 6),
                              Text(
                                days[entry.key.weekday - 1],
                                style: Theme.of(context).textTheme.labelSmall,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

class _ChartLegend extends StatelessWidget {
  const _ChartLegend({required this.color, required this.label});
  final Color color;
  final String label;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      DecoratedBox(
        decoration: BoxDecoration(shape: BoxShape.circle, color: color),
        child: const SizedBox.square(dimension: 9),
      ),
      const SizedBox(width: 6),
      Flexible(
        child: Text(label, style: Theme.of(context).textTheme.bodySmall),
      ),
    ],
  );
}

class _BestSellers extends StatelessWidget {
  const _BestSellers({required this.sales, required this.copy});
  final Iterable<BakeryOrder> sales;
  final _Copy copy;

  @override
  Widget build(BuildContext context) {
    final products = _ProductSales.from(sales).toList()
      ..sort((left, right) => right.quantity.compareTo(left.quantity));
    return _Panel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _PanelTitle(copy('Best sellers')),
          if (products.isEmpty)
            _Empty(copy('No completed sales in this period.')),
          for (final product in products.take(4))
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text(product.name),
              trailing: Text(
                '${product.quantity} ${copy('Units').toLowerCase()}',
              ),
            ),
        ],
      ),
    );
  }
}

class _StockAlerts extends ConsumerWidget {
  const _StockAlerts({
    required this.copy,
    required this.today,
    required this.onTap,
  });
  final _Copy copy;
  final DateTime today;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) => _Read(
    value: ref.watch(adminProductsProvider),
    retry: () => ref.invalidate(adminProductsProvider),
    copy: copy,
    builder: (products) {
      final expiryDays =
          ref.watch(storefrontProvider).valueOrNull?.expiryAlertDays ?? 7;
      final active = products.where((product) => product.active);
      final low = active.where((p) => p.stock <= p.lowStock).toList()
        ..sort((a, b) => a.stock.compareTo(b.stock));
      final expiry =
          active
              .where(
                (p) =>
                    p.expiresAt != null &&
                    !_storeDay(
                      p.expiresAt!,
                    ).isAfter(today.add(Duration(days: expiryDays))),
              )
              .toList()
            ..sort((a, b) => a.expiresAt!.compareTo(b.expiresAt!));
      final now = DateTime.now();
      final expired = expiry.where(
        (product) => !product.expiresAt!.isAfter(now),
      );
      final soon = expiry.where((product) => product.expiresAt!.isAfter(now));
      return _Panel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _PanelTitle(copy('Low stock')),
            if (low.isEmpty) Text(copy('No stock alerts.')),
            for (final product in low.take(4))
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(product.name),
                trailing: Text('${product.stock}'),
                onTap: onTap,
              ),
            const SizedBox(height: 14),
            _PanelTitle(copy('Expiring stock')),
            if (soon.isEmpty) Text(copy('No stock alerts.')),
            for (final product in soon.take(4))
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(product.name),
                trailing: Text(_dateLabel(product.expiresAt!)),
                onTap: onTap,
              ),
            if (expired.isNotEmpty) ...[
              const SizedBox(height: 10),
              _PanelTitle(copy('Expired stock')),
              for (final product in expired.take(4))
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(product.name),
                  trailing: Text(_dateLabel(product.expiresAt!)),
                  onTap: onTap,
                ),
            ],
          ],
        ),
      );
    },
  );
}
