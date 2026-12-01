import 'dart:typed_data';

import 'models.dart';

abstract interface class BakeryRepository {
  bool get isDemo;
  BakeryUser? get currentUser;
  Stream<BakeryUser?> watchUser();
  Future<void> signIn(String email, String password);
  Future<void> signUp(String email, String password, String name);
  Future<void> signOut();
  Future<void> signInDemo({bool admin = false});

  Future<List<Category>> categories();
  Future<List<Product>> products({bool includeInactive = false});
  Future<List<DeliveryZone>> zones({bool includeInactive = false});
  Future<List<Address>> addresses();
  Future<void> saveAddress(Address address);
  Future<void> deleteAddress(String id);
  Future<Quote> quote(CheckoutRequest request);
  Future<BakeryOrder> placeOrder(CheckoutRequest request);
  Stream<List<BakeryOrder>> watchOrders({bool all = false});

  Future<void> saveProduct(Product product);
  Future<void> saveCategory(Category category);
  Future<List<InventoryMovement>> inventoryMovements(String productId);
  Future<void> adjustStock(
    String productId,
    int delta,
    String reason, {
    DateTime? expiresAt,
  });
  Future<String> uploadImage(String name, Uint8List bytes);
  Future<void> saveZone(DeliveryZone zone);
  Future<void> updateOrder(String id, OrderStatus status);
  Future<void> markPaid(String id);
  Future<void> assignDelivery(String id, String rider, String reference);
}
