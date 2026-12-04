import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../core/models.dart';
import '../core/repository.dart';
import 'product_image.dart';
import 'records.dart';

class SupabaseBakeryRepository implements BakeryRepository {
  SupabaseBakeryRepository(this._client);

  final SupabaseClient _client;
  BakeryUser? _user;
  int _orderSubscription = 0;

  @override
  bool get isDemo => false;

  @override
  BakeryUser? get currentUser {
    final auth = _client.auth.currentUser;
    return auth == null
        ? null
        : _user?.id == auth.id
        ? _user
        : _basicUser(auth);
  }

  BakeryUser _basicUser(User auth) => BakeryUser(
    auth.id,
    auth.email ?? '',
    name: switch (auth.userMetadata?['name']) {
      final String name => name,
      _ => '',
    },
  );

  Future<BakeryUser?> _session(User? auth) async {
    if (auth == null) return _user = null;
    final basic = _basicUser(auth);
    final (access, profile) = await (
      _staffAccess(),
      _client.from('profiles').select('name').eq('id', auth.id).maybeSingle(),
    ).wait;
    final user = BakeryUser(
      basic.id,
      basic.email,
      isAdmin: access.admin,
      staffRole: access.role,
      staffCapabilities: access.capabilities,
      name: profile?['name'] as String? ?? basic.name,
    );
    if (_client.auth.currentUser?.id != auth.id) return currentUser;
    return _user = user;
  }

  Future<({bool admin, String? role, Set<String> capabilities})>
  _staffAccess() async {
    try {
      final response = await _client.rpc('staff_access');
      final role = response is Map ? response['role'] : null;
      if (role is! String ||
          !const {
            'owner',
            'administrator',
            'cashier',
            'inventory',
          }.contains(role)) {
        return (admin: false, role: null, capabilities: const <String>{});
      }
      final values = (response as Map)['capabilities'];
      return (
        admin: role == 'owner' || role == 'administrator',
        role: role,
        capabilities: Set.unmodifiable(
          values is List ? values.whereType<String>() : const <String>[],
        ),
      );
    } on PostgrestException catch (error) {
      if (error.code != 'PGRST202' && error.code != '42883') rethrow;
      return (
        admin: await _client.rpc('is_admin') == true,
        role: null,
        capabilities: const <String>{},
      );
    }
  }

  @override
  Stream<BakeryUser?> watchUser() => _client.auth.onAuthStateChange.asyncMap(
    (event) => _session(event.session?.user),
  );

  @override
  Future<void> signIn(String email, String password) async {
    await _authenticate(
      () => _client.auth.signInWithPassword(
        email: email.trim(),
        password: password,
      ),
    );
    unawaited(_recordStaffLogin());
  }

  Future<void> _recordStaffLogin() async {
    try {
      await _client
          .rpc('record_staff_login')
          .timeout(const Duration(seconds: 5));
    } on Exception {
      // Legacy schemas and interrupted connections leave authentication usable.
    }
  }

  @override
  Future<void> signUp(String email, String password, String name) =>
      _authenticate(
        () => _client.auth.signUp(
          email: email.trim(),
          password: password,
          data: {'name': name.trim()},
        ),
      );

  Future<void> _authenticate(Future<AuthResponse> Function() action) async {
    try {
      await action();
    } on AuthException catch (error) {
      final message = switch (error.code) {
        'invalid_credentials' => 'Check your email and password and try again.',
        'email_not_confirmed' => 'Confirm your email, then sign in.',
        'weak_password' => 'Choose a stronger password.',
        'email_address_invalid' => 'Enter a valid email address.',
        'over_email_send_rate_limit' || 'over_request_rate_limit' =>
          'Too many attempts. Wait a few minutes and try again.',
        _ => 'We could not sign you in. Check your details and try again.',
      };
      throw BakeryException(message);
    }
  }

  @override
  Future<void> signOut() => _client.auth.signOut();

  @override
  Future<void> signInDemo({bool admin = false}) async =>
      throw const BakeryException(
        'Demo accounts are available in the local demo.',
      );

  @override
  Future<List<Category>> categories() async => readList(
    await _client.from('categories').select('id,name,image').order('name'),
    readCategory,
  );

  @override
  Future<List<Product>> products({bool includeInactive = false}) async =>
      readList(
        await _rpc('list_products', {'p_include_inactive': includeInactive}),
        readProduct,
      );

  @override
  Future<List<DeliveryZone>> zones({bool includeInactive = false}) async {
    final query = _client.from('delivery_zones').select();
    return readList(
      await (includeInactive ? query : query.eq('active', true)).order('name'),
      readZone,
    );
  }

  @override
  Future<List<Address>> addresses() async => readList(
    await _client.from('customer_addresses').select().order('label'),
    readAddress,
  );

  @override
  Future<void> saveAddress(Address address) async {
    final user =
        currentUser ??
        (throw const BakeryException('Sign in to save an address.'));
    final row = writeAddress(address);
    if (address.id.isEmpty) {
      await _client.from('customer_addresses').insert({
        ...row,
        'user_id': user.id,
      });
    } else {
      await _client.from('customer_addresses').upsert({
        ...row,
        'user_id': user.id,
      });
    }
  }

  @override
  Future<void> deleteAddress(String id) async {
    final user =
        currentUser ??
        (throw const BakeryException('Sign in to manage your addresses.'));
    await _client
        .from('customer_addresses')
        .delete()
        .eq('id', id)
        .eq('user_id', user.id);
  }

  @override
  Future<Quote> quote(CheckoutRequest request) async => readQuote(
    object(await _rpc('quote_order', {'p_request': writeRequest(request)})),
  );

  @override
  Future<BakeryOrder> placeOrder(CheckoutRequest request) async => readOrder(
    object(await _rpc('place_order', {'p_request': writeRequest(request)})),
  );

  @override
  Stream<List<BakeryOrder>> watchOrders({bool all = false}) {
    final user = currentUser;
    if (user == null) return Stream.value([]);

    final refreshes = StreamController<void>();
    late final RealtimeChannel channel;
    Timer? fallback;
    var active = true;

    void refresh() {
      if (active) refreshes.add(null);
    }

    refreshes.onListen = () {
      channel = _client.channel('bakery-orders-${_orderSubscription++}');
      channel
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'orders',
            filter: all
                ? null
                : PostgresChangeFilter(
                    type: PostgresChangeFilterType.eq,
                    column: 'user_id',
                    value: user.id,
                  ),
            callback: (_) => refresh(),
          )
          .subscribe((status, _) {
            if (!active) return;
            if (status == RealtimeSubscribeStatus.subscribed) {
              fallback?.cancel();
              fallback = null;
              refresh();
            } else {
              // Keep order tracking available when a network blocks WebSockets.
              fallback ??= Timer.periodic(
                const Duration(seconds: 30),
                (_) => refresh(),
              );
            }
          });
      refresh();
    };
    refreshes.onCancel = () async {
      active = false;
      fallback?.cancel();
      unawaited(refreshes.close());
      await _client.removeChannel(channel);
    };
    return refreshes.stream.asyncMap(
      (_) async =>
          readList(await _rpc('list_orders', {'p_all': all}), readOrder),
    );
  }

  @override
  Future<void> saveProduct(Product product) =>
      _rpc('save_product', {'p_product': writeProduct(product)});

  @override
  Future<void> saveCategory(Category category) =>
      _rpc('save_category', {'p_category': writeCategory(category)});

  @override
  Future<List<InventoryMovement>> inventoryMovements(String productId) async =>
      readList(
        await _rpc('list_inventory_movements', {'p_product_id': productId}),
        readInventoryMovement,
      );

  @override
  Future<void> adjustStock(
    String productId,
    int delta,
    String reason, {
    DateTime? expiresAt,
  }) => _rpc('adjust_stock', {
    'p_product_id': productId,
    'p_delta': delta,
    'p_reason': reason,
    'p_expires_at': expiresAt?.toUtc().toIso8601String(),
  });

  @override
  Future<String> uploadImage(String name, Uint8List bytes) async {
    final image = validateProductImage(name, bytes);
    final random = Random.secure();
    final key = List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final path = 'catalogue/$key.${image.extension}';
    final bucket = _client.storage.from('product-images');
    await bucket.uploadBinary(
      path,
      bytes,
      fileOptions: FileOptions(contentType: image.mime),
    );
    return bucket.getPublicUrl(path);
  }

  @override
  Future<void> saveZone(DeliveryZone zone) =>
      _rpc('save_zone', {'p_zone': writeZone(zone)});

  @override
  Future<void> updateOrder(String id, OrderStatus status) =>
      _rpc('update_order', {'p_id': id, 'p_status': enumValue(status)});

  @override
  Future<void> markPaid(String id) => _rpc('mark_paid', {'p_id': id});

  @override
  Future<void> assignDelivery(String id, String rider, String reference) =>
      _rpc('assign_delivery', {
        'p_id': id,
        'p_rider': rider,
        'p_reference': reference,
      });

  Future<dynamic> _rpc(String name, Map<String, dynamic> params) async {
    try {
      return await _client.rpc(name, params: params);
    } on PostgrestException catch (error) {
      if (const {'P0001', '42501', '22023', 'P0002'}.contains(error.code)) {
        throw BakeryException(error.message);
      }
      rethrow;
    }
  }
}
