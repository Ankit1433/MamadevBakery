import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:shared_preferences/shared_preferences.dart';

import '../core/models.dart';
import '../core/repository.dart';
import 'fixtures.dart';
import 'records.dart';

const _storageKey = 'smart_bakery.demo.v1';
const _customer = BakeryUser(
  'demo-customer',
  'customer@bakery.demo',
  name: 'Demo customer',
);
const _admin = BakeryUser(
  'demo-admin',
  'admin@bakery.demo',
  name: 'Demo shopkeeper',
  isAdmin: true,
);

class DemoBakeryRepository implements BakeryRepository {
  DemoBakeryRepository(this._preferences) {
    final saved = _preferences.getString(_storageKey);
    _state = saved == null ? _initialState() : object(jsonDecode(saved));
  }

  final SharedPreferences _preferences;
  final _changes = StreamController<void>.broadcast();
  late Map<String, dynamic> _state;
  Future<void> _pending = Future.value();

  Map<String, dynamic> _initialState() => {
    'user': null,
    'categories': demoCategories.map(writeCategory).toList(),
    'products': demoProducts.map(writeProduct).toList(),
    'zones': demoZones.map(writeZone).toList(),
    'addresses': <Map<String, dynamic>>[],
    'orders': <Map<String, dynamic>>[],
  };

  List<Map<String, dynamic>> _rows(Map<String, dynamic> state, String name) =>
      readList(state[name], (row) => row);

  Future<T> _write<T>(T Function(Map<String, dynamic> state) action) {
    final work = _pending.then((_) async {
      final candidate = object(jsonDecode(jsonEncode(_state)));
      final result = action(candidate);
      if (!await _preferences.setString(_storageKey, jsonEncode(candidate))) {
        throw const BakeryException(
          'Could not save the demo data. Please try again.',
        );
      }
      final userChanged = candidate['user'] != _state['user'];
      final ordersChanged =
          jsonEncode(candidate['orders']) != jsonEncode(_state['orders']);
      _state = candidate;
      if (userChanged) _sessions.add(currentUser);
      if (ordersChanged || userChanged) _changes.add(null);
      return result;
    });
    _pending = work.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return work;
  }

  final _sessions = StreamController<BakeryUser?>.broadcast();

  @override
  bool get isDemo => true;

  @override
  BakeryUser? get currentUser => switch (_state['user']) {
    'demo-customer' => _customer,
    'demo-admin' => _admin,
    _ => null,
  };

  @override
  Stream<BakeryUser?> watchUser() async* {
    yield currentUser;
    yield* _sessions.stream;
  }

  void _requireAdmin() {
    if (currentUser?.isAdmin != true) {
      throw const BakeryException('Shopkeeper access is required.');
    }
  }

  BakeryUser _requireUser() =>
      currentUser ?? (throw const BakeryException('Sign in to continue.'));

  @override
  Future<void> signIn(String email, String password) async =>
      throw const BakeryException('Use a demo account to sign in locally.');

  @override
  Future<void> signUp(String email, String password, String name) async =>
      throw const BakeryException('Use a demo account to try the storefront.');

  @override
  Future<void> signInDemo({bool admin = false}) =>
      _write((state) => state['user'] = (admin ? _admin : _customer).id);

  @override
  Future<void> signOut() => _write((state) => state['user'] = null);

  @override
  Future<List<Category>> categories() async =>
      _rows(_state, 'categories').map(readCategory).toList();

  @override
  Future<List<Product>> products({bool includeInactive = false}) async {
    final admin = currentUser?.isAdmin == true;
    final showInactive = includeInactive && admin;
    final now = DateTime.now();
    return _rows(_state, 'products')
        .where((row) => showInactive || row['active'] == true)
        .map((row) => _product(row, now, admin: admin))
        .toList();
  }

  Product _product(
    Map<String, dynamic> row,
    DateTime now, {
    required bool admin,
  }) {
    var stock = 0;
    DateTime? earliest;
    for (final batch in _batches(row)) {
      final quantity = batch['quantity'] as int;
      if (quantity == 0) continue;
      final expiry = _expiry(batch);
      final sellable = expiry == null || expiry.isAfter(now);
      if (sellable) stock += quantity;
      if (expiry != null &&
          (sellable || admin) &&
          (earliest == null || expiry.isBefore(earliest))) {
        earliest = expiry;
      }
    }
    return readProduct({
      ...row,
      'stock': stock,
      'expires_at': earliest?.toIso8601String(),
      if (!admin) 'cost': 0,
    });
  }

  List<Map<String, dynamic>> _batches(Map<String, dynamic> product) {
    final saved = product['batches'];
    if (saved != null) return readList(saved, (batch) => batch);
    return [
      {
        'id': product['id'],
        'quantity': product['stock'] as int? ?? 0,
        'expires_at': product['expires_at'],
      },
    ];
  }

  DateTime? _expiry(Map<String, dynamic> batch) =>
      DateTime.tryParse(batch['expires_at'] as String? ?? '');

  void _recordMovement(
    Map<String, dynamic> state,
    Map<String, dynamic> product,
    Map<String, dynamic> batch,
    int delta,
    String kind,
    String reason, {
    String? orderId,
  }) {
    final movements = (state['movements'] ??= <Map<String, dynamic>>[]) as List;
    movements.add({
      'product_id': product['id'],
      'batch_id': batch['id'],
      'delta': delta,
      'kind': kind,
      'reason': reason,
      'created_at': DateTime.now().toUtc().toIso8601String(),
      'expires_at': batch['expires_at'],
      'order_id': orderId,
    });
  }

  void _consume(
    Map<String, dynamic> state,
    Map<String, dynamic> product,
    int quantity,
    String reason, {
    DateTime? expiry,
    String? orderId,
  }) {
    final batches = _batches(product);
    final now = DateTime.now();
    final eligible =
        batches.where((batch) {
          final expiresAt = _expiry(batch);
          return (batch['quantity'] as int) > 0 &&
              (expiry == null
                  ? (expiresAt == null || expiresAt.isAfter(now))
                  : expiresAt?.isAtSameMomentAs(expiry) == true);
        }).toList()..sort(
          (a, b) => (_expiry(a)?.millisecondsSinceEpoch ?? (1 << 52)).compareTo(
            _expiry(b)?.millisecondsSinceEpoch ?? (1 << 52),
          ),
        );
    var remaining = quantity;
    for (final batch in eligible) {
      final take = min(remaining, batch['quantity'] as int);
      batch['quantity'] = (batch['quantity'] as int) - take;
      _recordMovement(
        state,
        product,
        batch,
        -take,
        orderId == null ? 'adjustment' : 'sale',
        reason,
        orderId: orderId,
      );
      remaining -= take;
      if (remaining == 0) break;
    }
    if (remaining != 0) {
      throw BakeryException('Insufficient stock for ${product['name']}.');
    }
    product['batches'] = batches;
  }

  @override
  Future<List<DeliveryZone>> zones({bool includeInactive = false}) async {
    if (includeInactive) _requireAdmin();
    return _rows(_state, 'zones')
        .where((row) => includeInactive || row['active'] == true)
        .map(readZone)
        .toList();
  }

  @override
  Future<List<Address>> addresses() async {
    final user = _requireUser();
    return _rows(
      _state,
      'addresses',
    ).where((row) => row['user_id'] == user.id).map(readAddress).toList();
  }

  @override
  Future<void> saveAddress(Address address) => _write((state) {
    final user = _requireUser();
    if (address.label.trim().isEmpty ||
        address.label.trim().length > 80 ||
        !_validAddress(address)) {
      throw const BakeryException(
        'Enter an address label, street address and valid phone number.',
      );
    }
    if (!_rows(state, 'zones').any((zone) => zone['id'] == address.zoneId)) {
      throw const BakeryException('Choose a delivery area.');
    }
    final rows = _rows(state, 'addresses');
    final existing = rows.indexWhere(
      (row) => row['id'] == address.id && row['user_id'] == user.id,
    );
    if (existing < 0 && rows.any((row) => row['id'] == address.id)) {
      throw const BakeryException('This address could not be saved.');
    }
    final row = {
      ...writeAddress(address),
      'id': address.id.isEmpty ? _id() : address.id,
      'user_id': user.id,
      'label': address.label.trim(),
      'line': address.line.trim(),
      'phone': address.phone.trim(),
    };
    if (existing < 0) {
      rows.add(row);
    } else {
      rows[existing] = row;
    }
    state['addresses'] = rows;
  });

  @override
  Future<void> deleteAddress(String id) => _write((state) {
    final user = _requireUser();
    state['addresses'] = _rows(
      state,
      'addresses',
    ).where((row) => row['id'] != id || row['user_id'] != user.id).toList();
  });

  @override
  Future<Quote> quote(CheckoutRequest request) async =>
      _check(_state, request).quote;

  ({Quote quote, List<OrderLine> lines, Address? address}) _check(
    Map<String, dynamic> state,
    CheckoutRequest request,
  ) {
    if (request.fulfillment == Fulfillment.counter) _requireAdmin();
    if (request.fulfillment == Fulfillment.society) {
      throw const BakeryException('Society delivery is currently unavailable.');
    }
    if (request.fulfillment != Fulfillment.counter &&
        request.payment != PaymentMethod.cash) {
      throw const BakeryException('Pay at pickup or on delivery with cash.');
    }
    if (request.coupon.trim().isNotEmpty) {
      throw const BakeryException('This coupon is unavailable.');
    }
    if (request.items.isEmpty || request.items.length > 50) {
      throw const BakeryException(
        'Add between 1 and 50 products to your cart.',
      );
    }
    if (request.instructions.length > 500 || request.slot.length > 120) {
      throw const BakeryException(
        'Shorten the delivery instructions or time slot.',
      );
    }

    final now = DateTime.now();
    final products = {
      for (final row in _rows(state, 'products'))
        row['id']: _product(row, now, admin: true),
    };
    final lines = <OrderLine>[];
    for (final entry in request.items.entries) {
      final product = products[entry.key];
      if (entry.value < 1 || entry.value > 99) {
        throw const BakeryException('Choose a quantity from 1 to 99.');
      }
      if (product == null || !product.active) {
        throw const BakeryException(
          'An item in your cart is no longer available.',
        );
      }
      if (product.stock < entry.value) {
        throw BakeryException('There is not enough stock of ${product.name}.');
      }
      lines.add(
        OrderLine(
          product.id,
          product.name,
          entry.value,
          product.price,
          unitCost: product.cost,
        ),
      );
    }

    final subtotal = lines.fold(0, (sum, line) => sum + line.total);
    if (request.fulfillment != Fulfillment.delivery) {
      return (quote: Quote(subtotal, 0), lines: lines, address: null);
    }

    var address = request.address;
    if (address == null) {
      throw const BakeryException('Enter your delivery address.');
    }
    if (address.id.isNotEmpty) {
      final addressId = address.id;
      final user = _requireUser();
      final saved = _rows(state, 'addresses')
          .where((row) => row['id'] == addressId && row['user_id'] == user.id)
          .firstOrNull;
      if (saved == null) {
        throw const BakeryException('Your saved address is unavailable.');
      }
      address = readAddress(saved);
    }
    final selected = address;
    final zones = _rows(
      state,
      'zones',
    ).map(readZone).where((zone) => zone.active);
    final zone = zones.where((zone) => zone.id == selected.zoneId).firstOrNull;
    if (zone == null || zone.preorderOnly) {
      throw const BakeryException(
        'Standard delivery is unavailable in this area.',
      );
    }
    final match = _localityMatch(selected.line, zone.areas);
    if (!_validAddress(selected) ||
        match == 0 ||
        zones.any(
          (other) =>
              other.id != zone.id &&
              _localityMatch(selected.line, other.areas) >= match,
        )) {
      throw BakeryException(
        'Enter a valid phone and street address in ${zone.areas}.',
      );
    }
    if (subtotal < zone.minimum) {
      throw BakeryException(
        'The minimum order for ${zone.name} is ${money(zone.minimum)}.',
      );
    }
    return (quote: Quote(subtotal, zone.fee), lines: lines, address: address);
  }

  @override
  Future<BakeryOrder> placeOrder(CheckoutRequest request) => _write((state) {
    final user = _requireUser();
    if (request.fulfillment == Fulfillment.counter) _requireAdmin();
    if (request.requestId.trim().isEmpty || request.requestId.length > 120) {
      throw const BakeryException(
        'Start checkout again to get a fresh order reference.',
      );
    }
    final orders = _rows(state, 'orders');
    final requestId = request.requestId.trim();
    final sortedIds = request.items.keys.toList()..sort();
    final payload = jsonEncode({
      ...writeRequest(request)..remove('request_id'),
      'items': {for (final id in sortedIds) id: request.items[id]},
      'instructions': request.instructions.trim(),
      'slot': request.slot.trim(),
      'coupon': request.coupon.trim().toUpperCase(),
    });
    final existing = orders
        .where(
          (row) => row['user_id'] == user.id && row['request_id'] == requestId,
        )
        .firstOrNull;
    if (existing != null) {
      if (existing['request_payload'] != payload) {
        throw const BakeryException(
          'This order reference has already been used for a different checkout.',
        );
      }
      return _visibleOrder(existing);
    }
    final (:quote, :lines, :address) = _check(state, request);
    final orderId = _id();
    final products = _rows(state, 'products');
    for (final line in lines) {
      final product = products.firstWhere((row) => row['id'] == line.productId);
      _consume(state, product, line.quantity, 'Order placed', orderId: orderId);
    }
    state['products'] = products;
    final now = DateTime.now().toUtc().toIso8601String();
    final counter = request.fulfillment == Fulfillment.counter;
    final status = enumValue(
      counter ? OrderStatus.delivered : OrderStatus.placed,
    );
    final order = <String, dynamic>{
      'id': orderId,
      'created_at': now,
      'user_id': user.id,
      'request_id': requestId,
      'request_payload': payload,
      'fulfillment': enumValue(request.fulfillment),
      'status': status,
      'customer': counter ? 'Walk-in customer' : user.name,
      'address': address?.line,
      'phone': address?.phone,
      'instructions': request.instructions.trim(),
      'slot': request.slot.trim(),
      'payment': enumValue(request.payment),
      'paid': counter,
      'history': [
        {'status': status, 'at': now},
      ],
      'quote': {
        'subtotal': quote.subtotal,
        'delivery': quote.delivery,
        'discount': quote.discount,
      },
      'lines': [
        for (final line in lines)
          {
            'product_id': line.productId,
            'name': line.name,
            'quantity': line.quantity,
            'unit_price': line.unitPrice,
            'unit_cost': line.unitCost,
          },
      ],
    };
    orders.add(order);
    state['orders'] = orders;
    return _visibleOrder(order);
  });

  BakeryOrder _visibleOrder(Map<String, dynamic> row) {
    if (currentUser?.isAdmin == true) return readOrder(row);
    final lines = readList(row['lines'], (line) => {...line, 'unit_cost': 0});
    return readOrder({...row, 'lines': lines});
  }

  List<BakeryOrder> _listOrders(bool all) {
    if (all) _requireAdmin();
    final user = currentUser;
    if (user == null) return [];
    return _rows(_state, 'orders').reversed
        .where((row) => all || row['user_id'] == user.id)
        .map(_visibleOrder)
        .toList();
  }

  @override
  Stream<List<BakeryOrder>> watchOrders({bool all = false}) async* {
    yield _listOrders(all);
    yield* _changes.stream.map((_) => _listOrders(all));
  }

  void _upsert(
    Map<String, dynamic> state,
    String table,
    Map<String, dynamic> row,
  ) {
    final rows = _rows(state, table);
    final id = row['id'];
    final index = id == null ? -1 : rows.indexWhere((item) => item['id'] == id);
    if (id != null && index < 0) {
      throw const BakeryException('This record could not be found.');
    }
    if (index < 0) {
      rows.add({...row, 'id': _id()});
    } else {
      rows[index] = {...rows[index], ...row};
    }
    state[table] = rows;
  }

  @override
  Future<void> saveProduct(Product product) => _write((state) {
    _requireAdmin();
    if (product.name.trim().isEmpty ||
        product.price <= 0 ||
        product.mrp > 100000000 ||
        product.cost > 100000000 ||
        product.lowStock > 999999 ||
        product.mrp < product.price ||
        product.cost < 0 ||
        product.lowStock < 0 ||
        !_rows(
          state,
          'categories',
        ).any((row) => row['id'] == product.categoryId)) {
      throw const BakeryException('Enter a name, category and valid prices.');
    }
    final row = writeProduct(product)
      ..remove('stock')
      ..remove('expires_at');
    if (product.id.isEmpty) row['stock'] = 0;
    _upsert(state, 'products', row);
  });

  @override
  Future<void> saveCategory(Category category) => _write((state) {
    _requireAdmin();
    if (category.name.trim().isEmpty) {
      throw const BakeryException('Enter a category name.');
    }
    _upsert(state, 'categories', writeCategory(category));
  });

  @override
  Future<List<InventoryMovement>> inventoryMovements(String productId) async {
    _requireAdmin();
    return _rows(_state, 'movements').reversed
        .where((row) => row['product_id'] == productId)
        .take(100)
        .map(readInventoryMovement)
        .toList();
  }

  @override
  Future<void> adjustStock(
    String productId,
    int delta,
    String reason, {
    DateTime? expiresAt,
  }) => _write((state) {
    _requireAdmin();
    final rows = _rows(state, 'products');
    final row = rows.where((row) => row['id'] == productId).firstOrNull;
    if (row == null ||
        delta == 0 ||
        delta.abs() > 1000000 ||
        reason.trim().isEmpty ||
        reason.trim().length > 200) {
      throw const BakeryException(
        'Select a product and enter a quantity and reason.',
      );
    }
    if (delta > 0) {
      final batch = {
        'id': _id(),
        'quantity': delta,
        'expires_at': expiresAt?.toUtc().toIso8601String(),
      };
      row['batches'] = [..._batches(row), batch];
      _recordMovement(state, row, batch, delta, 'adjustment', reason.trim());
    } else {
      _consume(state, row, -delta, reason.trim(), expiry: expiresAt);
    }
    state['products'] = rows;
  });

  @override
  Future<String> uploadImage(String name, Uint8List bytes) async {
    _requireAdmin();
    final ext = name.split('.').last.toLowerCase();
    final mime = _imageMime(ext, bytes);
    return 'data:$mime;base64,${base64Encode(bytes)}';
  }

  @override
  Future<void> saveZone(DeliveryZone zone) => _write((state) {
    _requireAdmin();
    if (zone.name.trim().isEmpty ||
        zone.minimum < 0 ||
        zone.fee < 0 ||
        (zone.active && zone.areas.trim().isEmpty)) {
      throw const BakeryException(
        'Enter a zone, covered localities and valid charges.',
      );
    }
    _upsert(state, 'zones', writeZone(zone));
  });

  Future<void> _editOrder(
    String id,
    void Function(Map<String, dynamic>, Map<String, dynamic>) edit,
  ) => _write((state) {
    _requireAdmin();
    final orders = _rows(state, 'orders');
    final row = orders.where((row) => row['id'] == id).firstOrNull;
    if (row == null) throw const BakeryException('Order could not be found.');
    edit(state, row);
    state['orders'] = orders;
  });

  @override
  Future<void> updateOrder(String id, OrderStatus status) =>
      _editOrder(id, (state, row) {
        final order = readOrder(row);
        if (order.status == status) return;
        if (!nextOrderStatuses(order).contains(status)) {
          throw const BakeryException('This order cannot move to that status.');
        }
        if (status == OrderStatus.cancelled) {
          _restoreStock(state, order);
        }
        final value = enumValue(status);
        row['status'] = value;
        if (status == OrderStatus.refunded) row['paid'] = false;
        (row['history'] as List).add({
          'status': value,
          'at': DateTime.now().toUtc().toIso8601String(),
        });
      });

  void _restoreStock(Map<String, dynamic> state, BakeryOrder order) {
    final products = _rows(state, 'products');
    final sales = _rows(state, 'movements')
        .where(
          (movement) =>
              movement['order_id'] == order.id && movement['kind'] == 'sale',
        )
        .toList();
    for (final line in order.lines) {
      final product = products.firstWhere((row) => row['id'] == line.productId);
      final batches = _batches(product);
      final allocations = sales.where(
        (sale) => sale['product_id'] == line.productId,
      );
      if (allocations.isEmpty) {
        // Orders saved by the initial demo used one undivided stock balance.
        final original = batches.first;
        original['quantity'] = (original['quantity'] as int) + line.quantity;
        _recordMovement(
          state,
          product,
          original,
          line.quantity,
          'restore',
          'Cancelled order',
          orderId: order.id,
        );
      }
      for (final sale in allocations) {
        final batch = batches.firstWhere(
          (row) => row['id'] == sale['batch_id'],
        );
        final quantity = -(sale['delta'] as int);
        batch['quantity'] = (batch['quantity'] as int) + quantity;
        _recordMovement(
          state,
          product,
          batch,
          quantity,
          'restore',
          'Cancelled order',
          orderId: order.id,
        );
      }
      product['batches'] = batches;
    }
    state['products'] = products;
  }

  @override
  Future<void> markPaid(String id) => _editOrder(id, (_, row) {
    if (row['status'] == 'cancelled' || row['status'] == 'refunded') {
      throw const BakeryException('This order cannot receive payment.');
    }
    row['paid'] = true;
  });

  @override
  Future<void> assignDelivery(String id, String rider, String reference) =>
      _editOrder(id, (_, row) {
        final order = readOrder(row);
        if (order.fulfillment != Fulfillment.delivery &&
            order.fulfillment != Fulfillment.society) {
          throw const BakeryException('Assign a rider to a delivery order.');
        }
        if ([
          OrderStatus.delivered,
          OrderStatus.cancelled,
          OrderStatus.refunded,
        ].contains(order.status)) {
          throw const BakeryException('This delivery has already closed.');
        }
        row['rider'] = rider.trim();
        row['courier_reference'] = reference.trim();
      });
}

String _id() {
  final random = Random.secure();
  return List.generate(
    16,
    (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
}

String _imageMime(String ext, Uint8List bytes) {
  if (bytes.isEmpty || bytes.length > 5 * 1024 * 1024) {
    throw const BakeryException('Choose an image under 5 MB.');
  }
  return switch (ext) {
    'jpg' || 'jpeg' => 'image/jpeg',
    'png' => 'image/png',
    'webp' => 'image/webp',
    _ => throw const BakeryException('Choose a JPG, PNG or WebP image.'),
  };
}

bool _validAddress(Address address) {
  final line = address.line.trim();
  final phone = address.phone.trim();
  final digits = phone.replaceAll(RegExp('[^0-9]'), '').length;
  return line.length >= 8 &&
      line.length <= 500 &&
      RegExp(r'^[+0-9() -]{10,20}$').hasMatch(phone) &&
      digits >= 10 &&
      digits <= 15;
}

int _localityMatch(String line, String areas) {
  String normalize(String value) => value
      .toLowerCase()
      .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
      .trim();
  final address = ' ${normalize(line)} ';
  return areas
      .split(',')
      .map(normalize)
      .fold<int>(
        0,
        (longest, area) => area.length >= 3 && address.contains(' $area ')
            ? max(longest, area.length)
            : longest,
      );
}
