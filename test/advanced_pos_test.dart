import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';
import 'package:shared_preferences_platform_interface/types.dart';
import 'package:smart_bakery/core/models.dart';
import 'package:smart_bakery/features/pos/offline_counter.dart';
import 'package:smart_bakery/features/pos/pos_documents.dart';

final class _InterruptiblePreferences extends InMemorySharedPreferencesAsync {
  _InterruptiblePreferences() : super.empty();

  bool interruptNextSave = false;

  @override
  Future<bool> setString(
    String key,
    String value,
    SharedPreferencesOptions options,
  ) {
    if (interruptNextSave) {
      interruptNextSave = false;
      return Future.error(StateError('Preferences write interrupted'));
    }
    return super.setString(key, value, options);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const product = CounterItem('product-id', 'Plain bread', 5000, '7418529');

  CounterDraft draft(CounterDraftStatus status, int quantity) => CounterDraft(
    id: 'offline-test',
    date: DateTime.utc(2026, 12, 3),
    lines: [CounterDraftLine(product, quantity)],
    status: status,
  );

  setUp(() {
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
  });

  test(
    'drafts survive a repository reload with their expected unit prices',
    () async {
      final first = OfflineCounterStore('staff');
      await first.cacheCatalog([product]);
      await first.save(draft(CounterDraftStatus.held, 1));
      await first.save(draft(CounterDraftStatus.held, 2));
      final restored = OfflineCounterStore('staff');
      final (enabled, items) = await restored.catalog();
      expect(enabled, true);
      expect(items.single.name, 'Plain bread');
      final held = (await restored.drafts()).single;
      expect(held.total, 10000);
      expect(held.syncParameters, {
        'p_client_id': 'offline-test',
        'p_items': {'product-id': 2},
        'p_unit_prices': {'product-id': 5000},
      });
      final other = OfflineCounterStore('other-account');
      expect(await other.drafts(), isEmpty);
      expect((await other.catalog()).$1, false);
    },
  );

  test(
    'a submitted draft stays immutable and terminal results resist stale writes',
    () async {
      final store = OfflineCounterStore('staff');
      final provisional = draft(CounterDraftStatus.provisional, 2);
      await store.save(provisional);
      await expectLater(
        store.save(draft(CounterDraftStatus.provisional, 3)),
        throwsStateError,
      );
      await store.deleteHeld(provisional.id);
      final submitted = (await store.drafts()).single;
      expect(submitted.total, 10000);
      await store.save(
        submitted.withResult(CounterDraftStatus.synced, orderId: 'order-id'),
      );
      await store.save(submitted.withResult(CounterDraftStatus.conflict));
      final accepted = (await store.drafts()).single;
      expect(accepted.status, CounterDraftStatus.synced);
      expect(accepted.orderId, 'order-id');
    },
  );

  test(
    'a reopened till retains the request after an interrupted receipt write',
    () async {
      final platform = _InterruptiblePreferences();
      SharedPreferencesAsyncPlatform.instance = platform;
      final till = OfflineCounterStore('staff');
      final pending = draft(CounterDraftStatus.provisional, 2);
      await till.save(pending);
      platform.interruptNextSave = true;
      await expectLater(
        till.save(
          pending.withResult(CounterDraftStatus.synced, orderId: 'order-id'),
        ),
        throwsStateError,
      );

      final persisted = await platform.getPreferences(
        const GetPreferencesParameters(filter: PreferencesFilters()),
        const SharedPreferencesOptions(),
      );
      SharedPreferencesAsyncPlatform.instance =
          InMemorySharedPreferencesAsync.withData(persisted);
      final reopenedTill = OfflineCounterStore('staff');
      final retry = (await reopenedTill.drafts()).single;
      expect(retry.status, CounterDraftStatus.provisional);
      expect(retry.syncParameters, pending.syncParameters);

      await reopenedTill.save(
        retry.withResult(CounterDraftStatus.synced, orderId: 'order-id'),
      );
      final completed = (await reopenedTill.drafts()).single;
      expect(completed.status, CounterDraftStatus.synced);
      expect(completed.orderId, 'order-id');
    },
  );

  test('draft identifiers are random version-4 UUIDs', () {
    final ids = List.generate(50, (_) => newCounterDraftId());
    expect(ids.toSet().length, 50);
    expect(
      ids.every(
        RegExp(
          r'^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$',
        ).hasMatch,
      ),
      true,
    );
  });

  test('both roll sizes export a label and both receipt types', () async {
    final order = BakeryOrder(
      id: 'order-123',
      createdAt: DateTime.utc(2026, 12, 3),
      fulfillment: Fulfillment.counter,
      status: OrderStatus.delivered,
      paid: true,
      quote: const Quote(10000, 0),
      lines: [const OrderLine('product-id', 'Plain bread', 2, 5000)],
    );
    for (final size in PosPaper.values) {
      final pdfs = await Future.wait([
        posBarcodeLabel(product, size),
        posThermalReceipt(order, 'Bakery', size),
        posProvisionalReceipt(
          draft(CounterDraftStatus.provisional, 2),
          'Bakery',
          size,
        ),
      ]);
      for (final pdf in pdfs) {
        expect(ascii.decode(pdf.take(4).toList()), '%PDF');
        expect(pdf.length, greaterThan(1000));
      }
    }
    expect(printablePosBarcode('123\u001b@'), false);
    expect(printablePosBarcode(''), false);
  });
}
