import 'package:flutter_test/flutter_test.dart';
import 'package:smart_bakery/core/models.dart';

BakeryOrder orderAt(
  OrderStatus status, {
  Fulfillment fulfillment = Fulfillment.pickup,
  bool paid = false,
}) {
  return BakeryOrder(
    id: 'order',
    createdAt: DateTime.utc(2026, 12, 1),
    fulfillment: fulfillment,
    status: status,
    lines: const [],
    quote: const Quote(4500, 0),
    paid: paid,
  );
}

void main() {
  test('amounts preserve paise through pricing and currency formatting', () {
    const quote = Quote(4525, 3000, discount: 999);
    const line = OrderLine('bread', 'Bread', 3, 4525);
    expect(quote.total, 6526);
    expect(line.total, 13575);
    expect(money(quote.total), '₹65.26');
    expect(money(4500), '₹45');
    expect(money(-5), '-₹0.05');
  });

  test('packed pickup and delivery orders have separate status paths', () {
    expect(nextOrderStatuses(orderAt(OrderStatus.packed)), [
      OrderStatus.readyForPickup,
      OrderStatus.cancelled,
    ]);
    expect(
      nextOrderStatuses(
        orderAt(OrderStatus.packed, fulfillment: Fulfillment.delivery),
      ),
      [OrderStatus.outForDelivery, OrderStatus.cancelled],
    );
  });

  test('only paid orders can be refunded after delivery or cancellation', () {
    for (final terminal in [OrderStatus.delivered, OrderStatus.cancelled]) {
      expect(nextOrderStatuses(orderAt(terminal)), isEmpty);
      expect(nextOrderStatuses(orderAt(terminal, paid: true)), [
        OrderStatus.refunded,
      ]);
    }
    expect(nextOrderStatuses(orderAt(OrderStatus.refunded)), isEmpty);
  });
}
