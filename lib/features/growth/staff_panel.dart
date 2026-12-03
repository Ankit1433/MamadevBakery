import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models.dart';
import '../../core/providers.dart';
import 'growth_data.dart';
import 'retention_panels.dart';

part 'staff_editors.dart';

class GrowthAdminPanel extends ConsumerStatefulWidget {
  const GrowthAdminPanel({super.key, this.gujarati = false});

  final bool gujarati;

  @override
  ConsumerState<GrowthAdminPanel> createState() => _GrowthAdminPanelState();
}

class _GrowthAdminPanelState extends ConsumerState<GrowthAdminPanel> {
  bool _saving = false;

  String tr(String text) =>
      switch (Localizations.maybeLocaleOf(context)?.languageCode) {
        'hi' => _hindi[text] ?? text,
        'gu' => _gujarati[text] ?? text,
        _ => widget.gujarati ? _gujarati[text] ?? text : text,
      };

  void _refresh() {
    ref.invalidate(growthAdminDataProvider);
    ref.invalidate(growthFlagsProvider);
    ref.invalidate(growthSlotsProvider);
    ref.invalidate(productsProvider);
    ref.invalidate(adminProductsProvider);
    ref.invalidate(adminZonesProvider);
    ref.invalidate(zonesProvider);
  }

  Future<void> _rpc(String name, Map<String, dynamic> data) async {
    final client = ref.read(connectedClientProvider);
    if (client == null) return;
    await client.rpc(name, params: data);
    if (mounted) _refresh();
  }

  Future<void> _action(String name, Map<String, dynamic> data) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await _rpc(name, data);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(tr(growthError(error)))));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (ref.watch(userProvider).valueOrNull?.isAdmin != true) {
      return Text(tr('Staff access is required.'));
    }
    if (ref.watch(connectedClientProvider) == null) {
      return Text(tr('Connect the bakery backend to manage these features.'));
    }

    final flags = ref.watch(growthFlagsProvider);
    final details = ref.watch(growthAdminDataProvider);
    final products = ref.watch(adminProductsProvider).valueOrNull ?? [];
    final error = flags.error ?? details.error;
    if (error != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(tr('Could not load growth settings.')),
          TextButton.icon(
            onPressed: _refresh,
            icon: const Icon(Icons.refresh),
            label: Text(tr('Try again')),
          ),
        ],
      );
    }
    final configured = flags.valueOrNull;
    final data = details.valueOrNull;
    if (configured == null || data == null) {
      return const Center(child: CircularProgressIndicator());
    }
    final coupons = growthList(data['coupons']);
    final combos = growthList(data['combos']);
    final zones = growthList(data['zones']);
    final societies = growthList(data['societies']);
    final slots = growthList(data['slots']);
    final plans = growthList(data['plans']);
    final enquiries = growthList(data['enquiries']);
    final zoneNames = _labels(zones);
    final societyNames = _labels(societies);
    final labels = {for (final product in products) product.id: product.name};
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          tr('Growth settings'),
          style: Theme.of(context).textTheme.headlineSmall,
        ),
        const SizedBox(height: 12),
        _section('Features', Icons.toggle_on_outlined, [
          for (final item in growthFlagLabels.entries)
            if (configured.supports(item.key))
              SwitchListTile(
                title: Text(tr(item.value)),
                value: configured[item.key],
                onChanged: _saving
                    ? null
                    : (value) {
                        _action('save_growth_flags', {
                          'p_flags': {item.key: value},
                        });
                      },
              ),
        ]),
        GrowthRetentionStaffPanel(flags: configured, coupons: coupons),
        _section('Coupons', Icons.local_offer_outlined, [
          for (final coupon in coupons)
            _entry(
              growthText(coupon, 'code'),
              '${money(growthInt(coupon, 'amount'))} · ${tr(coupon['active'] == true ? 'Active' : 'Paused')}',
              () => _coupon(coupon),
            ),
        ], add: () => _coupon({})),
        _section(
          'Component combos',
          Icons.set_meal_outlined,
          [
            for (final combo in combos)
              _entry(
                growthText(combo, 'name'),
                growthObject(combo['components']).entries
                    .map(
                      (item) =>
                          '${item.value} × ${labels[item.key] ?? tr('Product')}',
                    )
                    .join(', '),
                () => _combo(products, combos, combo),
              ),
          ],
          add: products.length < 2 ? null : () => _combo(products, combos, {}),
        ),
        _section(
          'Societies',
          Icons.apartment_outlined,
          [
            for (final society in societies)
              _entry(
                growthText(society, 'name'),
                zoneNames[growthText(society, 'zone_id')] ?? '',
                () => _society(zoneNames, society),
              ),
          ],
          add: zoneNames.isEmpty ? null : () => _society(zoneNames, {}),
        ),
        _section(
          'Delivery slots',
          Icons.event_available_outlined,
          [
            for (final slot in slots)
              _entry(
                growthText(slot, 'society').isEmpty
                    ? zoneNames[growthText(slot, 'zone_id')] ??
                          tr('Local delivery')
                    : growthText(slot, 'society'),
                '${_displayIndia(growthText(slot, 'starts_at'))} IST · '
                '${growthInt(slot, 'booked')}/${growthInt(slot, 'capacity')} ${tr('booked')}',
                () => _slot(zoneNames, societyNames, slot),
              ),
          ],
          add: zoneNames.isEmpty
              ? null
              : () => _slot(zoneNames, societyNames, {}),
        ),
        _section('Free delivery', Icons.local_shipping_outlined, [
          for (final zone in zones)
            _entry(
              growthText(zone, 'name'),
              zone['free_delivery_threshold'] == null
                  ? tr('No threshold')
                  : '${tr('From')} ${money(growthInt(zone, 'free_delivery_threshold'))}',
              () => _freeDelivery(zone),
            ),
        ]),
        _section('Special-order requests', Icons.cake_outlined, [
          for (final enquiry in enquiries)
            _entry(
              tr(
                growthEnquiryLabels[growthText(enquiry, 'kind')] ??
                    'Special order',
              ),
              [
                growthText(enquiry, 'customer'),
                tr(growthEnquiryStatuses[growthText(enquiry, 'status')] ?? ''),
                growthText(enquiry, 'needed_on'),
              ].where((value) => value.isNotEmpty).join(' · '),
              () => _enquiry(enquiry),
            ),
        ]),
        _section('Weekly orders', Icons.event_repeat_outlined, [
          for (final plan in plans) _plan(plan, labels),
        ]),
      ],
    );
  }

  Map<String, String> _labels(List<Map<String, dynamic>> rows) => {
    for (final row in rows) growthText(row, 'id'): growthText(row, 'name'),
  };

  Widget _section(
    String title,
    IconData icon,
    List<Widget> children, {
    VoidCallback? add,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Card.outlined(
      child: ExpansionTile(
        leading: Icon(icon),
        title: Text(tr(title)),
        childrenPadding: const EdgeInsets.only(bottom: 8),
        children: [
          if (add != null)
            Align(
              alignment: AlignmentDirectional.centerEnd,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: TextButton.icon(
                  onPressed: _saving ? null : add,
                  icon: const Icon(Icons.add),
                  label: Text(tr('Add')),
                ),
              ),
            ),
          if (children.isEmpty) ListTile(title: Text(tr('No entries yet.'))),
          ...children,
        ],
      ),
    ),
  );

  Widget _entry(String title, String subtitle, VoidCallback edit) => ListTile(
    title: Text(title),
    subtitle: subtitle.isEmpty ? null : Text(subtitle),
    trailing: IconButton(
      tooltip: tr('Edit'),
      icon: const Icon(Icons.edit_outlined),
      onPressed: _saving ? null : edit,
    ),
  );

  Widget _plan(Map<String, dynamic> plan, Map<String, String> products) {
    final id = growthText(plan, 'id');
    final next = growthText(plan, 'next_on');
    final approved = plan['approved'] == true;
    final due =
        approved &&
        next.isNotEmpty &&
        next.compareTo(growthDate(growthToday())) <= 0;
    final items = growthObject(plan['items']);
    final label = growthText(plan, 'customer');
    final details = [
      if (next.isNotEmpty) '${tr('Next order')} $next',
      tr(approved ? 'Approved' : 'Waiting for approval'),
      items.entries
          .map(
            (item) => '${item.value} × ${products[item.key] ?? tr('Product')}',
          )
          .join(', '),
    ].where((value) => value.isNotEmpty).join('\n');
    return ListTile(
      title: Text(label.isEmpty ? tr('Weekly plan') : label),
      subtitle: Text(details),
      isThreeLine: true,
      trailing: PopupMenuButton<String>(
        tooltip: tr('Actions'),
        enabled: !_saving,
        onSelected: (action) {
          if (action == 'generate') {
            _action('generate_growth_recurring', {'p_id': id});
          } else {
            _action('review_growth_recurring', {
              'p_id': id,
              'p_approved': !approved,
            });
          }
        },
        itemBuilder: (context) => [
          PopupMenuItem(
            value: 'review',
            child: Text(tr(approved ? 'Pause plan' : 'Approve plan')),
          ),
          if (due)
            PopupMenuItem(
              value: 'generate',
              child: Text(tr('Create due order')),
            ),
        ],
      ),
    );
  }

  Future<void> _editor(
    String title,
    List<_GrowthField> fields,
    Future<void> Function(Map<String, Object?>) save, {
    String description = '',
  }) async {
    await showDialog<void>(
      context: context,
      builder: (context) => _GrowthEditor(
        title: title,
        fields: fields,
        save: save,
        tr: tr,
        description: description,
      ),
    );
  }

  void _coupon(Map<String, dynamic> row) {
    final code = growthText(row, 'code');
    _editor(
      'Coupon',
      [
        _GrowthField(
          'code',
          'Coupon code',
          code,
          readOnly: code.isNotEmpty,
          validate: (text) => RegExp(r'^[A-Za-z0-9_-]{2,32}$').hasMatch(text)
              ? null
              : 'Use 2 to 32 letters, digits, - or _.',
        ),
        _currency('amount', 'Discount (₹)', row['amount'], positive: true),
        _currency('minimum', 'Minimum basket (₹)', row['minimum'] ?? 0),
        _whole(
          'global_limit',
          'Total uses (optional)',
          row['global_limit'],
          optional: true,
        ),
        _whole(
          'per_user_limit',
          'Uses per customer (optional)',
          row['per_user_limit'],
          optional: true,
        ),
        _dateTime(
          'starts_at',
          'Starts (IST, optional)',
          row['starts_at'],
          optional: true,
        ),
        _dateTime(
          'ends_at',
          'Ends (IST, optional)',
          row['ends_at'],
          optional: true,
        ),
        _GrowthField('active', 'Active', row['active'] ?? true),
      ],
      (data) => _rpc('save_growth_coupon', {
        'p_coupon': {
          'code': data['code'],
          'amount': _parseRupees(data['amount'] as String),
          'minimum': _parseRupees(data['minimum'] as String),
          'global_limit': int.tryParse(data['global_limit'] as String),
          'per_user_limit': int.tryParse(data['per_user_limit'] as String),
          'starts_at': _parseIndia(
            data['starts_at'] as String,
          )?.toIso8601String(),
          'ends_at': _parseIndia(data['ends_at'] as String)?.toIso8601String(),
          'active': data['active'],
        },
      }),
    );
  }

  Future<void> _combo(
    List<Product> products,
    List<Map<String, dynamic>> recipes,
    Map<String, dynamic> row,
  ) async {
    final current = growthText(row, 'product_id');
    final used = {
      for (final recipe in recipes) growthText(recipe, 'product_id'),
    };
    final productOptions = {
      for (final product in products)
        if (product.id == current || !used.contains(product.id))
          product.id: product.name,
    };
    await showDialog<void>(
      context: context,
      builder: (context) => _ComboEditor(
        tr: tr,
        productOptions: productOptions,
        row: row,
        save: (product, parts, active) => _rpc('save_growth_combo', {
          'p_combo': {
            'product_id': product,
            'components': parts,
            'active': active,
          },
        }),
      ),
    );
  }

  void _society(Map<String, String> zones, Map<String, dynamic> row) => _editor(
    'Society',
    [
      _GrowthField('name', 'Society name', growthText(row, 'name')),
      _GrowthField('zone_id', 'Delivery zone', row['zone_id'], choices: zones),
      _GrowthField('active', 'Active', row['active'] ?? true),
    ],
    (data) => _rpc('save_growth_society', {
      'p_society': {if (row['id'] != null) 'id': row['id'], ...data},
    }),
  );

  void _slot(
    Map<String, String> zones,
    Map<String, String> societies,
    Map<String, dynamic> row,
  ) => _editor(
    'Delivery slot',
    [
      _GrowthField('zone_id', 'Delivery zone', row['zone_id'], choices: zones),
      _GrowthField(
        'society_id',
        'Destination',
        row['society_id'] ?? '',
        choices: {'': tr('General delivery'), ...societies},
      ),
      _dateTime('starts_at', 'Starts (IST)', row['starts_at']),
      _dateTime('ends_at', 'Ends (IST)', row['ends_at']),
      _whole('capacity', 'Order capacity', row['capacity'] ?? 10),
      _GrowthField('active', 'Active', row['active'] ?? true),
    ],
    (data) => _rpc('save_growth_slot', {
      'p_slot': {
        if (row['id'] != null) 'id': row['id'],
        ...data,
        'starts_at': _parseIndia(
          data['starts_at'] as String,
        )?.toIso8601String(),
        'ends_at': _parseIndia(data['ends_at'] as String)?.toIso8601String(),
        'capacity': int.tryParse(data['capacity'] as String),
      },
    }),
  );

  void _freeDelivery(Map<String, dynamic> row) => _editor(
    'Free delivery',
    [
      _currency(
        'threshold',
        'Free delivery from (₹, optional)',
        row['free_delivery_threshold'],
        optional: true,
      ),
    ],
    (data) => _rpc('save_growth_free_delivery', {
      'p_zone_id': row['id'],
      'p_threshold': _parseRupees(data['threshold'] as String),
    }),
    description: growthText(row, 'name'),
  );

  void _enquiry(Map<String, dynamic> row) => _editor(
    'Review enquiry',
    [
      _GrowthField(
        'status',
        'Status',
        row['status'],
        choices: growthEnquiryStatuses.map(
          (key, value) => MapEntry(key, tr(value)),
        ),
      ),
      _GrowthField(
        'staff_note',
        'Staff note',
        row['staff_note'],
        optional: true,
        multiline: true,
      ),
    ],
    (data) => _rpc('review_growth_bulk', {
      'p_id': row['id'],
      'p_status': data['status'],
      'p_staff_note': data['staff_note'],
    }),
    description: [
      growthText(row, 'customer'),
      growthText(row, 'contact'),
      growthText(row, 'needed_on'),
      growthText(row, 'message'),
    ].where((value) => value.isNotEmpty).join('\n'),
  );
}

const _gujarati = {
  'Growth settings': 'વૃદ્ધિ સેટિંગ્સ',
  'Features': 'સુવિધાઓ',
  'Try again': 'ફરી પ્રયત્ન કરો',
  'Could not load growth settings.': 'વૃદ્ધિ સેટિંગ્સ લોડ થઈ શક્યાં નહીં.',
  'Connect the bakery backend to manage these features.':
      'આ સુવિધાઓ માટે બેકરી સર્વર જોડો.',
  'Staff access is required.': 'સ્ટાફની મંજૂરી જરૂરી છે.',
  'Coupons': 'કૂપન',
  'Component combos': 'ઉત્પાદન કોમ્બો',
  'Society delivery': 'સોસાયટી ડિલિવરી',
  'Loyalty points': 'લોયલ્ટી પોઈન્ટ',
  'Redeem loyalty points': 'લોયલ્ટી પોઈન્ટ વાપરો',
  'Redeem points on online payments': 'ઑનલાઇન ચુકવણીમાં પોઈન્ટ વાપરો',
  'Society group baskets': 'સોસાયટીની સામૂહિક ટોપલીઓ',
  'Cart reminders': 'ટોપલીની યાદ અપાવો',
  'Additional referral checks': 'રેફરલની વધારાની તપાસ',
  'Membership programmes': 'સભ્યપદ યોજનાઓ',
  'Membership discounts at checkout': 'ચેકઆઉટમાં સભ્યપદની છૂટ',
  'Customer feedback': 'ગ્રાહક પ્રતિસાદ',
  'Festival campaigns': 'તહેવારની ઝુંબેશ',
  'Customer referrals': 'ગ્રાહક રેફરલ',
  'Weekly orders': 'સાપ્તાહિક ઓર્ડર',
  'Special-order requests': 'ખાસ ઓર્ડરની વિનંતીઓ',
  'Personalized recommendations': 'વ્યક્તિગત ભલામણો',
  'Birthday reminders': 'જન્મદિવસની યાદ અપાવો',
  'Societies': 'સોસાયટીઓ',
  'Delivery slots': 'ડિલિવરીના સમય',
  'Free delivery': 'મફત ડિલિવરી',
  'Add': 'ઉમેરો',
  'Edit': 'ફેરફાર કરો',
  'Save': 'સાચવો',
  'Back': 'પાછા',
  'No entries yet.': 'હજુ કોઈ નોંધ નથી.',
  'Product': 'ઉત્પાદન',
  'Products': 'ઉત્પાદનો',
  'Local delivery': 'સ્થાનિક ડિલિવરી',
  'General delivery': 'સામાન્ય ડિલિવરી',
  'booked': 'બુક થયેલા',
  'No threshold': 'કોઈ ન્યૂનતમ રકમ નથી',
  'From': 'થી',
  'Active': 'સક્રિય',
  'Paused': 'થોભાવેલ',
  'Next order': 'આગામી ઓર્ડર',
  'Approved': 'મંજૂર',
  'Waiting for approval': 'મંજૂરીની રાહમાં',
  'Weekly plan': 'સાપ્તાહિક યોજના',
  'Actions': 'ક્રિયાઓ',
  'Pause plan': 'યોજના થોભાવો',
  'Approve plan': 'યોજના મંજૂર કરો',
  'Create due order': 'આજનો ઓર્ડર બનાવો',
  'Coupon': 'કૂપન',
  'Coupon code': 'કૂપન કોડ',
  'Discount (₹)': 'છૂટ (₹)',
  'Minimum basket (₹)': 'ન્યૂનતમ ખરીદી (₹)',
  'Total uses (optional)': 'કુલ ઉપયોગ (વૈકલ્પિક)',
  'Uses per customer (optional)': 'ગ્રાહક દીઠ ઉપયોગ (વૈકલ્પિક)',
  'Starts (IST, optional)': 'શરૂઆત (IST, વૈકલ્પિક)',
  'Ends (IST, optional)': 'સમાપ્તિ (IST, વૈકલ્પિક)',
  'Combo recipe': 'કોમ્બોના ઘટકો',
  'Sell as': 'આ તરીકે વેચો',
  'Add component': 'ઘટક ઉમેરો',
  'Remove component': 'ઘટક દૂર કરો',
  'Quantity': 'જથ્થો',
  'Society': 'સોસાયટી',
  'Society name': 'સોસાયટીનું નામ',
  'Delivery zone': 'ડિલિવરી વિસ્તાર',
  'Delivery slot': 'ડિલિવરીનો સમય',
  'Destination': 'ગંતવ્ય',
  'Starts (IST)': 'શરૂઆત (IST)',
  'Ends (IST)': 'સમાપ્તિ (IST)',
  'Order capacity': 'ઓર્ડરની ક્ષમતા',
  'Free delivery from (₹, optional)': 'મફત ડિલિવરીની રકમ (₹, વૈકલ્પિક)',
  'Bulk order': 'મોટો ઓર્ડર',
  'Office snack order': 'ઓફિસ માટે નાસ્તાનો ઓર્ડર',
  'Celebration order': 'ઉજવણીનો ઓર્ડર',
  'Birthday cake preorder': 'જન્મદિવસની કેકનો આગોતરો ઓર્ડર',
  'Festival hamper order': 'તહેવારના હેમ્પરનો ઓર્ડર',
  'Special order': 'ખાસ ઓર્ડર',
  'Pending': 'બાકી',
  'In progress': 'ચાલુ છે',
  'Closed': 'બંધ',
  'Review enquiry': 'વિનંતી જુઓ',
  'Status': 'સ્થિતિ',
  'Staff note': 'સ્ટાફ નોંધ',
  'Required': 'જરૂરી',
  'Enter a positive whole number.': 'હકારાત્મક પૂર્ણાંક લખો.',
  'Enter a valid rupee amount.': 'રૂપિયાની માન્ય રકમ લખો.',
  'Use YYYY-MM-DD HH:MM.': 'YYYY-MM-DD HH:MM વાપરો.',
  'Use 2 to 32 letters, digits, - or _.':
      '2 થી 32 અક્ષરો, આંકડા, - અથવા _ લખો.',
  'Select a product and 2 to 20 total component units.':
      'એક ઉત્પાદન અને કુલ 2 થી 20 ઘટક એકમો પસંદ કરો.',
  'Set the combo selling price at or above its total component cost.':
      'કોમ્બોની વેચાણ કિંમત તેના ઘટકોના કુલ ખર્ચ જેટલી કે તેથી વધુ રાખો.',
};

const _hindi = {
  'Growth settings': 'व्यापार बढ़ाने की सेटिंग',
  'Features': 'सुविधाएँ',
  'Try again': 'फिर प्रयास करें',
  'Could not load growth settings.': 'व्यापार की सेटिंग नहीं खुल सकीं।',
  'Connect the bakery backend to manage these features.':
      'इन सुविधाओं के लिए बेकरी सर्वर जोड़ें।',
  'Staff access is required.': 'स्टाफ़ की अनुमति आवश्यक है।',
  'Coupons': 'कूपन',
  'Component combos': 'उत्पाद कॉम्बो',
  'Society delivery': 'सोसाइटी डिलीवरी',
  'Loyalty points': 'लॉयल्टी अंक',
  'Redeem loyalty points': 'लॉयल्टी अंक इस्तेमाल करें',
  'Redeem points on online payments': 'ऑनलाइन भुगतान में अंक इस्तेमाल करें',
  'Society group baskets': 'सोसाइटी की साझा टोकरियाँ',
  'Cart reminders': 'टोकरी की याद दिलाएँ',
  'Additional referral checks': 'रेफ़रल की अतिरिक्त जाँच',
  'Membership programmes': 'सदस्यता योजनाएँ',
  'Membership discounts at checkout': 'चेकआउट पर सदस्यता छूट',
  'Customer feedback': 'ग्राहक की प्रतिक्रिया',
  'Festival campaigns': 'त्योहार के अभियान',
  'Customer referrals': 'ग्राहक रेफ़रल',
  'Weekly orders': 'साप्ताहिक ऑर्डर',
  'Special-order requests': 'विशेष ऑर्डर के अनुरोध',
  'Personalized recommendations': 'व्यक्तिगत सुझाव',
  'Birthday reminders': 'जन्मदिन की याद दिलाएँ',
  'Societies': 'सोसाइटियाँ',
  'Delivery slots': 'डिलीवरी के समय',
  'Free delivery': 'मुफ़्त डिलीवरी',
  'Add': 'जोड़ें',
  'Edit': 'बदलें',
  'Save': 'सहेजें',
  'Back': 'वापस',
  'No entries yet.': 'अभी कोई प्रविष्टि नहीं है।',
  'Product': 'उत्पाद',
  'Products': 'उत्पाद',
  'Local delivery': 'स्थानीय डिलीवरी',
  'General delivery': 'सामान्य डिलीवरी',
  'booked': 'बुक किए गए',
  'No threshold': 'कोई न्यूनतम राशि नहीं',
  'From': 'से',
  'Active': 'सक्रिय',
  'Paused': 'रुका हुआ',
  'Next order': 'अगला ऑर्डर',
  'Approved': 'मंज़ूर',
  'Waiting for approval': 'मंज़ूरी बाकी',
  'Weekly plan': 'साप्ताहिक योजना',
  'Actions': 'कार्रवाई',
  'Pause plan': 'योजना रोकें',
  'Approve plan': 'योजना मंज़ूर करें',
  'Create due order': 'निर्धारित ऑर्डर बनाएँ',
  'Coupon': 'कूपन',
  'Coupon code': 'कूपन कोड',
  'Discount (₹)': 'छूट (₹)',
  'Minimum basket (₹)': 'न्यूनतम खरीद (₹)',
  'Total uses (optional)': 'कुल उपयोग (वैकल्पिक)',
  'Uses per customer (optional)': 'प्रति ग्राहक उपयोग (वैकल्पिक)',
  'Starts (IST, optional)': 'शुरुआत (IST, वैकल्पिक)',
  'Ends (IST, optional)': 'समाप्ति (IST, वैकल्पिक)',
  'Combo recipe': 'कॉम्बो की सामग्री',
  'Sell as': 'इस नाम से बेचें',
  'Add component': 'सामग्री जोड़ें',
  'Remove component': 'सामग्री हटाएँ',
  'Quantity': 'मात्रा',
  'Society': 'सोसाइटी',
  'Society name': 'सोसाइटी का नाम',
  'Delivery zone': 'डिलीवरी क्षेत्र',
  'Delivery slot': 'डिलीवरी का समय',
  'Destination': 'गंतव्य',
  'Starts (IST)': 'शुरुआत (IST)',
  'Ends (IST)': 'समाप्ति (IST)',
  'Order capacity': 'ऑर्डर की क्षमता',
  'Free delivery from (₹, optional)':
      'मुफ़्त डिलीवरी की न्यूनतम राशि (₹, वैकल्पिक)',
  'Bulk order': 'बड़ा ऑर्डर',
  'Office snack order': 'कार्यालय के लिए नाश्ते का ऑर्डर',
  'Celebration order': 'समारोह का ऑर्डर',
  'Birthday cake preorder': 'जन्मदिन के केक का अग्रिम ऑर्डर',
  'Festival hamper order': 'त्योहार के उपहार पैक का ऑर्डर',
  'Special order': 'विशेष ऑर्डर',
  'Pending': 'बाकी',
  'In progress': 'कार्य जारी',
  'Closed': 'बंद',
  'Review enquiry': 'पूछताछ देखें',
  'Status': 'स्थिति',
  'Staff note': 'स्टाफ़ की टिप्पणी',
  'Required': 'ज़रूरी',
  'Enter a positive whole number.': 'धनात्मक पूर्ण संख्या दर्ज करें।',
  'Enter a valid rupee amount.': 'रुपये में सही राशि दर्ज करें।',
  'Use YYYY-MM-DD HH:MM.': 'YYYY-MM-DD HH:MM इस्तेमाल करें।',
  'Use 2 to 32 letters, digits, - or _.':
      '2 से 32 अक्षर, अंक, - या _ इस्तेमाल करें।',
  'Select a product and 2 to 20 total component units.':
      'एक उत्पाद और कुल 2 से 20 सामग्री इकाइयाँ चुनें।',
  'Set the combo selling price at or above its total component cost.':
      'कॉम्बो का बिक्री मूल्य उसकी कुल सामग्री लागत के बराबर या अधिक रखें।',
};
