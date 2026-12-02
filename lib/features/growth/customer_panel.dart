import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models.dart';
import '../../core/providers.dart';
import 'growth_data.dart';

class GrowthCustomerPanel extends ConsumerStatefulWidget {
  const GrowthCustomerPanel({super.key});

  @override
  ConsumerState<GrowthCustomerPanel> createState() =>
      _GrowthCustomerPanelState();
}

class _GrowthCustomerPanelState extends ConsumerState<GrowthCustomerPanel> {
  bool _busy = false;

  Future<void> _submit(String rpc, Map<String, dynamic> params) async {
    final client = ref.read(connectedClientProvider);
    if (client == null || _busy) return;
    setState(() => _busy = true);
    try {
      await client.rpc(rpc, params: params);
      if (mounted) ref.invalidate(growthCustomerDataProvider);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(growthError(error))));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _claim() async {
    final result = await showDialog<String>(
      context: context,
      builder: (context) => const _ReferralDialog(),
    );
    if (result != null && mounted) {
      await _submit('claim_growth_referral', {'p_code': result});
    }
  }

  Future<void> _request() async {
    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (context) => const _EnquiryDialog(),
    );
    if (result != null && mounted) {
      await _submit('submit_growth_bulk', result);
    }
  }

  Future<void> _plan() async {
    final result = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (context) => const _RecurringDialog(),
    );
    if (result != null && mounted) {
      await _submit('submit_growth_recurring', {'p_plan': result});
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = ref.watch(userProvider).valueOrNull;
    final flags = ref.watch(growthFlagsProvider).valueOrNull;
    if (user == null || flags?.hasCustomerPanel != true) {
      return const SizedBox.shrink();
    }
    return ref
        .watch(growthCustomerDataProvider)
        .when(
          loading: () => const Padding(
            padding: EdgeInsets.symmetric(vertical: 16),
            child: Center(child: CircularProgressIndicator()),
          ),
          error: (_, _) => TextButton(
            onPressed: () => ref.invalidate(growthCustomerDataProvider),
            child: const Text('Reload bakery rewards and requests'),
          ),
          data: (data) => _content(flags!, data),
        );
  }

  Widget _content(GrowthFlags flags, Map<String, dynamic> data) {
    final pointTotal = growthInt(data, 'loyalty_points');
    final code = growthText(data, 'referral_code');
    final plans = growthList(data['plans']);
    final enquiries = growthList(data['enquiries']);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (flags.loyalty || flags.referrals)
          Card.outlined(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ListTile(
                  leading: const Icon(Icons.stars_outlined),
                  title: Text(
                    '$pointTotal ${pointTotal == 1 ? 'bakery point' : 'bakery points'}',
                  ),
                  subtitle: Text(
                    flags.loyalty
                        ? 'Earn points on completed, paid orders.'
                        : 'Earn points when a referred customer completes their first paid order.',
                  ),
                ),
                if (flags.referrals && code.isNotEmpty)
                  ListTile(
                    title: Text(code),
                    subtitle: const Text('Your referral code'),
                    trailing: IconButton(
                      tooltip: 'Copy referral code',
                      icon: const Icon(Icons.copy_outlined),
                      onPressed: () async {
                        await Clipboard.setData(ClipboardData(text: code));
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text('Referral code copied'),
                            ),
                          );
                        }
                      },
                    ),
                  ),
                if (flags.referrals && data['referral_claimed'] != true)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                    child: Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: TextButton(
                        onPressed: _busy ? null : _claim,
                        child: const Text('Apply a referral code'),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        if (flags.recurringOrders || plans.isNotEmpty)
          Card.outlined(
            child: Column(
              children: [
                ListTile(
                  leading: const Icon(Icons.event_repeat_outlined),
                  title: const Text('Weekly orders'),
                  subtitle: const Text(
                    'The bakery confirms and prepares due orders each week.',
                  ),
                  trailing: flags.recurringOrders
                      ? IconButton(
                          tooltip: 'Create a weekly plan',
                          icon: const Icon(Icons.add),
                          onPressed: _busy ? null : _plan,
                        )
                      : null,
                ),
                for (final plan in plans)
                  ListTile(
                    title: Text('Next order on ${growthText(plan, 'next_on')}'),
                    subtitle: Text(
                      plan['approved'] == true
                          ? 'Approved'
                          : 'Waiting for approval',
                    ),
                    trailing: TextButton(
                      onPressed: _busy
                          ? null
                          : () => _cancel(growthText(plan, 'id')),
                      child: const Text('Cancel'),
                    ),
                  ),
              ],
            ),
          ),
        if (flags.bulkOrders || enquiries.isNotEmpty)
          Card.outlined(
            child: Column(
              children: [
                ListTile(
                  leading: const Icon(Icons.cake_outlined),
                  title: const Text('Special orders'),
                  subtitle: const Text(
                    'Request a quote for bulk, office or celebration orders.',
                  ),
                  trailing: flags.bulkOrders
                      ? IconButton(
                          tooltip: 'Request a special order quote',
                          icon: const Icon(Icons.add),
                          onPressed: _busy ? null : _request,
                        )
                      : null,
                ),
                for (final enquiry in enquiries)
                  ListTile(
                    title: Text(
                      growthEnquiryLabels[growthText(enquiry, 'kind')] ??
                          'Special order',
                    ),
                    subtitle: Text(
                      growthText(enquiry, 'message'),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: Text(
                      growthEnquiryStatuses[growthText(enquiry, 'status')] ??
                          '',
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Future<void> _cancel(String id) async {
    final cancel = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Cancel this weekly plan?'),
        content: const Text(
          'Orders already created can be managed from Orders.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Keep plan'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Cancel plan'),
          ),
        ],
      ),
    );
    if (cancel == true && mounted) {
      await _submit('cancel_growth_recurring', {'p_id': id});
    }
  }
}

class _ReferralDialog extends StatefulWidget {
  const _ReferralDialog();

  @override
  State<_ReferralDialog> createState() => _ReferralDialogState();
}

class _ReferralDialogState extends State<_ReferralDialog> {
  final _form = GlobalKey<FormState>();
  final _code = TextEditingController();

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Apply a referral code'),
    content: Form(
      key: _form,
      child: TextFormField(
        controller: _code,
        autofocus: true,
        textCapitalization: TextCapitalization.characters,
        decoration: const InputDecoration(labelText: 'Referral code'),
        validator: (value) =>
            RegExp(r'^[A-Za-z0-9]{12}$').hasMatch(value?.trim() ?? '')
            ? null
            : 'Enter the 12-character code.',
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Back'),
      ),
      FilledButton(
        onPressed: () {
          if (_form.currentState?.validate() == true) {
            Navigator.pop(context, _code.text.trim().toUpperCase());
          }
        },
        child: const Text('Apply'),
      ),
    ],
  );
}

class _EnquiryDialog extends StatefulWidget {
  const _EnquiryDialog();

  @override
  State<_EnquiryDialog> createState() => _EnquiryDialogState();
}

class _EnquiryDialogState extends State<_EnquiryDialog> {
  final _form = GlobalKey<FormState>();
  final _message = TextEditingController();
  final _phone = TextEditingController();
  String _kind = 'bulk';
  DateTime? _date;

  @override
  void dispose() {
    _message.dispose();
    _phone.dispose();
    super.dispose();
  }

  Future<void> _chooseDate() async {
    final today = growthToday();
    final date = await showDatePicker(
      context: context,
      initialDate: _date ?? today,
      firstDate: today,
      lastDate: today.add(const Duration(days: 365)),
    );
    if (date != null && mounted) setState(() => _date = date);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Request a quote'),
    content: SizedBox(
      width: 450,
      child: SingleChildScrollView(
        child: Form(
          key: _form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DropdownButtonFormField(
                initialValue: _kind,
                decoration: const InputDecoration(labelText: 'Order type'),
                items: [
                  for (final entry in growthEnquiryLabels.entries)
                    DropdownMenuItem(
                      value: entry.key,
                      child: Text(entry.value),
                    ),
                ],
                onChanged: (value) => setState(() => _kind = value ?? _kind),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _phone,
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(labelText: 'Contact phone'),
                validator: (value) =>
                    RegExp(
                          r'^\+?[\d() -]{10,20}$',
                        ).hasMatch(value?.trim() ?? '') &&
                        (value ?? '').replaceAll(RegExp(r'\D'), '').length >=
                            10 &&
                        (value ?? '').replaceAll(RegExp(r'\D'), '').length <= 15
                    ? null
                    : 'Enter a valid phone number.',
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _message,
                maxLength: 2000,
                minLines: 3,
                maxLines: 5,
                decoration: const InputDecoration(
                  labelText: 'Order details',
                  hintText: 'Include quantities, preferences or dietary needs',
                ),
                validator: (value) => (value?.trim().length ?? 0) < 8
                    ? 'Describe what you need.'
                    : null,
              ),
              OutlinedButton.icon(
                icon: const Icon(Icons.event_outlined),
                onPressed: _chooseDate,
                label: Text(
                  _date == null
                      ? 'Requested date (optional)'
                      : growthDate(_date!),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('Back'),
      ),
      FilledButton(
        onPressed: () {
          if (_form.currentState?.validate() != true) return;
          Navigator.pop(context, {
            'p_kind': _kind,
            'p_message': _message.text.trim(),
            'p_contact': _phone.text.trim(),
            'p_needed_on': _date == null ? null : growthDate(_date!),
          });
        },
        child: const Text('Send request'),
      ),
    ],
  );
}

class _RecurringDialog extends ConsumerStatefulWidget {
  const _RecurringDialog();

  @override
  ConsumerState<_RecurringDialog> createState() => _RecurringDialogState();
}

class _RecurringDialogState extends ConsumerState<_RecurringDialog> {
  final _form = GlobalKey<FormState>();
  final _items = <String, int>{};
  DateTime _date = growthToday().add(const Duration(days: 1));
  String? _product, _address;
  String _fulfillment = 'pickup';
  bool _consent = false;

  Future<void> _chooseDate() async {
    final today = growthToday();
    final date = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: today,
      lastDate: today.add(const Duration(days: 90)),
    );
    if (date != null && mounted) setState(() => _date = date);
  }

  @override
  Widget build(BuildContext context) {
    final products = ref.watch(productsProvider).valueOrNull ?? [];
    final zones = ref.watch(zonesProvider).valueOrNull ?? [];
    final addresses = (ref.watch(addressesProvider).valueOrNull ?? <Address>[])
        .where(
          (address) => zones.any(
            (zone) => zone.id == address.zoneId && !zone.preorderOnly,
          ),
        )
        .toList();
    final options = products.where(
      (product) => !_items.containsKey(product.id),
    );
    Product? findProduct(String id) {
      for (final product in products) {
        if (product.id == id) return product;
      }
      return null;
    }

    return AlertDialog(
      title: const Text('Plan a weekly order'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Form(
            key: _form,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField(
                  initialValue: _fulfillment,
                  decoration: const InputDecoration(labelText: 'Fulfillment'),
                  items: [
                    const DropdownMenuItem(
                      value: 'pickup',
                      child: Text('Store pickup'),
                    ),
                    if (addresses.isNotEmpty)
                      const DropdownMenuItem(
                        value: 'delivery',
                        child: Text('Local delivery'),
                      ),
                  ],
                  onChanged: (value) =>
                      setState(() => _fulfillment = value ?? 'pickup'),
                ),
                if (_fulfillment == 'delivery') ...[
                  const SizedBox(height: 12),
                  DropdownButtonFormField(
                    initialValue: _address,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Delivery address',
                    ),
                    items: [
                      for (final address in addresses)
                        DropdownMenuItem(
                          value: address.id,
                          child: Text(address.label),
                        ),
                    ],
                    onChanged: (value) => setState(() => _address = value),
                    validator: (value) =>
                        value == null ? 'Choose a delivery address.' : null,
                  ),
                ],
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  icon: const Icon(Icons.event_outlined),
                  onPressed: _chooseDate,
                  label: Text('First order on ${growthDate(_date)}'),
                ),
                const SizedBox(height: 12),
                if (_items.length < 20 && options.isNotEmpty)
                  Row(
                    children: [
                      Expanded(
                        child: DropdownButtonFormField(
                          key: ValueKey(_items.length),
                          initialValue: _product,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'Product',
                          ),
                          items: [
                            for (final item in options)
                              DropdownMenuItem(
                                value: item.id,
                                child: Text(
                                  item.name,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                          ],
                          onChanged: (value) =>
                              setState(() => _product = value),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Add product to plan',
                        onPressed: _product == null
                            ? null
                            : () {
                                setState(() {
                                  _items[_product!] = 1;
                                  _product = null;
                                });
                              },
                        icon: const Icon(Icons.add_circle_outline),
                      ),
                    ],
                  ),
                for (final item in _items.entries)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(findProduct(item.key)?.name ?? 'Product'),
                    subtitle: Text('Quantity ${item.value}'),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: 'Decrease quantity',
                          onPressed: () => setState(() {
                            if (item.value == 1) {
                              _items.remove(item.key);
                            } else {
                              _items[item.key] = item.value - 1;
                            }
                          }),
                          icon: const Icon(Icons.remove_circle_outline),
                        ),
                        IconButton(
                          tooltip: 'Increase quantity',
                          onPressed: item.value == 99
                              ? null
                              : () => setState(
                                  () => _items[item.key] = item.value + 1,
                                ),
                          icon: const Icon(Icons.add_circle_outline),
                        ),
                      ],
                    ),
                  ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  value: _consent,
                  title: const Text(
                    'I agree to a weekly cash order at the current prices and delivery fees.',
                  ),
                  onChanged: (value) =>
                      setState(() => _consent = value ?? false),
                ),
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Back'),
        ),
        FilledButton(
          onPressed: _consent && _items.isNotEmpty
              ? () {
                  if (_form.currentState?.validate() != true) return;
                  Navigator.pop(context, {
                    'items': _items,
                    'fulfillment': _fulfillment,
                    'next_on': growthDate(_date),
                    if (_fulfillment == 'delivery') 'address_id': _address,
                    'consent': true,
                  });
                }
              : null,
          child: const Text('Send plan'),
        ),
      ],
    );
  }
}
