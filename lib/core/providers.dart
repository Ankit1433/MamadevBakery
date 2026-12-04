import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'models.dart';
import 'repository.dart';

final repositoryProvider = Provider<BakeryRepository>(
  (_) => throw UnimplementedError(),
);
final userProvider = StreamProvider<BakeryUser?>(
  (ref) => ref.watch(repositoryProvider).watchUser(),
);
final categoriesProvider = FutureProvider<List<Category>>(
  (ref) => ref.watch(repositoryProvider).categories(),
);
final productsProvider = FutureProvider<List<Product>>(
  (ref) => ref.watch(repositoryProvider).products(),
);
final zonesProvider = FutureProvider<List<DeliveryZone>>(
  (ref) => ref.watch(repositoryProvider).zones(),
);
final addressesProvider = FutureProvider<List<Address>>((ref) {
  final user = ref.watch(userProvider).valueOrNull;
  return user == null
      ? Future.value([])
      : ref.watch(repositoryProvider).addresses();
});
final ordersProvider = StreamProvider<List<BakeryOrder>>((ref) {
  final user = ref.watch(userProvider).valueOrNull;
  return user == null
      ? Stream.value([])
      : ref.watch(repositoryProvider).watchOrders();
});
final adminOrdersProvider = StreamProvider<List<BakeryOrder>>((ref) {
  final user = ref.watch(userProvider).valueOrNull;
  return user?.can('orders') == true
      ? ref.watch(repositoryProvider).watchOrders(all: true)
      : Stream.value([]);
});
final adminProductsProvider = FutureProvider<List<Product>>((ref) {
  final user = ref.watch(userProvider).valueOrNull;
  return ref
      .watch(repositoryProvider)
      .products(includeInactive: user?.can('inventory') == true);
});
final adminZonesProvider = FutureProvider<List<DeliveryZone>>(
  (ref) => ref.watch(repositoryProvider).zones(includeInactive: true),
);

const bakeryName = String.fromEnvironment(
  'BAKERY_NAME',
  defaultValue: 'The Neighbourhood Bakery',
);
const bakeryLocation = 'Udhna Teen Rasta, Surat';
const supportWhatsApp = String.fromEnvironment('BAKERY_WHATSAPP');

/// Null for the local demo. Connected features use the signed-in user's client.
final connectedClientProvider = Provider<SupabaseClient?>((_) => null);

class StorefrontSettings {
  const StorefrontSettings({
    this.name = bakeryName,
    this.whatsApp = supportWhatsApp,
    this.address = bakeryLocation,
    this.hours = '',
    this.expiryAlertDays = 7,
    this.acceptingOrders = true,
  });

  factory StorefrontSettings.fromJson(Map<String, dynamic> data) {
    String value(String key, String fallback) {
      final field = data[key];
      return field is String && field.trim().isNotEmpty ? field : fallback;
    }

    return StorefrontSettings(
      name: value('name', bakeryName),
      whatsApp: value('whatsapp', supportWhatsApp),
      address: value('address', bakeryLocation),
      hours: value('hours', ''),
      acceptingOrders: data['accepting_orders'] != false,
      expiryAlertDays: (data['expiry_alert_days'] as num?)?.toInt() ?? 7,
    );
  }

  final String name, whatsApp, address, hours;
  final bool acceptingOrders;
  final int expiryAlertDays;
}

final storefrontProvider = FutureProvider<StorefrontSettings>((ref) async {
  final client = ref.watch(connectedClientProvider);
  if (client == null) return const StorefrontSettings();
  final settings = await client.rpc('get_storefront_settings');
  return StorefrontSettings.fromJson(
    Map<String, dynamic>.from(settings as Map),
  );
});

final storeNameProvider = Provider<String>(
  (ref) => ref.watch(storefrontProvider).valueOrNull?.name ?? bakeryName,
);
final storeWhatsAppProvider = Provider<String>(
  (ref) =>
      ref.watch(storefrontProvider).valueOrNull?.whatsApp ?? supportWhatsApp,
);
final storeAddressProvider = Provider<String>(
  (ref) => ref.watch(storefrontProvider).valueOrNull?.address ?? bakeryLocation,
);
