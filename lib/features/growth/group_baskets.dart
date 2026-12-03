import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models.dart';
import '../../core/providers.dart';
import '../customer/cart.dart' show SummaryLine;
import '../customer/cart_state.dart';
import '../customer/localization.dart';
import '../customer/widgets.dart';
import 'growth_data.dart';

final _groups = FutureProvider.autoDispose<List<Map<String, dynamic>>>((
  ref,
) async {
  final client = ref.watch(connectedClientProvider);
  final user = ref.watch(userProvider).valueOrNull;
  if (client == null || user == null) return [];
  return growthList(await client.rpc('list_my_growth_groups'));
});

class SocietyGroupBaskets extends ConsumerStatefulWidget {
  const SocietyGroupBaskets({required this.cart, super.key});
  final Map<String, int> cart;

  @override
  ConsumerState<SocietyGroupBaskets> createState() =>
      _SocietyGroupBasketsState();
}

class _SocietyGroupBasketsState extends ConsumerState<SocietyGroupBaskets> {
  bool _busy = false;

  Future<Object?> _rpc(String name, Map<String, dynamic> args) async {
    final client = ref.read(connectedClientProvider);
    if (_busy || client == null) return null;
    setState(() => _busy = true);
    try {
      final result = await client.rpc(name, params: args);
      return result;
    } on Object catch (error) {
      if (mounted) _notice(growthError(error));
      return null;
    } finally {
      if (mounted) {
        ref.invalidate(_groups);
        setState(() => _busy = false);
      }
    }
  }

  void _notice(String message) => ScaffoldMessenger.of(
    context,
  ).showSnackBar(SnackBar(content: Text(message)));

  Future<void> _join() async {
    final code = await showDialog<String>(
      context: context,
      builder: (_) => const _Invitation(),
    );
    if (!mounted || code == null) return;
    await _rpc('join_growth_group', {'p_invite_code': code});
  }

  Future<void> _create() async {
    final choice = await showDialog<(String, String)>(
      context: context,
      builder: (_) => const _Location(),
    );
    if (!mounted || choice == null) return;
    await _rpc('create_growth_group', {
      'p_address_id': choice.$1,
      'p_slot_id': choice.$2,
    });
  }

  Future<void> _review(
    Map<String, dynamic> group,
    Map<String, int> items, {
    bool fromCart = false,
  }) async {
    final choice = await showDialog<(String, String)>(
      context: context,
      builder: (_) => _Location(
        zone: growthText(group, 'zone_id'),
        address: growthText(group, 'my_address_id'),
      ),
    );
    if (!mounted || choice == null) return;
    final id = growthText(group, 'id');
    final amount = growthObject(
      await _rpc('save_growth_group_basket', {
        'p_group_id': id,
        'p_address_id': choice.$1,
        'p_items': items,
      }),
    );
    if (!mounted || amount.isEmpty) return;
    final quote = Quote(
      growthInt(amount, 'subtotal'),
      growthInt(amount, 'delivery'),
      discount: growthInt(amount, 'discount'),
    );
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(_t(context, 'review')),
        content: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(_t(context, 'individual')),
            const SizedBox(height: 12),
            SummaryLine(cx(context, 'Items subtotal'), money(quote.subtotal)),
            SummaryLine(cx(context, 'Delivery fee'), money(quote.delivery)),
            if (quote.discount > 0)
              SummaryLine(cx(context, 'Discount'), money(quote.discount)),
            SummaryLine(cx(context, 'Total'), money(quote.total), strong: true),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(cx(context, 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(_t(context, 'cash')),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    final result = await _rpc('place_growth_group_basket', {
      'p_group_id': id,
      'p_expected_total': quote.total,
    });
    if (mounted && result is String) {
      if (fromCart) ref.read(cartProvider.notifier).removeOrderedItems(items);
      ref.invalidate(ordersProvider);
      ref.invalidate(productsProvider);
      _notice(_t(context, 'success'));
    }
  }

  @override
  Widget build(BuildContext context) {
    final flags = ref.watch(growthFlagsProvider).valueOrNull;
    final buyer = ref.watch(userProvider).valueOrNull;
    if (flags == null ||
        !flags.supports('growth_group_baskets') ||
        buyer == null ||
        buyer.isAdmin) {
      return const SizedBox.shrink();
    }
    final enabled = flags['growth_group_baskets'] && flags['society_delivery'];
    final groups = ref.watch(_groups);
    if (!enabled && (groups.valueOrNull ?? []).isEmpty) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(top: 18),
      child: BakeryPanel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              _t(context, 'title'),
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 6),
            Text(_t(context, 'individual')),
            if (enabled)
              Wrap(
                spacing: 10,
                children: [
                  OutlinedButton(
                    onPressed: _busy ? null : _create,
                    child: Text(_t(context, 'create')),
                  ),
                  OutlinedButton(
                    onPressed: _busy ? null : _join,
                    child: Text(_t(context, 'join')),
                  ),
                ],
              ),
            if (_busy) const LinearProgressIndicator(),
            groups.when(
              loading: () => const LinearProgressIndicator(),
              error: (error, _) =>
                  CustomerError(error, retry: () => ref.invalidate(_groups)),
              data: (rows) => Column(
                children: [for (final group in rows) _group(group, enabled)],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _group(Map<String, dynamic> group, bool enabled) {
    final order = growthText(group, 'my_order_id');
    final status = growthText(group, 'my_order_status');
    final invite = growthText(group, 'invite_code');
    final id = growthText(group, 'id');
    final saved = {
      for (final entry in growthObject(group['my_items']).entries)
        if (entry.value case final int value) entry.key: value,
    };
    final starts = DateTime.tryParse(growthText(group, 'starts_at'));
    final india = starts?.toUtc().add(const Duration(hours: 5, minutes: 30));
    final date = MaterialLocalizations.of(context);
    return Card.outlined(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              growthText(group, 'society'),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            if (india != null)
              Text(
                [
                  date.formatMediumDate(india),
                  date.formatTimeOfDay(TimeOfDay.fromDateTime(india)),
                  'IST',
                ].join(' '),
              ),
            Text(
              [
                _t(context, 'members'),
                growthInt(group, 'member_count'),
              ].join(' '),
            ),
            if (order.isNotEmpty)
              Text(
                [
                  _t(context, status),
                  if (status != 'cancelled' && status != 'refunded')
                    _t(
                      context,
                      group['my_order_paid'] == true ? 'paid' : 'unpaid',
                    ),
                  money(growthInt(group, 'my_total')),
                  '#${order.split('-').first}',
                ].join(' · '),
              ),
            Wrap(
              spacing: 8,
              children: [
                if (enabled && invite.isNotEmpty) ...[
                  TextButton(
                    onPressed: _busy
                        ? null
                        : () async {
                            await Clipboard.setData(
                              ClipboardData(text: invite),
                            );
                            if (mounted) _notice(_t(context, 'copied'));
                          },
                    child: Text(_t(context, 'copy')),
                  ),
                  TextButton(
                    onPressed: _busy
                        ? null
                        : () => _rpc('close_growth_group', {'p_group_id': id}),
                    child: Text(_t(context, 'close')),
                  ),
                ],
                if (enabled &&
                    order.isEmpty &&
                    group['open_for_orders'] == true) ...[
                  if (widget.cart.isNotEmpty)
                    FilledButton(
                      onPressed: _busy
                          ? null
                          : () => _review(group, widget.cart, fromCart: true),
                      child: Text(_t(context, 'use')),
                    ),
                  if (saved.isNotEmpty)
                    OutlinedButton(
                      onPressed: _busy ? null : () => _review(group, saved),
                      child: Text(_t(context, 'review')),
                    ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _Location extends ConsumerStatefulWidget {
  const _Location({this.zone, this.address});
  final String? zone;
  final String? address;

  @override
  ConsumerState<_Location> createState() => _LocationState();
}

class _LocationState extends ConsumerState<_Location> {
  String? _address;
  String? _slot;

  @override
  Widget build(BuildContext context) {
    final addresses = ref.watch(addressesProvider);
    final eligible = (addresses.valueOrNull ?? [])
        .where((item) => widget.zone == null || item.zoneId == widget.zone)
        .toList();
    final selection =
        eligible
            .where((item) => item.id == (_address ?? widget.address))
            .firstOrNull ??
        eligible.firstOrNull;
    final slots = selection == null || widget.zone != null
        ? null
        : ref.watch(growthSlotsProvider(selection.zoneId));
    final choices = (slots?.valueOrNull ?? [])
        .where((slot) => slot.isSociety && slot.remaining > 0)
        .toList();
    final selectedSlot =
        choices.where((item) => item.id == _slot).firstOrNull ??
        choices.firstOrNull;
    return AlertDialog(
      title: Text(_t(context, 'location')),
      content: SingleChildScrollView(
        child: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (addresses.isLoading || slots?.isLoading == true)
                const LinearProgressIndicator(),
              if (addresses.hasError || slots?.hasError == true)
                Text(_t(context, 'unavailable')),
              if (addresses.hasValue && eligible.isEmpty)
                Text(_t(context, 'address-needed')),
              if (selection != null)
                DropdownButton<String>(
                  isExpanded: true,
                  value: selection.id,
                  items: [
                    for (final address in eligible)
                      DropdownMenuItem(
                        value: address.id,
                        child: Text(
                          address.label,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: (value) => setState(() {
                    _address = value;
                    _slot = null;
                  }),
                ),
              if (selectedSlot != null)
                DropdownButton<String>(
                  isExpanded: true,
                  value: selectedSlot.id,
                  items: [
                    for (final slot in choices)
                      DropdownMenuItem(
                        value: slot.id,
                        child: Text(
                          slot.label,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: (value) => setState(() => _slot = value),
                )
              else if (slots?.hasValue == true)
                Text(_t(context, 'no-slots')),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(cx(context, 'Cancel')),
        ),
        FilledButton(
          onPressed:
              selection == null || (widget.zone == null && selectedSlot == null)
              ? null
              : () => Navigator.pop(context, (
                  selection.id,
                  selectedSlot?.id ?? '',
                )),
          child: Text(cx(context, 'Continue')),
        ),
      ],
    );
  }
}

class _Invitation extends StatefulWidget {
  const _Invitation();
  @override
  State<_Invitation> createState() => _InvitationState();
}

class _InvitationState extends State<_Invitation> {
  final _form = GlobalKey<FormState>();
  final _code = TextEditingController();
  static final _uuid = RegExp(r'^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$');

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(_t(context, 'join')),
    content: Form(
      key: _form,
      child: TextFormField(
        controller: _code,
        maxLength: 36,
        autocorrect: false,
        decoration: InputDecoration(labelText: _t(context, 'code')),
        validator: (value) => _uuid.hasMatch((value ?? '').trim().toLowerCase())
            ? null
            : _t(context, 'code-error'),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(cx(context, 'Cancel')),
      ),
      FilledButton(
        onPressed: () {
          if (_form.currentState?.validate() == true) {
            Navigator.pop(context, _code.text.trim().toLowerCase());
          }
        },
        child: Text(_t(context, 'join')),
      ),
    ],
  );
}

String _t(BuildContext context, String key) {
  final strings = _copy[key] ?? (key, key, key);
  return customerLocalized(
    context,
    english: strings.$1,
    gujarati: strings.$2,
    hindi: strings.$3,
  );
}

const _copy = {
  'title': (
    'Society group baskets',
    'સોસાયટીની સામૂહિક ટોપલીઓ',
    'सोसाइटी की साझा टोकरियाँ',
  ),
  'create': ('Create a group', 'જૂથ બનાવો', 'समूह बनाएँ'),
  'join': ('Join a group', 'જૂથમાં જોડાઓ', 'समूह में शामिल हों'),
  'location': (
    'Choose a saved address',
    'સાચવેલું સરનામું પસંદ કરો',
    'सहेजा हुआ पता चुनें',
  ),
  'address-needed': (
    'Add a saved address for this society in Profile.',
    'પ્રોફાઇલમાં આ સોસાયટીનું સરનામું સાચવો.',
    'प्रोफ़ाइल में इस सोसाइटी का पता सहेजें।',
  ),
  'no-slots': (
    'No society slots are available for this address.',
    'આ સરનામા માટે સોસાયટીનો સમય ઉપલબ્ધ નથી.',
    'इस पते के लिए सोसाइटी का समय उपलब्ध नहीं है।',
  ),
  'unavailable': (
    'Could not load delivery details.',
    'ડિલિવરી વિગતો મેળવી શકાઈ નહીં.',
    'डिलीवरी की जानकारी नहीं मिली।',
  ),
  'code': ('Invitation code', 'આમંત્રણ કોડ', 'निमंत्रण कोड'),
  'code-error': (
    'Paste the full invitation code.',
    'સંપૂર્ણ આમંત્રણ કોડ પેસ્ટ કરો.',
    'पूरा निमंत्रण कोड पेस्ट करें।',
  ),
  'copy': ('Copy invitation', 'આમંત્રણ કૉપી કરો', 'निमंत्रण कॉपी करें'),
  'copied': (
    'Invitation copied.',
    'આમંત્રણ કૉપી થયું.',
    'निमंत्रण कॉपी हो गया।',
  ),
  'close': (
    'Stop new invitations',
    'નવા આમંત્રણ બંધ કરો',
    'नए निमंत्रण बंद करें',
  ),
  'members': ('Members', 'સભ્યો', 'सदस्य'),
  'use': (
    'Use items in your cart',
    'તમારી ટોપલીની વસ્તુઓ વાપરો',
    'अपनी टोकरी की चीज़ें चुनें',
  ),
  'review': ('Review your basket', 'તમારી ટોપલી તપાસો', 'अपनी टोकरी देखें'),
  'individual': (
    'Everyone places and pays for their own order in the same delivery slot.',
    'દરેક સભ્ય તે જ ડિલિવરી સમયે પોતાનો ઓર્ડર અને ચુકવણી કરે છે.',
    'एक ही डिलीवरी समय में हर सदस्य अपने ऑर्डर का भुगतान करता है।',
  ),
  'cash': ('Place my cash order', 'મારો રોકડ ઓર્ડર આપો', 'मेरा नकद ऑर्डर दें'),
  'success': (
    'Your order is in Orders.',
    'તમારો ઓર્ડર ઓર્ડર્સમાં છે.',
    'आपका ऑर्डर ऑर्डर्स में है।',
  ),
  'paid': ('Paid', 'ચૂકવેલ', 'भुगतान हुआ'),
  'unpaid': ('Payment due', 'ચુકવણી બાકી', 'भुगतान बाकी'),
  'placed': ('Order placed', 'ઓર્ડર આપ્યો', 'ऑर्डर दिया गया'),
  'awaiting_confirmation': (
    'Awaiting confirmation',
    'પુષ્ટિ બાકી',
    'पुष्टि बाकी',
  ),
  'ready_for_pickup': (
    'Ready for pickup',
    'પિકઅપ માટે તૈયાર',
    'पिकअप के लिए तैयार',
  ),
  'confirmed': ('Confirmed', 'પુષ્ટિ થઈ', 'पुष्टि हुई'),
  'preparing': ('Preparing', 'તૈયાર થઈ રહ્યો છે', 'तैयार हो रहा है'),
  'packed': ('Packed', 'પેક થઈ ગયો', 'पैक हो गया'),
  'out_for_delivery': (
    'Out for delivery',
    'ડિલિવરી માટે નીકળ્યો',
    'डिलीवरी के लिए निकला',
  ),
  'delivered': ('Delivered', 'પહોંચ્યો', 'पहुंच गया'),
  'cancelled': ('Cancelled', 'રદ થયો', 'रद्द किया गया'),
  'refunded': ('Refunded', 'પૈસા પરત મળ્યા', 'पैसे वापस हुए'),
};
