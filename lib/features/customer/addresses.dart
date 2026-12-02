import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models.dart';
import '../../core/providers.dart';
import 'localization.dart';
import 'widgets.dart';

String customerRequestId() {
  final random = Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes
      .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-${hex.substring(12, 16)}-'
      '${hex.substring(16, 20)}-${hex.substring(20)}';
}

Future<Address?> editCustomerAddress(
  BuildContext context, {
  Address? address,
  bool allowPreorderZones = false,
}) => showDialog<Address>(
  context: context,
  barrierDismissible: false,
  builder: (context) =>
      _AddressDialog(address: address, allowPreorderZones: allowPreorderZones),
);

class _AddressDialog extends ConsumerStatefulWidget {
  const _AddressDialog({this.address, required this.allowPreorderZones});
  final Address? address;
  final bool allowPreorderZones;

  @override
  ConsumerState<_AddressDialog> createState() => _AddressDialogState();
}

class _AddressDialogState extends ConsumerState<_AddressDialog> {
  final _form = GlobalKey<FormState>();
  late final _label = TextEditingController(text: widget.address?.label ?? '');
  late final _line = TextEditingController(text: widget.address?.line ?? '');
  late final _phone = TextEditingController(text: widget.address?.phone ?? '');
  late String? _zoneId = widget.address?.zoneId;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _label.dispose();
    _line.dispose();
    _phone.dispose();
    super.dispose();
  }

  Future<void> _save(DeliveryZone? zone) async {
    if (_busy || zone == null || !_form.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final address = Address(
      id: widget.address?.id ?? customerRequestId(),
      label: _label.text.trim(),
      line: _line.text.trim(),
      phone: _phone.text.trim(),
      zoneId: zone.id,
    );
    try {
      await ref.read(repositoryProvider).saveAddress(address);
      if (!mounted) return;
      ref.invalidate(addressesProvider);
      Navigator.pop(context, address);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = cx(context, errorText(error));
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final zones = ref.watch(zonesProvider);
    final active = (zones.valueOrNull ?? <DeliveryZone>[])
        .where(
          (zone) =>
              allowsHomeDelivery(zone) ||
              (zone.active &&
                  (widget.allowPreorderZones ||
                      zone.id == widget.address?.zoneId)),
        )
        .toList();
    final selected = active.where((zone) => zone.id == _zoneId).firstOrNull;
    return AlertDialog(
      title: Text(
        widget.address == null
            ? cx(context, 'Add delivery address')
            : cx(context, 'Edit delivery address'),
      ),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Form(
            key: _form,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                TextFormField(
                  controller: _label,
                  enabled: !_busy,
                  maxLength: 50,
                  textInputAction: TextInputAction.next,
                  decoration: InputDecoration(
                    labelText: cx(context, 'Address label'),
                    hintText: cx(context, 'Home or office'),
                    counterText: '',
                  ),
                  validator: (value) => (value?.trim().isEmpty ?? true)
                      ? cx(context, 'Enter a label.')
                      : null,
                ),
                const SizedBox(height: 12),
                if (zones.isLoading) const LinearProgressIndicator(),
                if (zones.hasError) Text(errorText(zones.error!)),
                if (zones.hasValue && active.isEmpty)
                  Text(cx(context, 'Home delivery is currently unavailable.')),
                if (active.isNotEmpty)
                  DropdownButtonFormField<String>(
                    initialValue: selected?.id,
                    isExpanded: true,
                    decoration: InputDecoration(
                      labelText: cx(context, 'Delivery area'),
                    ),
                    onChanged: _busy
                        ? null
                        : (value) => setState(() => _zoneId = value),
                    items: [
                      for (final zone in active)
                        DropdownMenuItem(
                          value: zone.id,
                          child: Text(
                            zone.name,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    validator: (value) => value == null
                        ? cx(context, 'Select your delivery area.')
                        : null,
                  ),
                if (selected != null && selected.areas.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 7),
                    child: Text(
                      cx(
                        context,
                        'Include your locality in the address. Served areas: {areas}.',
                        {'areas': selected.areas},
                      ),
                      style: TextStyle(color: mutedColor(context)),
                    ),
                  ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _line,
                  enabled: !_busy,
                  minLines: 2,
                  maxLines: 3,
                  maxLength: 250,
                  textCapitalization: TextCapitalization.sentences,
                  autofillHints: const [AutofillHints.streetAddressLine1],
                  decoration: InputDecoration(
                    labelText: cx(context, 'House, street and locality'),
                    alignLabelWithHint: true,
                    counterText: '',
                  ),
                  validator: (value) => (value?.trim().length ?? 0) < 8
                      ? cx(context, 'Enter your complete address.')
                      : null,
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _phone,
                  enabled: !_busy,
                  keyboardType: TextInputType.phone,
                  maxLength: 16,
                  autofillHints: const [AutofillHints.telephoneNumber],
                  decoration: InputDecoration(
                    labelText: cx(context, 'Contact phone'),
                    counterText: '',
                  ),
                  validator: (value) =>
                      !RegExp(
                        r'^\+?[0-9]{10,15}$',
                      ).hasMatch(value?.trim() ?? '')
                      ? cx(
                          context,
                          'Use 10–15 digits, with an optional + prefix.',
                        )
                      : null,
                ),
                if (_error != null) ...[
                  const SizedBox(height: 11),
                  Text(
                    _error!,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: Text(cx(context, 'Cancel')),
        ),
        FilledButton(
          key: const ValueKey('address-save'),
          onPressed: _busy || selected == null ? null : () => _save(selected),
          child: Text(
            _busy ? cx(context, 'Saving…') : cx(context, 'Save address'),
          ),
        ),
      ],
    );
  }
}
