import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/models.dart';
import '../../core/providers.dart';
import '../customer/localization.dart';
import '../customer/widgets.dart';
import 'growth_data.dart';
import 'growth_share.dart';

final _activeCampaigns = FutureProvider.autoDispose<List<Map<String, dynamic>>>(
  (ref) async {
    final client = ref.watch(connectedClientProvider);
    if (client == null) return [];
    try {
      return growthList(await client.rpc('list_growth_campaigns'));
    } on PostgrestException catch (error) {
      if (error.code == 'PGRST202' || error.code == '42883') return [];
      rethrow;
    }
  },
);

class GrowthCampaignPage extends ConsumerWidget {
  const GrowthCampaignPage({this.campaignId, super.key});
  final String? campaignId;

  @override
  Widget build(BuildContext context, WidgetRef ref) => CustomerPage(
    children: [
      PageHeading(_retentionCopy(context, 'campaigns')),
      ref
          .watch(_activeCampaigns)
          .when(
            loading: CustomerLoading.new,
            error: (error, _) => CustomerError(
              error,
              retry: () => ref.invalidate(_activeCampaigns),
            ),
            data: (campaigns) {
              final visible = campaigns.where(
                (row) => campaignId == null || row['id'] == campaignId,
              );
              if (visible.isEmpty) {
                return Text(_retentionCopy(context, 'empty'));
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final row in visible) _campaignCard(context, row),
                ],
              );
            },
          ),
    ],
  );

  Widget _campaignCard(BuildContext context, Map<String, dynamic> row) {
    final language = Localizations.localeOf(context).languageCode;
    final localized = growthText(row, 'title_$language');
    final title = localized.isEmpty ? growthText(row, 'title_en') : localized;
    final coupon = growthText(row, 'coupon_code');
    return Card.outlined(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 6),
            SelectableText(coupon),
            GrowthShareButton.campaign(
              campaignId: growthText(row, 'id'),
              title: title,
              couponCode: coupon,
            ),
          ],
        ),
      ),
    );
  }
}

final _retentionCustomer = FutureProvider.autoDispose<Map<String, dynamic>>((
  ref,
) async {
  final client = ref.watch(connectedClientProvider);
  final user = ref.watch(userProvider).valueOrNull;
  if (client == null || user == null) return {};
  return growthObject(await client.rpc('get_growth_retention'));
});

final _retentionStaff = FutureProvider.autoDispose<Map<String, dynamic>>((
  ref,
) async {
  final client = ref.watch(connectedClientProvider);
  final user = ref.watch(userProvider).valueOrNull;
  if (client == null || user?.isAdmin != true) return {};
  return growthObject(await client.rpc('get_growth_retention_admin'));
});

class GrowthRetentionCustomerPanel extends ConsumerWidget {
  const GrowthRetentionCustomerPanel({required this.flags, super.key});
  final GrowthFlags flags;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!flags.retentionReady) return const SizedBox.shrink();
    final loaded = ref.watch(_retentionCustomer);
    return loaded.when(
      loading: () => const LinearProgressIndicator(),
      error: (_, _) => TextButton(
        onPressed: () => ref.invalidate(_retentionCustomer),
        child: Text(_retentionCopy(context, 'reload')),
      ),
      data: (data) {
        final membership = growthObject(data['membership']);
        final programs = growthList(data['programs']);
        final feedback = growthList(data['feedback']);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (flags.memberships || membership.isNotEmpty)
              Card.outlined(
                child: Column(
                  children: [
                    ListTile(
                      leading: const Icon(Icons.card_membership),
                      title: Text(_retentionCopy(context, 'membership')),
                    ),
                    if (membership.isNotEmpty)
                      ListTile(
                        title: Text(growthText(membership, 'title')),
                        subtitle: Text(
                          _programDetails(context, membership, flags),
                        ),
                        trailing: TextButton(
                          onPressed: () => _membership(context, ref, null),
                          child: Text(_retentionCopy(context, 'leave')),
                        ),
                      ),
                    if (flags.memberships)
                      for (final item in programs)
                        if (item['id'] != membership['id'])
                          ListTile(
                            title: Text(growthText(item, 'title')),
                            subtitle: Text(
                              _programDetails(context, item, flags),
                            ),
                            trailing: TextButton(
                              onPressed: () => _membership(
                                context,
                                ref,
                                growthText(item, 'id'),
                              ),
                              child: Text(_retentionCopy(context, 'join')),
                            ),
                          ),
                    if (membership.isEmpty && programs.isEmpty)
                      ListTile(
                        subtitle: Text(_retentionCopy(context, 'no-programs')),
                      ),
                  ],
                ),
              ),
            if (flags.feedback || feedback.isNotEmpty)
              Card.outlined(
                child: Column(
                  children: [
                    ListTile(
                      leading: const Icon(Icons.forum_outlined),
                      title: Text(_retentionCopy(context, 'feedback')),
                      trailing: flags.feedback
                          ? TextButton(
                              onPressed: () => _feedback(context, ref),
                              child: Text(_retentionCopy(context, 'send')),
                            )
                          : null,
                    ),
                    for (final item in feedback)
                      ListTile(
                        title: Text(growthText(item, 'message')),
                        subtitle: Text(
                          growthText(item, 'response').isEmpty
                              ? _retentionCopy(context, 'pending')
                              : growthText(item, 'response'),
                        ),
                      ),
                    if (feedback.isEmpty)
                      ListTile(
                        subtitle: Text(_retentionCopy(context, 'no-feedback')),
                      ),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }

  Future<void> _membership(
    BuildContext context,
    WidgetRef ref,
    String? id,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          _retentionCopy(context, id == null ? 'leave-title' : 'join-title'),
        ),
        content: Text(
          _retentionCopy(context, id == null ? 'leave-body' : 'join-body'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(cx(context, 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(cx(context, 'Confirm')),
          ),
        ],
      ),
    );
    if (confirmed == true && context.mounted) {
      await _send(context, ref, 'set_my_growth_membership', {
        'p_program_id': id,
      });
    }
  }

  Future<void> _feedback(BuildContext context, WidgetRef ref) async {
    final orders = ref.read(ordersProvider).valueOrNull ?? <BakeryOrder>[];
    final payload = await showDialog<Map<String, Object?>>(
      context: context,
      builder: (_) => _FeedbackForm(orders: orders),
    );
    if (payload != null && context.mounted) {
      await _send(context, ref, 'submit_growth_feedback', payload);
    }
  }

  Future<void> _send(
    BuildContext context,
    WidgetRef ref,
    String rpc,
    Map<String, Object?> params,
  ) async {
    try {
      await ref.read(connectedClientProvider)?.rpc(rpc, params: params);
      if (context.mounted) ref.invalidate(_retentionCustomer);
    } catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(growthError(error))));
      }
    }
  }
}

class _FeedbackForm extends StatefulWidget {
  const _FeedbackForm({required this.orders});
  final List<BakeryOrder> orders;

  @override
  State<_FeedbackForm> createState() => _FeedbackFormState();
}

class _FeedbackFormState extends State<_FeedbackForm> {
  final _message = TextEditingController();
  final _form = GlobalKey<FormState>();
  String _kind = 'feedback';
  int _rating = 5;
  String? _order;

  @override
  void dispose() {
    _message.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(_retentionCopy(context, 'feedback')),
    content: SizedBox(
      width: 380,
      child: SingleChildScrollView(
        child: Form(
          key: _form,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                initialValue: _kind,
                items: [
                  for (final kind in ['feedback', 'complaint'])
                    DropdownMenuItem(
                      value: kind,
                      child: Text(_retentionCopy(context, kind)),
                    ),
                ],
                onChanged: (value) =>
                    setState(() => _kind = value ?? 'feedback'),
              ),
              DropdownButtonFormField<int>(
                decoration: InputDecoration(
                  labelText: _retentionCopy(context, 'rating'),
                ),
                initialValue: _rating,
                items: [
                  for (var i = 1; i <= 5; i++)
                    DropdownMenuItem(value: i, child: Text('$i / 5')),
                ],
                onChanged: (value) => setState(() => _rating = value ?? 5),
              ),
              if (widget.orders.isNotEmpty)
                DropdownButtonFormField<String>(
                  isExpanded: true,
                  initialValue: _order ?? '',
                  decoration: InputDecoration(
                    labelText: _retentionCopy(context, 'order'),
                  ),
                  items: [
                    DropdownMenuItem(
                      value: '',
                      child: Text(_retentionCopy(context, 'no-order')),
                    ),
                    for (final order in widget.orders.take(20))
                      DropdownMenuItem(
                        value: order.id,
                        child: Text(
                          '#${order.id.split('-').first} · ${money(order.quote.total)}',
                        ),
                      ),
                  ],
                  onChanged: (value) =>
                      setState(() => _order = value == '' ? null : value),
                ),
              TextFormField(
                controller: _message,
                minLines: 2,
                maxLines: 5,
                maxLength: 800,
                decoration: InputDecoration(
                  labelText: _retentionCopy(context, 'message'),
                ),
                validator: (value) => (value?.trim().length ?? 0) < 8
                    ? _retentionCopy(context, 'message-length')
                    : null,
              ),
            ],
          ),
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: Text(cx(context, 'Cancel')),
      ),
      FilledButton(
        onPressed: () {
          if (_form.currentState?.validate() != true) return;
          Navigator.of(context).pop({
            'p_kind': _kind,
            'p_rating': _rating,
            'p_message': _message.text.trim(),
            'p_order_id': _order,
          });
        },
        child: Text(_retentionCopy(context, 'send')),
      ),
    ],
  );
}

class GrowthRetentionStaffPanel extends ConsumerWidget {
  const GrowthRetentionStaffPanel({
    required this.flags,
    required this.coupons,
    super.key,
  });
  final GrowthFlags flags;
  final List<Map<String, dynamic>> coupons;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!flags.retentionReady) return const SizedBox.shrink();
    return ref
        .watch(_retentionStaff)
        .when(
          loading: () => const LinearProgressIndicator(),
          error: (_, _) => TextButton(
            onPressed: () => ref.invalidate(_retentionStaff),
            child: Text(_retentionCopy(context, 'reload')),
          ),
          data: (data) => Column(
            children: [
              _StaffSection(
                title: _retentionCopy(context, 'membership'),
                add: () => _program(context, ref, {}),
                children: [
                  for (final row in growthList(data['programs']))
                    ListTile(
                      title: Text(growthText(row, 'title')),
                      subtitle: Text(
                        '${growthInt(row, 'member_count')} · ${_programDetails(context, row, flags)}',
                      ),
                      trailing: const Icon(Icons.edit_outlined),
                      onTap: () => _program(context, ref, row),
                    ),
                ],
              ),
              _StaffSection(
                title: _retentionCopy(context, 'feedback'),
                children: [
                  for (final row in growthList(data['feedback']))
                    ListTile(
                      title: Text(
                        '${growthInt(row, 'rating')}/5 · ${growthText(row, 'message')}',
                      ),
                      subtitle: Text(
                        [
                          _retentionCopy(context, growthText(row, 'kind')),
                          if (growthText(row, 'order_id').isNotEmpty)
                            '#${growthText(row, 'order_id').split('-').first}',
                          if (growthText(row, 'response').isNotEmpty)
                            growthText(row, 'response'),
                        ].join(' · '),
                      ),
                      trailing: row['open'] == true
                          ? TextButton(
                              onPressed: () => _resolve(context, ref, row),
                              child: Text(_retentionCopy(context, 'resolve')),
                            )
                          : null,
                    ),
                ],
              ),
              _StaffSection(
                title: _retentionCopy(context, 'campaigns'),
                add: coupons.isEmpty ? null : () => _campaign(context, ref, {}),
                children: [
                  for (final row in growthList(data['campaigns']))
                    ListTile(
                      title: Text(growthText(row, 'title_en')),
                      subtitle: Text(
                        '${growthText(row, 'coupon_code')} · ${_retentionCopy(context, row['active'] == true ? 'active' : 'paused')}',
                      ),
                      trailing: const Icon(Icons.edit_outlined),
                      onTap: () => _campaign(context, ref, row),
                    ),
                ],
              ),
            ],
          ),
        );
  }

  Future<void> _program(
    BuildContext context,
    WidgetRef ref,
    Map<String, dynamic> row,
  ) async {
    final params = await showDialog<Map<String, Object?>>(
      context: context,
      builder: (_) => _RetentionStaffForm(
        title: _retentionCopy(context, 'membership'),
        row: row,
        fields: const [('title', 'name', 80), ('details', 'benefits', 400)],
        includeActive: true,
        includeDiscount: flags.supports('growth_membership_discounts'),
      ),
    );
    if (params != null && context.mounted) {
      final supportsDiscount = flags.supports('growth_membership_discounts');
      await _write(
        context,
        ref,
        supportsDiscount
            ? 'save_growth_membership_benefits'
            : 'save_growth_membership',
        {
          'p_id': row['id'],
          'p_title': params['title'],
          'p_details': params['details'],
          if (supportsDiscount)
            'p_discount_percent': params['discount_percent'],
          'p_active': params['active'],
        },
      );
    }
  }

  Future<void> _resolve(
    BuildContext context,
    WidgetRef ref,
    Map<String, dynamic> row,
  ) async {
    final params = await showDialog<Map<String, Object?>>(
      context: context,
      builder: (_) => _RetentionStaffForm(
        title: _retentionCopy(context, 'resolve'),
        row: const {},
        fields: const [('response', 'response', 800)],
      ),
    );
    if (params != null && context.mounted) {
      await _write(context, ref, 'resolve_growth_feedback', {
        'p_id': row['id'],
        'p_response': params['response'],
      });
    }
  }

  Future<void> _campaign(
    BuildContext context,
    WidgetRef ref,
    Map<String, dynamic> row,
  ) async {
    final params = await showDialog<Map<String, Object?>>(
      context: context,
      builder: (_) => _RetentionStaffForm(
        title: _retentionCopy(context, 'campaigns'),
        row: row,
        fields: const [
          ('title_en', 'english-name', 80),
          ('title_gu', 'gujarati-name', 80),
          ('title_hi', 'hindi-name', 80),
        ],
        includeActive: true,
        coupons: coupons.map((coupon) => growthText(coupon, 'code')).toList(),
      ),
    );
    if (params != null && context.mounted) {
      await _write(context, ref, 'save_growth_campaign', {
        'p_campaign': {'id': row['id'], ...params},
      });
    }
  }

  Future<void> _write(
    BuildContext context,
    WidgetRef ref,
    String rpc,
    Map<String, Object?> params,
  ) async {
    try {
      await ref.read(connectedClientProvider)?.rpc(rpc, params: params);
      if (context.mounted) ref.invalidate(_retentionStaff);
    } catch (error) {
      if (context.mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text(growthError(error))));
      }
    }
  }
}

class _StaffSection extends StatelessWidget {
  const _StaffSection({required this.title, required this.children, this.add});
  final String title;
  final List<Widget> children;
  final VoidCallback? add;

  @override
  Widget build(BuildContext context) => Card.outlined(
    child: Column(
      children: [
        ListTile(
          title: Text(title, style: Theme.of(context).textTheme.titleMedium),
          trailing: add == null
              ? null
              : IconButton(
                  onPressed: add,
                  icon: const Icon(Icons.add),
                  tooltip: cx(context, 'Add'),
                ),
        ),
        if (children.isEmpty)
          ListTile(subtitle: Text(_retentionCopy(context, 'empty'))),
        ...children,
      ],
    ),
  );
}

class _RetentionStaffForm extends StatefulWidget {
  const _RetentionStaffForm({
    required this.title,
    required this.row,
    required this.fields,
    this.includeActive = false,
    this.includeDiscount = false,
    this.coupons,
  });

  final String title;
  final Map<String, dynamic> row;
  final List<(String key, String label, int limit)> fields;
  final bool includeActive;
  final bool includeDiscount;
  final List<String>? coupons;

  @override
  State<_RetentionStaffForm> createState() => _RetentionStaffFormState();
}

class _RetentionStaffFormState extends State<_RetentionStaffForm> {
  final _form = GlobalKey<FormState>();
  late final _values = {
    for (final (key, _, _) in widget.fields)
      key: TextEditingController(text: growthText(widget.row, key)),
  };
  late bool _active = widget.row['active'] == true;
  late int _discount = growthInt(widget.row, 'discount_percent').clamp(0, 10);
  late String? _coupon =
      widget.coupons?.contains(widget.row['coupon_code']) == true
      ? widget.row['coupon_code'] as String
      : widget.coupons?.firstOrNull;
  late DateTime _starts = _campaignDay('starts_at', growthToday());
  late DateTime _ends = _campaignDay(
    'ends_at',
    growthToday().add(const Duration(days: 7)),
  );

  DateTime _campaignDay(String key, DateTime fallback) {
    final parsed = DateTime.tryParse(growthText(widget.row, key));
    if (parsed == null) return fallback;
    final india = growthIndiaTime(parsed);
    return DateTime(india.year, india.month, india.day);
  }

  @override
  void dispose() {
    for (final controller in _values.values) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _date(bool starts) async {
    final current = starts ? _starts : _ends;
    final selected = await showDatePicker(
      context: context,
      initialDate: current,
      firstDate: DateTime(current.year - 2),
      lastDate: DateTime(current.year + 3),
    );
    if (selected != null && mounted) {
      setState(() {
        if (starts) {
          _starts = selected;
          if (!_ends.isAfter(_starts)) {
            _ends = _starts.add(const Duration(days: 1));
          }
        } else {
          _ends = selected;
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: SizedBox(
      width: 400,
      child: SingleChildScrollView(
        child: Form(
          key: _form,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (key, label, limit) in widget.fields)
                TextFormField(
                  controller: _values[key],
                  maxLength: limit,
                  maxLines: limit > 80 ? 3 : 1,
                  decoration: InputDecoration(
                    labelText: _retentionCopy(context, label),
                  ),
                  validator: (value) => (value?.trim().length ?? 0) < 2
                      ? _retentionCopy(context, 'required')
                      : null,
                ),
              if (widget.coupons case final coupons?) ...[
                DropdownButtonFormField<String>(
                  initialValue: _coupon,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: cx(context, 'Coupon code'),
                  ),
                  items: [
                    for (final value in coupons)
                      DropdownMenuItem(value: value, child: Text(value)),
                  ],
                  onChanged: (value) => setState(() => _coupon = value),
                ),
                ListTile(
                  title: Text(_retentionCopy(context, 'start')),
                  subtitle: Text('${growthDate(_starts)} · 00:00 IST'),
                  onTap: () => _date(true),
                ),
                ListTile(
                  title: Text(_retentionCopy(context, 'end')),
                  subtitle: Text('${growthDate(_ends)} · 00:00 IST'),
                  onTap: () => _date(false),
                ),
              ],
              if (widget.includeDiscount) ...[
                DropdownButtonFormField<int>(
                  initialValue: _discount,
                  decoration: InputDecoration(
                    labelText: _retentionCopy(context, 'discount-percent'),
                  ),
                  items: [
                    for (var percent = 0; percent <= 10; percent++)
                      DropdownMenuItem(
                        value: percent,
                        child: Text('$percent%'),
                      ),
                  ],
                  onChanged: (value) => setState(() => _discount = value ?? 0),
                ),
                Text(_retentionCopy(context, 'discount-policy')),
              ],
              if (widget.includeActive)
                SwitchListTile(
                  value: _active,
                  onChanged: (value) => setState(() => _active = value),
                  title: Text(_retentionCopy(context, 'active')),
                ),
            ],
          ),
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: Text(cx(context, 'Cancel')),
      ),
      FilledButton(
        onPressed: () {
          if (_form.currentState?.validate() != true) return;
          if (widget.coupons != null &&
              (_coupon == null || !_ends.isAfter(_starts))) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(_retentionCopy(context, 'period'))),
            );
            return;
          }
          Navigator.of(context).pop({
            for (final entry in _values.entries)
              entry.key: entry.value.text.trim(),
            if (widget.includeActive) 'active': _active,
            if (widget.includeDiscount) 'discount_percent': _discount,
            if (widget.coupons != null) ...{
              'coupon_code': _coupon,
              'starts_at': growthIndiaInstant(_starts, 0, 0).toIso8601String(),
              'ends_at': growthIndiaInstant(_ends, 0, 0).toIso8601String(),
            },
          });
        },
        child: Text(cx(context, 'Save')),
      ),
    ],
  );
}

String _programDetails(
  BuildContext context,
  Map<String, dynamic> row,
  GrowthFlags flags,
) {
  final details = growthText(row, 'details');
  final percent = growthInt(row, 'discount_percent');
  if (percent == 0 || !flags['growth_membership_discounts']) return details;
  return [
    details,
    _retentionCopy(context, 'discount-percent'),
    '$percent%',
  ].join(' · ');
}

String _retentionCopy(BuildContext context, String key) {
  final copy = _strings[key] ?? (key, key, key);
  return customerLocalized(
    context,
    english: copy.$1,
    gujarati: copy.$2,
    hindi: copy.$3,
  );
}

const _strings = {
  'discount-percent': (
    'Up to this discount',
    'આટલું ડિસ્કાઉન્ટ',
    'इतनी छूट तक',
  ),
  'discount-policy': (
    'Applies at checkout within the available margin unless a coupon or points are used.',
    'કૂપન અથવા પોઇન્ટ ન વાપર્યાં હોય તો ઉપલબ્ધ માર્જિનમાં ચેકઆઉટ વખતે લાગુ પડે છે.',
    'कूपन या अंक इस्तेमाल न होने पर उपलब्ध मार्जिन के भीतर चेकआउट पर लागू होता है।',
  ),
  'reload': (
    'Reload bakery programmes',
    'બેકરી કાર્યક્રમો ફરી લોડ કરો',
    'बेकरी कार्यक्रम फिर से लोड करें',
  ),
  'membership': ('Bakery membership', 'બેકરી સભ્યપદ', 'बेकरी सदस्यता'),
  'join': ('Join', 'જોડાઓ', 'जुड़ें'),
  'leave': ('Leave', 'છોડો', 'छोड़ें'),
  'join-title': (
    'Join this programme?',
    'આ કાર્યક્રમમાં જોડાશો?',
    'इस कार्यक्रम से जुड़ें?',
  ),
  'join-body': (
    'Membership is free. You can leave anytime.',
    'સભ્યપદ મફત છે. તમે ગમે ત્યારે છોડી શકો છો.',
    'सदस्यता मुफ़्त है। आप कभी भी छोड़ सकते हैं।',
  ),
  'leave-title': (
    'Leave this programme?',
    'આ કાર્યક્રમ છોડશો?',
    'यह कार्यक्रम छोड़ें?',
  ),
  'leave-body': (
    'You can join again later if it is available.',
    'ઉપલબ્ધ હોય તો તમે ફરી જોડાઈ શકો છો.',
    'उपलब्ध होने पर आप फिर जुड़ सकते हैं।',
  ),
  'no-programs': (
    'There are no programmes available.',
    'હાલ કોઈ કાર્યક્રમ ઉપલબ્ધ નથી.',
    'अभी कोई कार्यक्रम उपलब्ध नहीं है।',
  ),
  'feedback': ('Feedback', 'પ્રતિસાદ', 'प्रतिक्रिया'),
  'complaint': ('Complaint', 'ફરિયાદ', 'शिकायत'),
  'send': ('Send', 'મોકલો', 'भेजें'),
  'pending': (
    'Waiting for the bakery',
    'બેકરીના જવાબની રાહ છે',
    'बेकरी के जवाब का इंतज़ार है',
  ),
  'no-feedback': (
    'You have not sent feedback yet.',
    'તમે હજુ પ્રતિસાદ મોકલ્યો નથી.',
    'आपने अभी प्रतिक्रिया नहीं भेजी है।',
  ),
  'rating': ('Rating', 'રેટિંગ', 'रेटिंग'),
  'order': ('Order (optional)', 'ઓર્ડર (વૈકલ્પિક)', 'ऑर्डर (वैकल्पिक)'),
  'no-order': ('General feedback', 'સામાન્ય પ્રતિસાદ', 'सामान्य प्रतिक्रिया'),
  'message': ('Message', 'સંદેશ', 'संदेश'),
  'message-length': (
    'Enter at least eight characters.',
    'ઓછામાં ઓછા આઠ અક્ષરો દાખલ કરો.',
    'कम-से-कम आठ अक्षर दर्ज करें।',
  ),
  'resolve': (
    'Respond and resolve',
    'જવાબ આપો અને ઉકેલો',
    'जवाब दें और हल करें',
  ),
  'response': (
    'Response for the customer',
    'ગ્રાહક માટે જવાબ',
    'ग्राहक के लिए जवाब',
  ),
  'campaigns': ('Festival campaigns', 'તહેવારના અભિયાન', 'त्योहार के अभियान'),
  'name': ('Programme name', 'કાર્યક્રમનું નામ', 'कार्यक्रम का नाम'),
  'benefits': ('Membership benefits', 'સભ્યપદના લાભો', 'सदस्यता के लाभ'),
  'english-name': ('English title', 'અંગ્રેજી શીર્ષક', 'अंग्रेज़ी शीर्षक'),
  'gujarati-name': ('Gujarati title', 'ગુજરાતી શીર્ષક', 'गुजराती शीर्षक'),
  'hindi-name': ('Hindi title', 'હિન્દી શીર્ષક', 'हिंदी शीर्षक'),
  'start': ('First day', 'પ્રથમ દિવસ', 'पहला दिन'),
  'end': (
    'End date (start of day)',
    'અંતિમ તારીખ (દિવસની શરૂઆત)',
    'समाप्ति तिथि (दिन की शुरुआत)',
  ),
  'period': (
    'Choose a coupon and a later end date.',
    'કૂપન અને પછીની અંતિમ તારીખ પસંદ કરો.',
    'कूपन और बाद की समाप्ति तिथि चुनें।',
  ),
  'active': ('Active', 'સક્રિય', 'सक्रिय'),
  'paused': ('Paused', 'થોભાવેલ', 'रोका गया'),
  'empty': ('Nothing here yet.', 'હજુ અહીં કંઈ નથી.', 'अभी यहाँ कुछ नहीं है।'),
  'required': (
    'Enter at least two characters.',
    'ઓછામાં ઓછા બે અક્ષરો દાખલ કરો.',
    'कम-से-कम दो अक्षर दर्ज करें।',
  ),
};
