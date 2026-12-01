import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/models.dart';

const _maxCartQuantity = 99;

int orderableQuantity(Product product) =>
    product.active ? product.stock.clamp(0, _maxCartQuantity) : 0;

final cartProvider = StateNotifierProvider<CartController, Map<String, int>>(
  (ref) => CartController(),
);

class CartController extends StateNotifier<Map<String, int>> {
  CartController({SharedPreferences? preferences})
    : _preferences =
          preferences == null
              ? SharedPreferences.getInstance()
              : Future.value(preferences),
      super(const {}) {
    unawaited(_restore());
  }

  static const _storageKey = 'bakery.customer.cart';
  final Future<SharedPreferences> _preferences;
  Future<void> _writes = Future.value();
  bool _changed = false;

  Future<void> _restore() async {
    try {
      final stored = (await _preferences).getString(_storageKey);
      if (stored == null || !mounted || _changed) return;
      final decoded = jsonDecode(stored);
      if (decoded is! Map<String, dynamic>) return;
      state = Map.unmodifiable({
        for (final entry in decoded.entries)
          if (entry.value is int &&
              entry.value > 0 &&
              entry.value <= _maxCartQuantity)
            entry.key: entry.value as int,
      });
    } catch (_) {
      // The cart still works in memory if local storage is unavailable.
    }
  }

  void _replace(Map<String, int> next) {
    _changed = true;
    state = Map.unmodifiable(next);
    final encoded = jsonEncode(next);
    _writes = _writes.then((_) async {
      try {
        await (await _preferences).setString(_storageKey, encoded);
      } catch (_) {
        // Keep the in-memory cart usable if local storage fails.
      }
    });
  }

  void add(Product product, {int quantity = 1}) {
    if (quantity <= 0 || !product.active) return;
    final current = state[product.id] ?? 0;
    if (current >= orderableQuantity(product)) return;
    setQuantity(product, current + quantity);
  }

  void setQuantity(Product product, int next) {
    final maximum = orderableQuantity(product);
    final quantity = next.clamp(0, maximum);
    _replace(
      {...state, product.id: quantity}..removeWhere((_, value) => value == 0),
    );
  }

  void remove(String id) => _replace({...state}..remove(id));

  void clear() => _replace({});

  void removeOrderedItems(Map<String, int> items) {
    _replace(
      {
        for (final entry in state.entries)
          entry.key: entry.value - (items[entry.key] ?? 0),
      }..removeWhere((_, quantity) => quantity <= 0),
    );
  }

  int repeat(List<OrderLine> lines, List<Product> products) {
    final byId = {for (final product in products) product.id: product};
    final next = {...state};
    var omitted = 0;
    for (final line in lines) {
      final product = byId[line.productId];
      if (product == null || !product.active || product.stock <= 0) {
        omitted += line.quantity;
        continue;
      }
      final current = next[line.productId] ?? 0;
      final remaining = (orderableQuantity(product) - current).clamp(
        0,
        _maxCartQuantity,
      );
      final added = line.quantity.clamp(0, remaining);
      if (added > 0) next[line.productId] = current + added;
      omitted += line.quantity - added;
    }
    _replace(next);
    return omitted;
  }
}
