import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_bakery/core/models.dart';
import 'package:smart_bakery/data/demo_repository.dart';

void main() {
  late SharedPreferences preferences;
  late DemoBakeryRepository repository;

  CheckoutRequest pickup(Product product, String id, {int quantity = 1}) {
    return CheckoutRequest(
      items: {product.id: quantity},
      fulfillment: Fulfillment.pickup,
      requestId: id,
    );
  }

  Future<Product> productById(String id) async {
    return (await repository.products()).firstWhere((product) {
      return product.id == id;
    });
  }

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    preferences = await SharedPreferences.getInstance();
    repository = DemoBakeryRepository(preferences);
  });

  test('demo distinguishes guest, customer and staff sessions', () async {
    expect(repository.currentUser, isNull);
    await repository.signInDemo();
    expect(repository.currentUser, isNotNull);
    expect(repository.currentUser!.isAdmin, isFalse);

    await repository.signOut();
    expect(repository.currentUser, isNull);
    await repository.signInDemo(admin: true);
    expect(repository.currentUser!.isAdmin, isTrue);
  });

  test(
    'pickup is priced from the catalog and retries deduct stock once',
    () async {
      await repository.signInDemo();
      final product = (await repository.products()).firstWhere((item) {
        return item.stock >= 2;
      });
      final request = pickup(
        product,
        '41000000-0000-0000-0000-000000000001',
        quantity: 2,
      );

      final quote = await repository.quote(request);
      final order = await repository.placeOrder(request);
      final retry = await repository.placeOrder(request);

      expect(quote.total, 2 * product.price);
      expect(order.quote.total, quote.total);
      expect(order.quote.delivery, 0);
      expect(order.status, OrderStatus.placed);
      expect(retry.id, order.id);
      expect((await productById(product.id)).stock, product.stock - 2);

      repository = DemoBakeryRepository(preferences);
      expect(repository.currentUser?.id, isNotNull);
      expect((await productById(product.id)).stock, product.stock - 2);
      final orders = await repository.watchOrders().first;
      expect(orders.where((entry) => entry.id == order.id), hasLength(1));
    },
  );

  test('an order reference cannot be reused with a different basket', () async {
    await repository.signInDemo();
    final product = (await repository.products()).firstWhere((item) {
      return item.stock >= 2;
    });
    const id = '41000000-0000-0000-0000-000000000005';
    await repository.placeOrder(pickup(product, id));
    await expectLater(
      repository.placeOrder(pickup(product, id, quantity: 2)),
      throwsA(isA<BakeryException>()),
    );
    expect((await productById(product.id)).stock, product.stock - 1);
  });

  test(
    'delivery applies the configured fee and checks locality and minimum',
    () async {
      await repository.signInDemo();
      final zone = (await repository.zones()).firstWhere((candidate) {
        return !candidate.preorderOnly && candidate.minimum > 0;
      });
      final product = (await repository.products()).firstWhere((item) {
        return item.price < zone.minimum &&
            item.stock * item.price >= zone.minimum;
      });
      final minimumQuantity =
          (zone.minimum + product.price - 1) ~/ product.price;
      final area = zone.areas.split(',').first.trim();

      CheckoutRequest delivery({required String line, required int quantity}) {
        return CheckoutRequest(
          items: {product.id: quantity},
          fulfillment: Fulfillment.delivery,
          requestId: '41000000-0000-0000-0000-000000000006',
          address: Address(
            id: '',
            label: 'Home',
            line: line,
            phone: '+919000000001',
            zoneId: zone.id,
          ),
        );
      }

      final quote = await repository.quote(
        delivery(
          line: '12 ${area.replaceAll(' ', '-')} / Surat',
          quantity: minimumQuantity,
        ),
      );
      expect(quote.subtotal, minimumQuantity * product.price);
      expect(quote.delivery, zone.fee);

      await expectLater(
        repository.quote(delivery(line: '12 $area, Surat', quantity: 1)),
        throwsA(isA<BakeryException>()),
      );
      await expectLater(
        repository.quote(
          delivery(
            line: '12 Unserved Locality, Surat',
            quantity: minimumQuantity,
          ),
        ),
        throwsA(isA<BakeryException>()),
      );
    },
  );

  test(
    'customer cannot skip fulfillment steps or perform staff mutations',
    () async {
      await repository.signInDemo();
      final product = (await repository.products()).firstWhere((item) {
        return item.stock > 0;
      });
      final order = await repository.placeOrder(
        pickup(product, '41000000-0000-0000-0000-000000000002'),
      );

      await expectLater(repository.markPaid(order.id), throwsException);
      await expectLater(
        repository.adjustStock(product.id, 1, 'Stock receipt'),
        throwsException,
      );

      await repository.signOut();
      await repository.signInDemo(admin: true);
      await expectLater(
        repository.updateOrder(order.id, OrderStatus.delivered),
        throwsException,
      );
      await repository.updateOrder(order.id, OrderStatus.confirmed);
      await repository.updateOrder(order.id, OrderStatus.cancelled);
      expect((await productById(product.id)).stock, product.stock);
    },
  );

  test(
    'stock is sold earliest expiry first and restored to its batches',
    () async {
      await repository.signInDemo(admin: true);
      final product = (await repository.products()).firstWhere((item) {
        return item.stock > 0;
      });
      final now = DateTime.now().toUtc();
      final expired = now.subtract(const Duration(days: 1));
      final early = now.add(const Duration(days: 2));
      final late = now.add(const Duration(days: 5));
      await repository.adjustStock(product.id, -product.stock, 'Reset fixture');
      await repository.adjustStock(
        product.id,
        2,
        'Later batch',
        expiresAt: late,
      );
      await repository.adjustStock(
        product.id,
        2,
        'Expired batch',
        expiresAt: expired,
      );
      await repository.adjustStock(
        product.id,
        1,
        'Earlier batch',
        expiresAt: early,
      );
      expect((await productById(product.id)).stock, 3);

      await repository.signInDemo();
      await expectLater(
        repository.inventoryMovements(product.id),
        throwsA(isA<BakeryException>()),
      );
      final order = await repository.placeOrder(
        pickup(product, '41000000-0000-0000-0000-000000000007', quantity: 2),
      );
      expect((await productById(product.id)).stock, 1);

      await repository.signInDemo(admin: true);
      Future<List<InventoryMovement>> movements(String kind) async {
        final history = await repository.inventoryMovements(product.id);
        return history
            .where((entry) => entry.orderId == order.id && entry.kind == kind)
            .toList();
      }

      final sale = await movements('sale');
      expect(
        sale.map((entry) => (entry.delta, entry.expiresAt)),
        unorderedEquals([(-1, early), (-1, late)]),
      );

      await repository.updateOrder(order.id, OrderStatus.cancelled);
      await repository.updateOrder(order.id, OrderStatus.cancelled);
      final restored = await movements('restore');
      expect(
        restored.map((entry) => (entry.delta, entry.expiresAt)),
        unorderedEquals([(1, early), (1, late)]),
      );
      expect((await productById(product.id)).stock, 3);
    },
  );

  test('simultaneous orders competing for stock cannot both succeed', () async {
    await repository.signInDemo(admin: true);
    final product = (await repository.products()).firstWhere((item) {
      return item.stock > 1;
    });
    await repository.adjustStock(product.id, 1 - product.stock, 'Race fixture');
    await repository.signOut();
    await repository.signInDemo();

    Future<BakeryOrder?> attempt(String id) async {
      try {
        return await repository.placeOrder(pickup(product, id));
      } on BakeryException {
        return null;
      }
    }

    final outcomes = await Future.wait([
      attempt('41000000-0000-0000-0000-000000000003'),
      attempt('41000000-0000-0000-0000-000000000004'),
    ]);
    expect(outcomes.whereType<BakeryOrder>(), hasLength(1));
    expect((await productById(product.id)).stock, 0);
  });
}
