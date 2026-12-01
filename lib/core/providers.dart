import 'package:flutter_riverpod/flutter_riverpod.dart';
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
  return user?.isAdmin == true
      ? ref.watch(repositoryProvider).watchOrders(all: true)
      : Stream.value([]);
});
final adminProductsProvider = FutureProvider<List<Product>>(
  (ref) => ref.watch(repositoryProvider).products(includeInactive: true),
);
final adminZonesProvider = FutureProvider<List<DeliveryZone>>(
  (ref) => ref.watch(repositoryProvider).zones(includeInactive: true),
);

const bakeryName = String.fromEnvironment(
  'BAKERY_NAME',
  defaultValue: 'The Neighbourhood Bakery',
);
const bakeryLocation = 'Udhna Teen Rasta, Surat';
const supportWhatsApp = String.fromEnvironment('BAKERY_WHATSAPP');
