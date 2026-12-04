enum Fulfillment { pickup, delivery, society, counter }

enum OrderStatus {
  placed('Order placed'),
  awaitingConfirmation('Awaiting confirmation'),
  confirmed('Confirmed'),
  preparing('Preparing'),
  packed('Packed'),
  readyForPickup('Ready for pickup'),
  outForDelivery('Out for delivery'),
  delivered('Delivered'),
  cancelled('Cancelled'),
  refunded('Refunded');

  const OrderStatus(this.label);
  final String label;
}

enum PaymentMethod {
  cash('Cash'),
  upi('UPI'),
  card('Card');

  const PaymentMethod(this.label);
  final String label;
}

class BakeryUser {
  const BakeryUser(
    this.id,
    this.email, {
    this.isAdmin = false,
    this.name = '',
    this.staffRole,
    this.staffCapabilities = const {},
  });
  final String id, email, name;
  final bool isAdmin;
  final String? staffRole;
  final Set<String> staffCapabilities;

  bool get isStaff => isAdmin || staffRole != null;
  bool can(String capability) =>
      staffRole == null ? isAdmin : staffCapabilities.contains(capability);
}

class Category {
  const Category(this.id, this.name, {this.image = ''});
  final String id, name, image;
}

class Product {
  const Product({
    required this.id,
    required this.name,
    required this.categoryId,
    required this.price,
    required this.mrp,
    required this.stock,
    this.description = '',
    this.brand = '',
    this.size = '',
    this.image = '',
    this.ingredients = '',
    this.allergens = '',
    this.barcode = '',
    this.cost = 0,
    this.lowStock = 5,
    this.vegetarian = true,
    this.active = true,
    this.featured = false,
    this.expiresAt,
  });

  final String id, name, categoryId, description, brand, size, image;
  final String ingredients, allergens, barcode;
  final int price, mrp, stock, cost, lowStock;
  final bool vegetarian, active, featured;
  final DateTime? expiresAt;
}

class InventoryMovement {
  const InventoryMovement({
    required this.delta,
    required this.kind,
    required this.reason,
    required this.createdAt,
    this.expiresAt,
    this.orderId = '',
  });
  final int delta;
  final String kind, reason, orderId;
  final DateTime createdAt;
  final DateTime? expiresAt;
}

class DeliveryZone {
  const DeliveryZone(
    this.id,
    this.name,
    this.minimum,
    this.fee, {
    this.areas = '',
    this.active = true,
    this.preorderOnly = false,
  });
  final String id, name, areas;
  final int minimum, fee;
  final bool active, preorderOnly;
}

class Address {
  const Address({
    required this.id,
    required this.label,
    required this.line,
    required this.phone,
    required this.zoneId,
  });
  final String id, label, line, phone, zoneId;
}

class CheckoutRequest {
  const CheckoutRequest({
    required this.items,
    required this.fulfillment,
    required this.requestId,
    this.address,
    this.instructions = '',
    this.slot = '',
    this.coupon = '',
    this.loyaltyPoints = 0,
    this.payment = PaymentMethod.cash,
  });
  final Map<String, int> items;
  final Fulfillment fulfillment;
  final String requestId, instructions, slot, coupon;
  final Address? address;
  final int loyaltyPoints;
  final PaymentMethod payment;
}

class Quote {
  const Quote(this.subtotal, this.delivery, {this.discount = 0});
  final int subtotal, delivery, discount;
  int get total => subtotal + delivery - discount;
}

class OrderLine {
  const OrderLine(
    this.productId,
    this.name,
    this.quantity,
    this.unitPrice, {
    this.unitCost = 0,
  });
  final String productId, name;
  final int quantity, unitPrice, unitCost;
  int get total => quantity * unitPrice;
}

class StatusUpdate {
  const StatusUpdate(this.status, this.at);
  final OrderStatus status;
  final DateTime at;
}

class BakeryOrder {
  const BakeryOrder({
    required this.id,
    required this.createdAt,
    required this.fulfillment,
    required this.status,
    required this.lines,
    required this.quote,
    this.customer = '',
    this.address = '',
    this.phone = '',
    this.instructions = '',
    this.slot = '',
    this.rider = '',
    this.courierReference = '',
    this.history = const [],
    this.payment = PaymentMethod.cash,
    this.paid = false,
  });
  final String id,
      customer,
      address,
      phone,
      instructions,
      slot,
      rider,
      courierReference;
  final DateTime createdAt;
  final Fulfillment fulfillment;
  final OrderStatus status;
  final List<OrderLine> lines;
  final Quote quote;
  final List<StatusUpdate> history;
  final PaymentMethod payment;
  final bool paid;
}

List<OrderStatus> nextOrderStatuses(BakeryOrder order) =>
    switch (order.status) {
      OrderStatus.placed || OrderStatus.awaitingConfirmation => [
        OrderStatus.confirmed,
        OrderStatus.cancelled,
      ],
      OrderStatus.confirmed => [OrderStatus.preparing, OrderStatus.cancelled],
      OrderStatus.preparing => [OrderStatus.packed, OrderStatus.cancelled],
      OrderStatus.packed => [
        order.fulfillment == Fulfillment.pickup
            ? OrderStatus.readyForPickup
            : OrderStatus.outForDelivery,
        OrderStatus.cancelled,
      ],
      OrderStatus.readyForPickup || OrderStatus.outForDelivery => [
        OrderStatus.delivered,
        OrderStatus.cancelled,
      ],
      OrderStatus.delivered ||
      OrderStatus.cancelled => order.paid ? [OrderStatus.refunded] : [],
      OrderStatus.refunded => [],
    };

class BakeryException implements Exception {
  const BakeryException(this.message);
  final String message;
  @override
  String toString() => message;
}

String money(int paise) {
  final whole = (paise.abs() ~/ 100).toString();
  final grouped = whole.replaceAllMapped(
    RegExp(r'\B(?=(\d{3})+(?!\d))'),
    (_) => ',',
  );
  final fraction = paise.abs() % 100;
  return '${paise < 0 ? '-' : ''}₹$grouped${fraction == 0 ? '' : '.${fraction.toString().padLeft(2, '0')}'}';
}
