abstract final class BakeryRoutes {
  static const home = '/';
  static const categories = '/categories';
  static const cart = '/cart';
  static const checkout = '/checkout';
  static const orders = '/orders';
  static const profile = '/profile';
  static const admin = '/admin';
  static String product(String id) => '/product/${Uri.encodeComponent(id)}';
  static String order(String id) => '/orders/${Uri.encodeComponent(id)}';
}
