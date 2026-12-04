import 'dart:convert';
import 'dart:math';

import 'package:shared_preferences/shared_preferences.dart';

import '../../core/models.dart';

const advancedPosBuild = bool.fromEnvironment('ENABLE_ADVANCED_POS');

enum CounterDraftStatus { held, provisional, conflict, synced, cancelled }

String newCounterDraftId() {
  final random = Random.secure();
  final bytes = List.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes
      .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
      '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
}

class CounterItem {
  const CounterItem(this.id, this.name, this.price, this.barcode);

  factory CounterItem.fromProduct(Product product) =>
      CounterItem(product.id, product.name, product.price, product.barcode);

  factory CounterItem.fromJson(Map<String, dynamic> json) => CounterItem(
    json['id'] as String,
    json['name'] as String,
    json['price'] as int,
    json['barcode'] as String,
  );

  final String id, name, barcode;
  final int price;

  Map<String, Object> toJson() => {
    'id': id,
    'name': name,
    'price': price,
    'barcode': barcode,
  };
}

class CounterDraftLine {
  const CounterDraftLine(this.item, this.quantity);

  factory CounterDraftLine.fromJson(Map<String, dynamic> json) =>
      CounterDraftLine(CounterItem.fromJson(json), json['quantity'] as int);

  final CounterItem item;
  final int quantity;

  Map<String, Object> toJson() => {...item.toJson(), 'quantity': quantity};
}

class CounterDraft {
  CounterDraft({
    required this.id,
    required this.date,
    required List<CounterDraftLine> lines,
    required this.status,
    this.message = '',
    this.orderId = '',
  }) : lines = List.unmodifiable(lines);

  factory CounterDraft.fromJson(Map<String, dynamic> json) => CounterDraft(
    id: json['id'] as String,
    date: DateTime.parse(json['date'] as String),
    lines: (json['lines'] as List)
        .map(
          (value) => CounterDraftLine.fromJson(value as Map<String, dynamic>),
        )
        .toList(),
    status: CounterDraftStatus.values.byName(json['status'] as String),
    message: json['message'] as String,
    orderId: json['order_id'] as String,
  );

  final String id, message, orderId;
  final DateTime date;
  final List<CounterDraftLine> lines;
  final CounterDraftStatus status;

  int get total =>
      lines.fold(0, (total, line) => total + line.item.price * line.quantity);

  Map<String, Object> get syncParameters => {
    'p_client_id': id,
    'p_items': {for (final line in lines) line.item.id: line.quantity},
    'p_unit_prices': {for (final line in lines) line.item.id: line.item.price},
  };

  CounterDraft withResult(
    CounterDraftStatus status, {
    String message = '',
    String orderId = '',
  }) => CounterDraft(
    id: id,
    date: date,
    lines: lines,
    status: status,
    message: message,
    orderId: orderId,
  );

  Map<String, Object> toJson() => {
    'id': id,
    'date': date.toUtc().toIso8601String(),
    'lines': lines.map((line) => line.toJson()).toList(),
    'status': status.name,
    'message': message,
    'order_id': orderId,
  };
}

class OfflineCounterStore {
  OfflineCounterStore(String scope, {SharedPreferencesAsync? preferences})
    : _key = 'bakery.pos.v1.$scope',
      _preferences = preferences ?? SharedPreferencesAsync();

  final String _key;
  final SharedPreferencesAsync _preferences;
  static Future<void> _writes = Future.value();

  Future<(bool, List<CounterItem>)> catalog() async {
    final saved = await _preferences.getString('$_key.catalog');
    if (saved == null) return (false, <CounterItem>[]);
    return (
      true,
      (jsonDecode(saved) as List)
          .map((value) => CounterItem.fromJson(value as Map<String, dynamic>))
          .toList(),
    );
  }

  Future<void> cacheCatalog(List<CounterItem> items) => _serialize(
    () => _preferences.setString(
      '$_key.catalog',
      jsonEncode(items.map((item) => item.toJson()).toList()),
    ),
  );

  Future<void> clearCatalog() =>
      _serialize(() => _preferences.remove('$_key.catalog'));

  Future<List<CounterDraft>> drafts() async {
    final saved = await _preferences.getString('$_key.drafts');
    return saved == null
        ? []
        : (jsonDecode(saved) as List)
              .map(
                (value) => CounterDraft.fromJson(value as Map<String, dynamic>),
              )
              .toList();
  }

  Future<void> save(CounterDraft draft) => _serialize(() async {
    final current = await drafts();
    final index = current.indexWhere((entry) => entry.id == draft.id);
    if (index < 0) {
      current.insert(0, draft);
    } else {
      final existing = current[index];
      if (existing.status == CounterDraftStatus.synced ||
          existing.status == CounterDraftStatus.cancelled) {
        return;
      }
      if (existing.status != CounterDraftStatus.held &&
          (draft.status == CounterDraftStatus.held ||
              jsonEncode(existing.syncParameters) !=
                  jsonEncode(draft.syncParameters))) {
        throw StateError(
          'A provisional bill cannot change its submitted items.',
        );
      }
      current[index] = draft;
    }
    // Retain all unresolved drafts. Completed entries remain in the server
    // ledger and this device only needs its recent receipts.
    var synced = 0;
    current.removeWhere(
      (entry) =>
          (entry.status == CounterDraftStatus.synced ||
              entry.status == CounterDraftStatus.cancelled) &&
          ++synced > 25,
    );
    await _writeDrafts(current);
  });

  Future<void> deleteHeld(String id) => _serialize(() async {
    final current = await drafts();
    current.removeWhere(
      (entry) => entry.id == id && entry.status == CounterDraftStatus.held,
    );
    await _writeDrafts(current);
  });

  Future<void> _writeDrafts(List<CounterDraft> drafts) =>
      _preferences.setString(
        '$_key.drafts',
        jsonEncode(drafts.map((draft) => draft.toJson()).toList()),
      );

  static Future<void> _serialize(Future<void> Function() action) {
    final result = _writes.then((_) => action());
    _writes = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }
}

/// Persists only confirmed retail requests, so a lost response can be replayed
/// with the same idempotency key on the same staff account after a restart.
class RetailRequestStore {
  RetailRequestStore(String scope, String action)
    : _key = 'retail.pending.v1.$scope.$action';

  final String _key;
  final _preferences = SharedPreferencesAsync();

  Future<Map<String, dynamic>?> read() async {
    final data = await _preferences.getString(_key);
    if (data == null) return null;
    return Map<String, dynamic>.from(jsonDecode(data) as Map);
  }

  Future<void> save(Map<String, dynamic> request) =>
      _preferences.setString(_key, jsonEncode(request));

  Future<void> clear() => _preferences.remove(_key);
}

/// Shortcuts are personal to this clerk and till. Sales always recheck the
/// current product and its available stock before a shortcut is accepted.
class CounterShortcutStore {
  CounterShortcutStore(String scope, {SharedPreferencesAsync? preferences})
    : _key = 'bakery.pos.v1.$scope.shortcuts',
      _preferences = preferences ?? SharedPreferencesAsync();

  final String _key;
  final SharedPreferencesAsync _preferences;
  Future<void> _writes = Future.value();

  Future<List<String>> favorites() async {
    final ids = await _preferences.getStringList(_key) ?? const [];
    return ids.toSet().take(8).toList();
  }

  Future<void> save(List<String> favorites) {
    final snapshot = favorites.toSet().take(8).toList();
    final write = _writes.then(
      (_) => _preferences.setStringList(_key, snapshot),
    );
    _writes = write.catchError((Object _) {});
    return write;
  }
}
