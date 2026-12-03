part of 'admin.dart';

final _dispatchBoard = FutureProvider.autoDispose<DeliveryBoard>(
  (ref) => ref.watch(deliveryGatewayProvider)!.board(),
);

class _DeliveryOperations extends ConsumerStatefulWidget {
  const _DeliveryOperations({required this.copy});
  final _Copy copy;

  @override
  ConsumerState<_DeliveryOperations> createState() =>
      _DeliveryOperationsState();
}

class _DeliveryOperationsState extends ConsumerState<_DeliveryOperations> {
  bool _showZones = false;

  @override
  Widget build(BuildContext context) {
    final gateway = ref.watch(deliveryGatewayProvider);
    if (gateway == null) return _Zones(copy: widget.copy);
    final copy = _DeliveryCopy(widget.copy.gujarati);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            ChoiceChip(
              label: Text(copy('Dispatch board')),
              selected: !_showZones,
              onSelected: (_) => setState(() => _showZones = false),
            ),
            ChoiceChip(
              label: Text(copy('Delivery zones')),
              selected: _showZones,
              onSelected: (_) => setState(() => _showZones = true),
            ),
            if (!_showZones)
              TextButton.icon(
                onPressed: () => ref.invalidate(_dispatchBoard),
                icon: const Icon(Icons.refresh),
                label: Text(copy('Refresh deliveries')),
              ),
          ],
        ),
        const SizedBox(height: 12),
        if (_showZones)
          _Zones(copy: copy)
        else
          _Read(
            value: ref.watch(_dispatchBoard),
            retry: () => ref.invalidate(_dispatchBoard),
            copy: copy,
            builder: (board) => _buildBoard(board, gateway, copy),
          ),
      ],
    );
  }

  Widget _buildBoard(
    DeliveryBoard board,
    DeliveryGateway gateway,
    _DeliveryCopy copy,
  ) {
    final ready = <String, List<DispatchOrder>>{};
    final inTransit = <DispatchOrder>[];
    for (final order in board.queue) {
      if (order.inTransit) {
        inTransit.add(order);
      } else {
        final group = order.society != null ? order.slotId : null;
        (ready[group ?? order.id] ??= []).add(order);
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Heading(
          title: copy('Ready to dispatch'),
          subtitle: copy('Pack orders before assigning a rider.'),
        ),
        if (ready.isEmpty) _Panel(child: _Empty(copy('No packed deliveries.'))),
        for (final orders in ready.values)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _Panel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (orders.first.society case final society?)
                    _PanelTitle(society),
                  for (final order in orders) _DispatchCard(order: order),
                  const SizedBox(height: 6),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.local_shipping_outlined),
                    label: Text(
                      copy(
                        orders.length > 1
                            ? 'Dispatch society batch'
                            : 'Dispatch order',
                      ),
                    ),
                    onPressed: () => _startDispatch(gateway, orders, copy),
                  ),
                ],
              ),
            ),
          ),
        const SizedBox(height: 16),
        _PanelTitle(copy('Out for delivery')),
        const SizedBox(height: 8),
        if (inTransit.isEmpty)
          _Panel(child: _Empty(copy('No deliveries in transit.'))),
        for (final order in inTransit)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _Panel(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _DispatchCard(order: order),
                  const SizedBox(height: 6),
                  OutlinedButton.icon(
                    icon: const Icon(Icons.task_alt),
                    label: Text(copy('Record proof of delivery')),
                    onPressed: () => _completeDelivery(gateway, order.id, copy),
                  ),
                ],
              ),
            ),
          ),
        if (board.hasMore)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(
              copy(
                'Showing the oldest deliveries. Refresh after processing them.',
              ),
            ),
          ),
        if (board.proofs.isNotEmpty) ...[
          const SizedBox(height: 16),
          _PanelTitle(copy('Recent delivery proof')),
          const SizedBox(height: 8),
          _Panel(
            child: Column(
              children: [
                for (final proof in board.proofs)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(_orderNumber(proof.orderId)),
                    subtitle: Text(
                      '${copy(proof.method.label)} · ${_dateTimeLabel(proof.at)}',
                    ),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Future<void> _startDispatch(
    DeliveryGateway gateway,
    List<DispatchOrder> orders,
    _DeliveryCopy copy,
  ) async {
    final saved = await _showAdminDialog<bool>(
      context: context,
      builder: (_) =>
          _DispatchBatchEditor(orders: orders, copy: copy, gateway: gateway),
    );
    if (mounted && saved == true) ref.invalidate(_dispatchBoard);
  }

  Future<void> _completeDelivery(
    DeliveryGateway gateway,
    String orderId,
    _DeliveryCopy copy,
  ) async {
    DeliveryProof? proof;
    final saved = await _showAdminDialog<bool>(
      context: context,
      builder: (_) => _AdminForm(
        copy: copy,
        title: copy('Record proof of delivery'),
        fields: [
          Text(_orderNumber(orderId)),
          DropdownButtonFormField<DeliveryProof>(
            isExpanded: true,
            decoration: InputDecoration(labelText: copy('Delivery proof')),
            items: [
              for (final method in DeliveryProof.values)
                DropdownMenuItem(
                  value: method,
                  child: Text(copy(method.label)),
                ),
            ],
            onChanged: (value) => proof = value,
            validator: (value) =>
                value == null ? copy('Select a delivery proof method.') : null,
          ),
        ],
        onSave: () => gateway.complete(orderId, proof!),
      ),
    );
    if (mounted && saved == true) ref.invalidate(_dispatchBoard);
  }
}

class _DispatchCard extends StatelessWidget {
  const _DispatchCard({required this.order});
  final DispatchOrder order;

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: EdgeInsets.zero,
    title: Text(_orderNumber(order.id)),
    subtitle: Text(
      [
        if (order.slot.isNotEmpty) order.slot,
        if (order.address.isNotEmpty) order.address,
        if (order.rider.isNotEmpty || order.reference.isNotEmpty)
          [
            if (order.rider.isNotEmpty) order.rider,
            if (order.reference.isNotEmpty) order.reference,
          ].join(' · '),
      ].join('\n'),
    ),
  );
}

class _DispatchBatchEditor extends StatefulWidget {
  const _DispatchBatchEditor({
    required this.orders,
    required this.copy,
    required this.gateway,
  });

  final List<DispatchOrder> orders;
  final _DeliveryCopy copy;
  final DeliveryGateway gateway;

  @override
  State<_DispatchBatchEditor> createState() => _DispatchBatchEditorState();
}

class _DispatchBatchEditorState extends State<_DispatchBatchEditor> {
  late final _rider = TextEditingController(
    text: _common(widget.orders.map((order) => order.rider)),
  );
  late final _reference = TextEditingController(
    text: _common(widget.orders.map((order) => order.reference)),
  );

  String _common(Iterable<String> values) {
    final unique = values.toSet();
    return unique.length == 1 ? unique.single : '';
  }

  @override
  void dispose() {
    _rider.dispose();
    _reference.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final copy = widget.copy;
    return _AdminForm(
      copy: copy,
      title: copy(
        widget.orders.length > 1 ? 'Dispatch society batch' : 'Dispatch order',
      ),
      fields: [
        Text(widget.orders.map((order) => _orderNumber(order.id)).join(', ')),
        TextFormField(
          controller: _rider,
          maxLength: 120,
          decoration: InputDecoration(labelText: copy('Delivery rider')),
        ),
        TextFormField(
          controller: _reference,
          maxLength: 200,
          decoration: InputDecoration(labelText: copy('Courier reference')),
        ),
      ],
      onSave: () {
        final rider = _rider.text.trim();
        final reference = _reference.text.trim();
        if (rider.isEmpty && reference.isEmpty) {
          throw BakeryException(copy('Enter a rider or courier reference.'));
        }
        return widget.gateway.dispatch(
          widget.orders.map((order) => order.id).toList(),
          rider,
          reference,
        );
      },
    );
  }
}

class _DeliveryCopy extends _Copy {
  const _DeliveryCopy(super.gujarati);

  @override
  String call(String english) =>
      (gujarati ? _deliveryGujarati[english] : null) ?? super.call(english);
}

const _deliveryGujarati = {
  'Dispatch board': 'ડિલિવરી બોર્ડ',
  'Delivery zones': 'ડિલિવરી વિસ્તાર',
  'Refresh deliveries': 'ડિલિવરી યાદી તાજી કરો',
  'Ready to dispatch': 'મોકલવા માટે તૈયાર',
  'Pack orders before assigning a rider.': 'રાઇડર સોંપતા પહેલાં ઓર્ડર પૅક કરો.',
  'No packed deliveries.': 'કોઈ ડિલિવરી પૅક થઈ નથી.',
  'Dispatch society batch': 'સોસાયટીના ઓર્ડર સાથે મોકલો',
  'Dispatch order': 'ઓર્ડર મોકલો',
  'No deliveries in transit.': 'કોઈ ડિલિવરી રસ્તામાં નથી.',
  'Record proof of delivery': 'ડિલિવરીનો પુરાવો નોંધો',
  'Delivery proof': 'ડિલિવરીનો પુરાવો',
  'Select a delivery proof method.': 'ડિલિવરીનો પુરાવો પસંદ કરો.',
  'Delivered to recipient': 'પ્રાપ્તકર્તાને આપ્યું',
  'Handed to an authorized person': 'અધિકૃત વ્યક્તિને આપ્યું',
  'Left in the agreed safe place': 'નક્કી કરેલી સુરક્ષિત જગ્યાએ મૂક્યું',
  'Recent delivery proof': 'તાજેતરના ડિલિવરી પુરાવા',
  'Showing the oldest deliveries. Refresh after processing them.':
      'સૌથી જૂની ડિલિવરી દર્શાવી છે. તેની પ્રક્રિયા પછી યાદી તાજી કરો.',
};
