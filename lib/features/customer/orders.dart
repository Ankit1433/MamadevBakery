import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/routes.dart';
import 'cart.dart';
import 'cart_state.dart';
import 'profile.dart';
import 'widgets.dart';

class OrdersScreen extends ConsumerWidget {
  const OrdersScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final account = ref.watch(userProvider);
    return CustomerPage(
      width: 870,
      children: [
        const PageHeading(
          'Your orders',
          subtitle: 'Track current orders and revisit past purchases.',
        ),
        account.when(
          data: (user) {
            if (user == null) return const _SignInNotice();
            return ref
                .watch(ordersProvider)
                .when(
                  data: (orders) {
                    if (orders.isEmpty) {
                      return CustomerNotice(
                        icon: Icons.receipt_long_outlined,
                        message: 'No orders yet',
                        detail:
                            'Your pickup and delivery orders will appear here.',
                        action: FilledButton(
                          onPressed: () => context.go(BakeryRoutes.categories),
                          child: const Text('Shop the bakery'),
                        ),
                      );
                    }
                    final ordered = [...orders]
                      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final order in ordered)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 12),
                            child: _OrderCard(order: order),
                          ),
                      ],
                    );
                  },
                  loading: CustomerLoading.new,
                  error:
                      (error, _) => CustomerError(
                        error,
                        retry: () => ref.invalidate(ordersProvider),
                      ),
                );
          },
          loading: CustomerLoading.new,
          error:
              (error, _) => CustomerError(
                error,
                retry: () => ref.invalidate(userProvider),
              ),
        ),
      ],
    );
  }
}

class _OrderCard extends StatelessWidget {
  const _OrderCard({required this.order});
  final BakeryOrder order;

  @override
  Widget build(BuildContext context) => BakeryPanel(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 12,
          runSpacing: 6,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              'Order #${orderNumber(order.id)}',
              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 17),
            ),
            _StatusPill(status: order.status),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          '${fulfillmentLabel(order.fulfillment)} · ${_orderDate(context, order.createdAt)}',
          style: TextStyle(color: mutedColor(context)),
        ),
        const SizedBox(height: 8),
        Text(
          order.lines
              .map((line) => '${line.quantity} × ${line.name}')
              .join(', '),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(
              child: Text(
                money(order.quote.total),
                style: const TextStyle(fontWeight: FontWeight.w800),
              ),
            ),
            TextButton.icon(
              onPressed: () => context.push(BakeryRoutes.order(order.id)),
              icon: const Icon(Icons.arrow_forward, size: 17),
              iconAlignment: IconAlignment.end,
              label: const Text('Track order'),
            ),
          ],
        ),
      ],
    ),
  );
}

class OrderScreen extends ConsumerWidget {
  const OrderScreen({super.key, required this.id});
  final String id;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final account = ref.watch(userProvider);
    return CustomerPage(
      width: 920,
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => context.go(BakeryRoutes.orders),
            icon: const Icon(Icons.arrow_back),
            label: const Text('All orders'),
          ),
        ),
        const SizedBox(height: 6),
        const PageHeading('Track order'),
        account.when(
          data: (user) {
            if (user == null) return const _SignInNotice();
            return ref
                .watch(ordersProvider)
                .when(
                  data: (orders) {
                    final order =
                        orders.where((order) => order.id == id).firstOrNull;
                    if (order == null) {
                      return const CustomerNotice(
                        icon: Icons.receipt_long_outlined,
                        message: 'Order unavailable',
                      );
                    }
                    return _OrderDetails(order: order);
                  },
                  loading: CustomerLoading.new,
                  error:
                      (error, _) => CustomerError(
                        error,
                        retry: () => ref.invalidate(ordersProvider),
                      ),
                );
          },
          loading: CustomerLoading.new,
          error:
              (error, _) => CustomerError(
                error,
                retry: () => ref.invalidate(userProvider),
              ),
        ),
      ],
    );
  }
}

class _OrderDetails extends ConsumerWidget {
  const _OrderDetails({required this.order});
  final BakeryOrder order;

  Future<void> _repeat(BuildContext context, WidgetRef ref) async {
    final controller = ref.read(cartProvider.notifier);
    try {
      ref.invalidate(productsProvider);
      final current = await ref.read(productsProvider.future);
      if (!context.mounted) return;
      final before = ref
          .read(cartProvider)
          .values
          .fold(0, (count, value) => count + value);
      final omitted = controller.repeat(order.lines, current);
      final added =
          ref
              .read(cartProvider)
              .values
              .fold(0, (count, value) => count + value) -
          before;
      if (added > 0) context.go(BakeryRoutes.cart);
      if (omitted > 0) {
        notifyCustomer(
          context,
          added == 0
              ? 'These items are currently unavailable.'
              : 'Some items could not be added because stock is limited.',
        );
      }
    } catch (error) {
      if (context.mounted) notifyCustomer(context, errorText(error));
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final updates =
        order.history.isEmpty
            ? [StatusUpdate(order.status, order.createdAt)]
            : ([...order.history]..sort((a, b) => b.at.compareTo(a.at)));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        BakeryPanel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 12,
                runSpacing: 6,
                children: [
                  Text(
                    'Order #${orderNumber(order.id)}',
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  _StatusPill(status: order.status),
                ],
              ),
              const SizedBox(height: 9),
              Text(
                order.fulfillment == Fulfillment.pickup
                    ? 'Store pickup · $bakeryLocation'
                    : '${fulfillmentLabel(order.fulfillment)} · ${order.address}',
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              if (order.slot.isNotEmpty) Text('Preferred time: ${order.slot}'),
              if (order.rider.isNotEmpty) Text('Rider: ${order.rider}'),
              if (order.courierReference.isNotEmpty)
                Text('Delivery reference: ${order.courierReference}'),
              if (order.instructions.isNotEmpty)
                Text('Instructions: ${order.instructions}'),
              const SizedBox(height: 12),
              Divider(color: borderColor(context)),
              for (final update in updates.indexed)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  leading: Icon(
                    update.$1 == 0
                        ? Icons.radio_button_checked
                        : Icons.check_circle_outline,
                    color: Theme.of(context).colorScheme.primary,
                    size: 19,
                  ),
                  title: Text(
                    update.$2.status.label,
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                  subtitle: Text(_orderDate(context, update.$2.at)),
                ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        BakeryPanel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Order items',
                style: Theme.of(
                  context,
                ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
              ),
              const SizedBox(height: 12),
              for (final line in order.lines)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: SummaryLine(
                    '${line.quantity} × ${line.name}',
                    money(line.total),
                  ),
                ),
              const Divider(height: 20),
              SummaryLine(
                'Delivery',
                order.quote.delivery == 0
                    ? 'Free'
                    : money(order.quote.delivery),
              ),
              if (order.quote.discount > 0)
                SummaryLine('Discount', '−${money(order.quote.discount)}'),
              const SizedBox(height: 7),
              SummaryLine(
                'Order total',
                money(order.quote.total),
                strong: true,
              ),
              const SizedBox(height: 7),
              SummaryLine(
                'Payment',
                order.status == OrderStatus.refunded
                    ? 'Refunded'
                    : (order.paid ? 'Paid' : order.payment.label),
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 10,
                runSpacing: 8,
                children: [
                  if (order.lines.isNotEmpty)
                    OutlinedButton.icon(
                      onPressed: () => _repeat(context, ref),
                      icon: const Icon(Icons.replay_outlined),
                      label: const Text('Order again'),
                    ),
                  if (hasWhatsAppSupport)
                    OutlinedButton.icon(
                      onPressed:
                          () => contactBakery(context, orderId: order.id),
                      icon: const Icon(Icons.chat_outlined),
                      label: const Text('WhatsApp support'),
                    ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _SignInNotice extends StatelessWidget {
  const _SignInNotice();

  @override
  Widget build(BuildContext context) => CustomerNotice(
    icon: Icons.person_outline,
    message: 'Sign in to see your orders',
    action: FilledButton(
      onPressed: () => context.go(BakeryRoutes.profile),
      child: const Text('Sign in'),
    ),
  );
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({required this.status});
  final OrderStatus status;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final error =
        status == OrderStatus.cancelled || status == OrderStatus.refunded;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: error ? colors.errorContainer : colors.primaryContainer,
        borderRadius: BorderRadius.circular(20),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
        child: Text(
          status.label,
          style: TextStyle(
            color: error ? colors.onErrorContainer : colors.onPrimaryContainer,
            fontWeight: FontWeight.w700,
            fontSize: 12,
          ),
        ),
      ),
    );
  }
}

String _orderDate(BuildContext context, DateTime date) {
  final local = date.toLocal();
  final strings = MaterialLocalizations.of(context);
  return '${strings.formatShortDate(local)} · ${strings.formatTimeOfDay(TimeOfDay.fromDateTime(local))}';
}
