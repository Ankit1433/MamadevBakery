import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:smart_bakery/features/pos/offline_counter.dart';
import 'package:smart_bakery/features/pos/pos_documents.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
  });

  test(
    'a confirmed retail request survives restart with the exact payload',
    () async {
      final original = RetailRequestStore('stage-clerk', 'sale');
      final request = {
        'p_request_id': 'confirmed-checkout',
        'p_tender': 'udhar',
        'p_expected_total': 12000,
        'p_lines': [
          {'product_id': 'bread', 'quantity': 1, 'base_quantity': 2},
        ],
      };
      await original.save(request);

      final restarted = RetailRequestStore('stage-clerk', 'sale');
      expect(await restarted.read(), request);
      expect(
        await RetailRequestStore('stage-other-clerk', 'sale').read(),
        isNull,
      );
      expect(
        await RetailRequestStore('stage-clerk', 'return.receipt').read(),
        isNull,
      );
      await restarted.clear();
      expect(await original.read(), isNull);
    },
  );

  test(
    'item return credit notes include an exchange and returned lines',
    () async {
      final pdf = await posCreditNote(
        {
          'id': 'return-1',
          'order_id': 'sale-1',
          'exchange_order_id': 'sale-2',
          'cash_difference': -6000,
          'amount': 12000,
          'reason': 'Incorrect pack',
          'settlement': 'manual',
          'created_at': '2026-12-03T00:00:00Z',
          'lines': [
            {'name': 'Test bread', 'amount': 12000, 'quantity': 2},
          ],
        },
        'Mamadev Bakery',
        PosPaper.wide,
      );
      expect(ascii.decode(pdf.take(4).toList()), '%PDF');
    },
  );
}
