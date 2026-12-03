import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models.dart';
import '../../core/providers.dart';
import '../customer/localization.dart';
import '../customer/store_credit.dart';
import 'birthday_preferences.dart';
import 'growth_data.dart';
import 'growth_views.dart';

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
    if (user == null) {
      return const SizedBox.shrink();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const CustomerStoreCredit(),
        const GrowthBirthdayPreferences(),
        if (flags != null && flags.retentionReady)
          GrowthRetentionView(flags: flags),
        if (flags?.hasCustomerPanel == true)
          ref
              .watch(growthCustomerDataProvider)
              .when(
                loading: () => const Padding(
                  padding: EdgeInsets.symmetric(vertical: 16),
                  child: Center(child: CircularProgressIndicator()),
                ),
                error: (_, _) => TextButton(
                  onPressed: () => ref.invalidate(growthCustomerDataProvider),
                  child: Text(
                    cx(context, 'Reload bakery rewards and requests'),
                  ),
                ),
                data: (data) => _content(flags!, data),
              ),
      ],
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
                    cx(
                      context,
                      pointTotal == 1
                          ? '{count} bakery point'
                          : '{count} bakery points',
                      {'count': pointTotal},
                    ),
                  ),
                  subtitle: Text(
                    cx(
                      context,
                      flags.loyalty
                          ? 'Earn points on completed, paid orders.'
                          : 'Earn points when a referred customer completes their first paid order.',
                    ),
                  ),
                ),
                if (flags.referrals && code.isNotEmpty)
                  ListTile(
                    title: Text(code),
                    subtitle: Text(cx(context, 'Your referral code')),
                    trailing: IconButton(
                      tooltip: cx(context, 'Copy referral code'),
                      icon: const Icon(Icons.copy_outlined),
                      onPressed: () async {
                        await Clipboard.setData(ClipboardData(text: code));
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text(
                                cx(context, 'Referral code copied'),
                              ),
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
                        child: Text(cx(context, 'Apply a referral code')),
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
                  title: Text(cx(context, 'Weekly orders')),
                  subtitle: Text(
                    cx(
                      context,
                      'The bakery confirms and prepares due orders each week.',
                    ),
                  ),
                  trailing: flags.recurringOrders
                      ? IconButton(
                          tooltip: cx(context, 'Create a weekly plan'),
                          icon: const Icon(Icons.add),
                          onPressed: _busy ? null : _plan,
                        )
                      : null,
                ),
                for (final plan in plans)
                  ListTile(
                    title: Text(
                      cx(context, 'Next order on {date}', {
                        'date': growthText(plan, 'next_on'),
                      }),
                    ),
                    subtitle: Text(
                      plan['approved'] == true
                          ? cx(context, 'Approved')
                          : cx(context, 'Waiting for approval'),
                    ),
                    trailing: TextButton(
                      onPressed: _busy
                          ? null
                          : () => _cancel(growthText(plan, 'id')),
                      child: Text(cx(context, 'Cancel')),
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
                  title: Text(cx(context, 'Special orders')),
                  subtitle: Text(
                    cx(
                      context,
                      'Request a quote for bulk, office or celebration orders.',
                    ),
                  ),
                  trailing: flags.bulkOrders
                      ? IconButton(
                          tooltip: cx(context, 'Request a special order quote'),
                          icon: const Icon(Icons.add),
                          onPressed: _busy ? null : _request,
                        )
                      : null,
                ),
                for (final enquiry in enquiries)
                  ListTile(
                    title: Text(
                      growthEnquiryCopy(
                        context,
                        growthEnquiryLabels[growthText(enquiry, 'kind')] ??
                            'Special order',
                      ),
                    ),
                    subtitle: Text(
                      growthText(enquiry, 'message'),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: Text(
                      cx(
                        context,
                        growthEnquiryStatuses[growthText(enquiry, 'status')] ??
                            '',
                      ),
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
        title: Text(cx(context, 'Cancel this weekly plan?')),
        content: Text(
          cx(context, 'Orders already created can be managed from Orders.'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(cx(context, 'Keep plan')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(cx(context, 'Cancel plan')),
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
    title: Text(cx(context, 'Apply a referral code')),
    content: Form(
      key: _form,
      child: TextFormField(
        controller: _code,
        autofocus: true,
        textCapitalization: TextCapitalization.characters,
        decoration: InputDecoration(labelText: cx(context, 'Referral code')),
        validator: (value) =>
            RegExp(r'^[A-Za-z0-9]{12}$').hasMatch(value?.trim() ?? '')
            ? null
            : cx(context, 'Enter the 12-character code.'),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(cx(context, 'Back')),
      ),
      FilledButton(
        onPressed: () {
          if (_form.currentState?.validate() == true) {
            Navigator.pop(context, _code.text.trim().toUpperCase());
          }
        },
        child: Text(cx(context, 'Apply')),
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
  bool get _needsDate => _kind == 'birthday' || _kind == 'festival';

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
    title: Text(cx(context, 'Request a quote')),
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
                decoration: InputDecoration(
                  labelText: cx(context, 'Order type'),
                ),
                items: [
                  for (final entry in growthEnquiryLabels.entries)
                    DropdownMenuItem(
                      value: entry.key,
                      child: Text(growthEnquiryCopy(context, entry.value)),
                    ),
                ],
                onChanged: (value) => setState(() => _kind = value ?? _kind),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _phone,
                keyboardType: TextInputType.phone,
                decoration: InputDecoration(
                  labelText: cx(context, 'Contact phone'),
                ),
                validator: (value) =>
                    RegExp(
                          r'^\+?[\d() -]{10,20}$',
                        ).hasMatch(value?.trim() ?? '') &&
                        (value ?? '').replaceAll(RegExp(r'\D'), '').length >=
                            10 &&
                        (value ?? '').replaceAll(RegExp(r'\D'), '').length <= 15
                    ? null
                    : cx(context, 'Enter a valid phone number.'),
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: _message,
                maxLength: 2000,
                minLines: 3,
                maxLines: 5,
                decoration: InputDecoration(
                  labelText: cx(context, 'Order details'),
                  hintText: cx(
                    context,
                    'Include quantities, preferences or dietary needs',
                  ),
                ),
                validator: (value) => (value?.trim().length ?? 0) < 8
                    ? cx(context, 'Describe what you need.')
                    : null,
              ),
              OutlinedButton.icon(
                icon: const Icon(Icons.event_outlined),
                onPressed: _chooseDate,
                label: Text(
                  _date == null
                      ? growthEnquiryCopy(
                          context,
                          _needsDate
                              ? 'Choose a requested date'
                              : 'Requested date (optional)',
                        )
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
        child: Text(cx(context, 'Back')),
      ),
      FilledButton(
        onPressed: _needsDate && _date == null
            ? null
            : () {
                if (_form.currentState?.validate() != true) return;
                Navigator.pop(context, {
                  'p_kind': _kind,
                  'p_message': _message.text.trim(),
                  'p_contact': _phone.text.trim(),
                  'p_needed_on': _date == null ? null : growthDate(_date!),
                });
              },
        child: Text(cx(context, 'Send request')),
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
      title: Text(cx(context, 'Plan a weekly order')),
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
                  decoration: InputDecoration(
                    labelText: cx(context, 'Fulfillment'),
                  ),
                  items: [
                    DropdownMenuItem(
                      value: 'pickup',
                      child: Text(cx(context, 'Store pickup')),
                    ),
                    if (addresses.isNotEmpty)
                      DropdownMenuItem(
                        value: 'delivery',
                        child: Text(cx(context, 'Local delivery')),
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
                    decoration: InputDecoration(
                      labelText: cx(context, 'Delivery address'),
                    ),
                    items: [
                      for (final address in addresses)
                        DropdownMenuItem(
                          value: address.id,
                          child: Text(address.label),
                        ),
                    ],
                    onChanged: (value) => setState(() => _address = value),
                    validator: (value) => value == null
                        ? cx(context, 'Choose a delivery address.')
                        : null,
                  ),
                ],
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  icon: const Icon(Icons.event_outlined),
                  onPressed: _chooseDate,
                  label: Text(
                    cx(context, 'First order on {date}', {
                      'date': growthDate(_date),
                    }),
                  ),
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
                          decoration: InputDecoration(
                            labelText: cx(context, 'Product'),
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
                        tooltip: cx(context, 'Add product to plan'),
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
                    title: Text(
                      findProduct(item.key)?.name ?? cx(context, 'Product'),
                    ),
                    subtitle: Text(
                      cx(context, 'Quantity {count}', {'count': item.value}),
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: cx(context, 'Decrease quantity'),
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
                          tooltip: cx(context, 'Increase quantity'),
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
                  title: Text(
                    cx(
                      context,
                      'I agree to a weekly cash order at the current prices and delivery fees.',
                    ),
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
          child: Text(cx(context, 'Back')),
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
          child: Text(cx(context, 'Send plan')),
        ),
      ],
    );
  }
}
