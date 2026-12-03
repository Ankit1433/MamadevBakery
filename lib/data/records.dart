import '../core/models.dart';

String enumValue(Enum value) => value.name.replaceAllMapped(
  RegExp('[A-Z]'),
  (match) => '_${match[0]!.toLowerCase()}',
);

T readEnum<T extends Enum>(List<T> values, Object? value) =>
    values.firstWhere((item) => enumValue(item) == value);

String _text(Map<String, dynamic> row, String key) => row[key] as String? ?? '';
int _int(Map<String, dynamic> row, String key, [int fallback = 0]) =>
    (row[key] as num?)?.toInt() ?? fallback;

Map<String, dynamic> object(Object? value) =>
    Map<String, dynamic>.from(value as Map);

List<T> readList<T>(Object? value, T Function(Map<String, dynamic>) fromRow) =>
    (value as List? ?? const []).map((item) => fromRow(object(item))).toList();

Category readCategory(Map<String, dynamic> row) =>
    Category(_text(row, 'id'), _text(row, 'name'), image: _text(row, 'image'));

Map<String, dynamic> writeCategory(Category category) => {
  if (category.id.isNotEmpty) 'id': category.id,
  'name': category.name,
  'image': category.image,
};

Product readProduct(Map<String, dynamic> row) => Product(
  id: _text(row, 'id'),
  name: _text(row, 'name'),
  categoryId: _text(row, 'category_id'),
  price: _int(row, 'price'),
  mrp: _int(row, 'mrp'),
  stock: _int(row, 'stock'),
  description: _text(row, 'description'),
  brand: _text(row, 'brand'),
  size: _text(row, 'size'),
  image: _text(row, 'image'),
  ingredients: _text(row, 'ingredients'),
  allergens: _text(row, 'allergens'),
  barcode: _text(row, 'barcode'),
  cost: _int(row, 'cost'),
  lowStock: _int(row, 'low_stock', 5),
  vegetarian: row['vegetarian'] as bool? ?? true,
  active: row['active'] as bool? ?? true,
  featured: row['featured'] as bool? ?? false,
  expiresAt: DateTime.tryParse(_text(row, 'expires_at')),
);

Map<String, dynamic> writeProduct(Product product) => {
  if (product.id.isNotEmpty) 'id': product.id,
  'name': product.name,
  'category_id': product.categoryId,
  'price': product.price,
  'mrp': product.mrp,
  'stock': product.stock,
  'description': product.description,
  'brand': product.brand,
  'size': product.size,
  'image': product.image,
  'ingredients': product.ingredients,
  'allergens': product.allergens,
  'barcode': product.barcode,
  'cost': product.cost,
  'low_stock': product.lowStock,
  'vegetarian': product.vegetarian,
  'active': product.active,
  'featured': product.featured,
  'expires_at': product.expiresAt?.toUtc().toIso8601String(),
};

InventoryMovement readInventoryMovement(Map<String, dynamic> row) =>
    InventoryMovement(
      delta: _int(row, 'delta'),
      kind: _text(row, 'kind'),
      reason: _text(row, 'reason'),
      createdAt: DateTime.parse(_text(row, 'created_at')),
      expiresAt: DateTime.tryParse(_text(row, 'expires_at')),
      orderId: _text(row, 'order_id'),
    );

DeliveryZone readZone(Map<String, dynamic> row) => DeliveryZone(
  _text(row, 'id'),
  _text(row, 'name'),
  _int(row, 'minimum'),
  _int(row, 'fee'),
  areas: _text(row, 'areas'),
  active: row['active'] as bool? ?? true,
  preorderOnly: row['preorder_only'] as bool? ?? false,
);

Map<String, dynamic> writeZone(DeliveryZone zone) => {
  if (zone.id.isNotEmpty) 'id': zone.id,
  'name': zone.name,
  'minimum': zone.minimum,
  'fee': zone.fee,
  'areas': zone.areas,
  'active': zone.active,
  'preorder_only': zone.preorderOnly,
};

Address readAddress(Map<String, dynamic> row) => Address(
  id: _text(row, 'id'),
  label: _text(row, 'label'),
  line: _text(row, 'line'),
  phone: _text(row, 'phone'),
  zoneId: _text(row, 'zone_id'),
);

Map<String, dynamic> writeAddress(Address address) => {
  if (address.id.isNotEmpty) 'id': address.id,
  'label': address.label,
  'line': address.line,
  'phone': address.phone,
  'zone_id': address.zoneId,
};

Map<String, dynamic> writeRequest(CheckoutRequest request) => {
  'items': request.items,
  'fulfillment': enumValue(request.fulfillment),
  'request_id': request.requestId,
  if (request.address case final address?) ...{
    if (address.id.isNotEmpty)
      'address_id': address.id
    else
      'address': writeAddress(address),
  },
  'instructions': request.instructions,
  'slot': request.slot,
  'coupon': request.coupon,
  if (request.loyaltyPoints != 0) 'loyalty_points': request.loyaltyPoints,
  'payment': enumValue(request.payment),
};

Quote readQuote(Map<String, dynamic> row) => Quote(
  _int(row, 'subtotal'),
  _int(row, 'delivery'),
  discount: _int(row, 'discount'),
);

BakeryOrder readOrder(Map<String, dynamic> row) => BakeryOrder(
  id: _text(row, 'id'),
  createdAt: DateTime.parse(_text(row, 'created_at')),
  fulfillment: readEnum(Fulfillment.values, row['fulfillment']),
  status: readEnum(OrderStatus.values, row['status']),
  lines: readList(
    row['lines'],
    (item) => OrderLine(
      _text(item, 'product_id'),
      _text(item, 'name'),
      _int(item, 'quantity'),
      _int(item, 'unit_price'),
      unitCost: _int(item, 'unit_cost'),
    ),
  ),
  quote: readQuote(object(row['quote'])),
  customer: _text(row, 'customer'),
  address: _text(row, 'address'),
  phone: _text(row, 'phone'),
  instructions: _text(row, 'instructions'),
  slot: _text(row, 'slot'),
  rider: _text(row, 'rider'),
  courierReference: _text(row, 'courier_reference'),
  history: readList(
    row['history'],
    (item) => StatusUpdate(
      readEnum(OrderStatus.values, item['status']),
      DateTime.parse(_text(item, 'at')),
    ),
  ),
  payment: readEnum(PaymentMethod.values, row['payment']),
  paid: row['paid'] as bool? ?? false,
);
