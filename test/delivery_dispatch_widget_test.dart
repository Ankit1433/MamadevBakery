import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_bakery/core/providers.dart';
import 'package:smart_bakery/data/demo_repository.dart';
import 'package:smart_bakery/features/admin/admin.dart';
import 'package:smart_bakery/features/delivery/delivery_gateway.dart';

import '../integration_test/support/demo_app.dart';

void main() {
  testWidgets('staff dispatch a society batch and record proof on mobile', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final repository = DemoBakeryRepository(
      await SharedPreferences.getInstance(),
    );
    await repository.signInDemo(admin: true);
    final gateway = _FakeDeliveryGateway();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          repositoryProvider.overrideWithValue(repository),
          deliveryGatewayProvider.overrideWithValue(gateway),
        ],
        child: const MaterialApp(home: AdminScreen()),
      ),
    );
    await tester.pumpAndSettle();
    await tapVisible(tester, find.byTooltip('Open menu'));
    await tapVisible(tester, find.text('Delivery'));

    expect(find.text('Surat society'), findsOneWidget);
    await tapVisible(tester, find.text('Dispatch society batch'));
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Delivery rider'),
      'Rider One',
    );
    await tapVisible(tester, find.text('Save'));
    expect(gateway.dispatched, ['test-a', 'test-b']);
    expect(gateway.rider, 'Rider One');
    expect(find.text('Dispatch society batch'), findsNothing);

    await tapVisible(tester, find.text('Record proof of delivery').first);
    await tapVisible(
      tester,
      find.byType(DropdownButtonFormField<DeliveryProof>),
    );
    await tapVisible(tester, find.text('Delivered to recipient').last);
    await tapVisible(tester, find.text('Save'));
    expect(gateway.proofs.single.orderId, 'test-a');
    expect(gateway.proofs.single.method, DeliveryProof.recipient);
    expect(find.text('Recent delivery proof'), findsOneWidget);
    expect(find.text('Record proof of delivery'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

class _FakeDeliveryGateway implements DeliveryGateway {
  List<String> dispatched = [];
  String rider = '';
  final proofs = <RecordedDeliveryProof>[];

  @override
  Future<DeliveryBoard> board() async => (
    queue: [
      for (final id in ['test-a', 'test-b'])
        if (!proofs.any((proof) => proof.orderId == id))
          (
            id: id,
            address: 'Flat $id, Surat',
            slot: '12 Dec, 13:00–14:00 IST',
            society: 'Surat society',
            slotId: 'surat-window',
            rider: rider,
            reference: '',
            inTransit: dispatched.contains(id),
          ),
    ],
    proofs: [...proofs],
    hasMore: false,
  );

  @override
  Future<void> dispatch(
    List<String> orderIds,
    String rider,
    String reference,
  ) async {
    dispatched = orderIds.toList();
    this.rider = rider;
  }

  @override
  Future<void> complete(String orderId, DeliveryProof proof) async {
    proofs.add((
      orderId: orderId,
      at: DateTime.utc(2026, 12, 12),
      method: proof,
    ));
  }
}
