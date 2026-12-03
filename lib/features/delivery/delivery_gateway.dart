import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/providers.dart';

enum DeliveryProof {
  recipient('Delivered to recipient', 'recipient'),
  handoff('Handed to an authorized person', 'authorized_handoff'),
  safePlace('Left in the agreed safe place', 'safe_place');

  const DeliveryProof(this.label, this.value);
  final String label, value;
}

typedef DispatchOrder = ({
  String id,
  String address,
  String slot,
  String? society,
  String? slotId,
  String rider,
  String reference,
  bool inTransit,
});

typedef RecordedDeliveryProof = ({
  String orderId,
  DateTime at,
  DeliveryProof method,
});

typedef DeliveryBoard = ({
  List<DispatchOrder> queue,
  List<RecordedDeliveryProof> proofs,
  bool hasMore,
});

abstract interface class DeliveryGateway {
  Future<DeliveryBoard> board();
  Future<void> dispatch(List<String> orderIds, String rider, String reference);
  Future<void> complete(String orderId, DeliveryProof proof);
}

class ManualDeliveryGateway implements DeliveryGateway {
  const ManualDeliveryGateway(this.client);
  final SupabaseClient client;

  @override
  Future<DeliveryBoard> board() async {
    final data = await client.rpc('list_delivery_operations') as Map;
    return (
      queue: [
        for (final row in data['queue'] as List)
          (
            id: row['id'] as String,
            address: row['address'] as String,
            slot: row['slot'] as String,
            society: row['society'] as String?,
            slotId: row['delivery_slot_id'] as String?,
            rider: row['rider'] as String,
            reference: row['courier_reference'] as String,
            inTransit: row['status'] == 'out_for_delivery',
          ),
      ],
      proofs: [
        for (final row in data['proofs'] as List)
          (
            orderId: row['order_id'] as String,
            at: DateTime.parse(row['proof_recorded_at'] as String),
            method: DeliveryProof.values.firstWhere(
              (proof) => proof.value == row['proof_method'],
            ),
          ),
      ],
      hasMore: data['has_more'] == true,
    );
  }

  @override
  Future<void> dispatch(
    List<String> orderIds,
    String rider,
    String reference,
  ) async {
    await client.rpc(
      'dispatch_manual_deliveries',
      params: {
        'p_order_ids': orderIds,
        'p_rider': rider,
        'p_reference': reference,
      },
    );
  }

  @override
  Future<void> complete(String orderId, DeliveryProof proof) async {
    await client.rpc(
      'complete_manual_delivery',
      params: {'p_order_id': orderId, 'p_proof_method': proof.value},
    );
  }
}

final deliveryGatewayProvider = Provider<DeliveryGateway?>((ref) {
  final client = ref.watch(connectedClientProvider);
  return client == null ? null : ManualDeliveryGateway(client);
});
