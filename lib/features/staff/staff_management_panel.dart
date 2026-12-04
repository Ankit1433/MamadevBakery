import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/providers.dart';
import '../customer/localization.dart';

const _roles = ['owner', 'administrator', 'cashier', 'inventory'];
const _kinds = [
  'refund',
  'stock',
  'credit_limit',
  'discount',
  'discount_percent',
];
const _units = {
  'refund': 'paise',
  'stock': 'units',
  'credit_limit': 'paise',
  'discount': 'paise',
  'discount_percent': 'percent',
};

const _labels = <String, (String, String)>{
  'Staff accounts': ('સ્ટાફ ખાતાં', 'स्टाफ खाते'),
  'Staff activity': ('સ્ટાફ પ્રવૃત્તિ', 'स्टाफ गतिविधि'),
  'Add staff access': ('સ્ટાફને પ્રવેશ આપો', 'स्टाफ को पहुँच दें'),
  'Staff account': ('સ્ટાફ ખાતું', 'स्टाफ का खाता'),
  'Existing account email': ('હાલના ખાતાનું ઇમેઇલ', 'मौजूदा खाते का ईमेल'),
  'Role': ('ભૂમિકા', 'भूमिका'),
  'Active': ('સક્રિય', 'सक्रिय'),
  'Inactive': ('નિષ્ક્રિય', 'निष्क्रिय'),
  'Save': ('સાચવો', 'सहेजें'),
  'Cancel': ('રદ કરો', 'रद्द करें'),
  'Refresh': ('ફરી લોડ કરો', 'फिर लोड करें'),
  'Try again': ('ફરી પ્રયાસ કરો', 'दोबारा कोशिश करें'),
  'Owner': ('માલિક', 'मालिक'),
  'Administrator': ('વ્યવસ્થાપક', 'प्रशासक'),
  'Cashier': ('કૅશિયર', 'कैशियर'),
  'Inventory operator': ('સ્ટોક સંચાલક', 'स्टॉक संचालक'),
  'Approvals': ('મંજૂરીઓ', 'स्वीकृतियाँ'),
  'Approval thresholds': ('મંજૂરી મર્યાદાઓ', 'स्वीकृति सीमाएँ'),
  'Set a threshold': ('મર્યાદા સેટ કરો', 'सीमा तय करें'),
  'Blank disables this threshold.': (
    'ખાલી રાખવાથી આ મર્યાદા બંધ થશે.',
    'खाली छोड़ने से यह सीमा बंद होगी।',
  ),
  'Whole amount': ('પૂર્ણ રકમ', 'पूर्ण राशि'),
  'Off': ('બંધ', 'बंद'),
  'paise': ('પૈસા', 'पैसे'),
  'units': ('એકમ', 'इकाई'),
  'percent': ('ટકા', 'प्रतिशत'),
  'Refund': ('રિફંડ', 'धनवापसी'),
  'Stock adjustment': ('સ્ટોક સુધારો', 'स्टॉक समायोजन'),
  'Credit limit change': ('ઉધાર મર્યાદા બદલવી', 'उधार सीमा में बदलाव'),
  'Coupon discount': ('કૂપન છૂટ', 'कूपन छूट'),
  'Membership discount percent': (
    'સભ્યપદ છૂટની ટકાવારી',
    'सदस्यता छूट प्रतिशत',
  ),
  'Approve': ('મંજૂર કરો', 'स्वीकृत करें'),
  'Reject': ('નામંજૂર કરો', 'अस्वीकार करें'),
  'pending': ('બાકી', 'लंबित'),
  'approved': ('મંજૂર', 'स्वीकृत'),
  'rejected': ('નામંજૂર', 'अस्वीकृत'),
  'expired': ('સમય પૂરો થયો', 'समय समाप्त'),
  'used': ('વપરાઈ', 'उपयोग हो चुका'),
  'This operation needs owner approval.': (
    'આ કામ માટે માલિકની મંજૂરી જોઈએ.',
    'इस काम के लिए मालिक की स्वीकृति चाहिए।',
  ),
  'Request approval': ('મંજૂરી માગો', 'स्वीकृति माँगें'),
  'Why is this needed?': ('આ શા માટે જરૂરી છે?', 'इसकी ज़रूरत क्यों है?'),
  'Approval requested. Retry the same operation once it is approved.': (
    'મંજૂરી માગી છે. મંજૂરી મળ્યા પછી એ જ કામ ફરી કરો.',
    'स्वीकृति माँगी गई है। स्वीकृति मिलने पर वही काम फिर करें।',
  ),
  'No approvals yet.': ('હજી કોઈ મંજૂરી નથી.', 'अभी कोई स्वीकृति नहीं है।'),
  'No staff activity yet.': (
    'હજી કોઈ સ્ટાફ પ્રવૃત્તિ નથી.',
    'अभी कोई स्टाफ गतिविधि नहीं है।',
  ),
  'Staff account saved.': ('સ્ટાફ ખાતું સાચવ્યું.', 'स्टाफ खाता सहेजा गया।'),
  'Could not complete this staff action.': (
    'સ્ટાફનું કામ પૂરું થયું નહીં.',
    'स्टाफ का काम पूरा नहीं हुआ।',
  ),
};

String _copy(BuildContext context, String english) {
  final translated = _labels[english];
  if (translated == null) return english;
  return customerLocalized(
    context,
    english: english,
    gujarati: translated.$1,
    hindi: translated.$2,
  );
}

String _role(String role) => switch (role) {
  'owner' => 'Owner',
  'administrator' => 'Administrator',
  'cashier' => 'Cashier',
  _ => 'Inventory operator',
};

String _kind(String kind) => switch (kind) {
  'refund' => 'Refund',
  'stock' => 'Stock adjustment',
  'credit_limit' => 'Credit limit change',
  'discount' => 'Coupon discount',
  _ => 'Membership discount percent',
};

Map<String, dynamic> _map(Object? object) =>
    object is Map ? Map<String, dynamic>.from(object) : {};
List<Map<String, dynamic>> _records(Object? value) =>
    value is List ? value.whereType<Map>().map(_map).toList() : [];

final _staffPanel = FutureProvider.autoDispose((ref) async {
  final client = ref.watch(connectedClientProvider);
  if (client == null || ref.watch(userProvider).valueOrNull == null) {
    return (
      accounts: <Map<String, dynamic>>[],
      activity: <Map<String, dynamic>>[],
    );
  }
  final accounts = _records(await client.rpc('list_staff_accounts'));
  final activity = _records(await client.rpc('list_staff_activity'));
  return (accounts: accounts, activity: activity);
});

final _approvalsPanel = FutureProvider.autoDispose((ref) async {
  final client = ref.watch(connectedClientProvider);
  if (client == null || ref.watch(userProvider).valueOrNull == null) {
    return <String, dynamic>{};
  }
  return _map(await client.rpc('get_staff_approvals'));
});

void _feedback(BuildContext context, String message) {
  ScaffoldMessenger.maybeOf(
    context,
  )?.showSnackBar(SnackBar(content: Text(_copy(context, message))));
}

class StaffManagementPanel extends ConsumerStatefulWidget {
  const StaffManagementPanel({super.key});

  @override
  ConsumerState<StaffManagementPanel> createState() => _StaffManagementState();
}

class _StaffManagementState extends ConsumerState<StaffManagementPanel> {
  bool _saving = false;

  Future<void> _edit(Map<String, dynamic>? account) async {
    final client = ref.read(connectedClientProvider);
    if (_saving || client == null) return;
    final entry = await showDialog<({String email, String role, bool active})>(
      context: context,
      builder: (_) => _AccountEditor(account),
    );
    if (entry == null || !mounted) return;
    setState(() => _saving = true);
    try {
      await client.rpc(
        'set_staff_account',
        params: {
          'p_email': entry.email,
          'p_role': entry.role,
          'p_active': entry.active,
        },
      );
      if (mounted) {
        ref.invalidate(_staffPanel);
        _feedback(context, 'Staff account saved.');
      }
    } catch (_) {
      if (mounted) _feedback(context, 'Could not complete this staff action.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final staff = ref.watch(userProvider).valueOrNull;
    return ref
        .watch(_staffPanel)
        .when(
          loading: () => const LinearProgressIndicator(),
          error: (_, _) => TextButton(
            onPressed: () => ref.invalidate(_staffPanel),
            child: Text(_copy(context, 'Try again')),
          ),
          data: (panel) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                _copy(context, 'Staff accounts'),
                style: Theme.of(context).textTheme.titleLarge,
              ),
              Align(
                alignment: Alignment.centerLeft,
                child: FilledButton(
                  onPressed: _saving ? null : () => _edit(null),
                  child: Text(_copy(context, 'Add staff access')),
                ),
              ),
              for (final account in panel.accounts)
                ListTile(
                  title: Text(account['email']?.toString() ?? ''),
                  subtitle: Text(
                    [
                      _copy(context, _role(account['role'] as String? ?? '')),
                      _copy(
                        context,
                        account['active'] == true ? 'Active' : 'Inactive',
                      ),
                    ].join(' · '),
                  ),
                  onTap: _saving || staff?.id == account['id']
                      ? null
                      : () => _edit(account),
                ),
              ExpansionTile(
                key: const PageStorageKey('staff-activity'),
                title: Text(_copy(context, 'Staff activity')),
                children: [
                  if (panel.activity.isEmpty)
                    ListTile(
                      title: Text(_copy(context, 'No staff activity yet.')),
                    ),
                  for (final row in panel.activity)
                    ListTile(
                      dense: true,
                      title: Text(
                        row['action']?.toString().replaceAll(
                              RegExp(r'[_.]'),
                              ' ',
                            ) ??
                            '',
                      ),
                      subtitle: Text(
                        [
                          row['actor_name']?.toString() ?? '',
                          _localDate(context, row['created_at']),
                        ].where((part) => part.isNotEmpty).join(' · '),
                      ),
                    ),
                ],
              ),
            ],
          ),
        );
  }
}

String _localDate(BuildContext context, Object? iso) {
  final date = DateTime.tryParse(iso?.toString() ?? '')?.toLocal();
  return date == null
      ? ''
      : MaterialLocalizations.of(context).formatShortDate(date);
}

class _AccountEditor extends StatefulWidget {
  const _AccountEditor(this.account);
  final Map<String, dynamic>? account;

  @override
  State<_AccountEditor> createState() => _AccountEditorState();
}

class _AccountEditorState extends State<_AccountEditor> {
  late String _email = widget.account?['email'] as String? ?? '';
  late String _roleCode = widget.account?['role'] as String? ?? 'cashier';
  late bool _active = widget.account?['active'] != false;

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(_copy(context, 'Staff account')),
    scrollable: true,
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        TextFormField(
          initialValue: _email,
          enabled: widget.account == null,
          decoration: InputDecoration(
            labelText: _copy(context, 'Existing account email'),
          ),
          keyboardType: TextInputType.emailAddress,
          onChanged: (value) => setState(() => _email = value.trim()),
        ),
        DropdownButtonFormField<String>(
          initialValue: _roleCode,
          isExpanded: true,
          decoration: InputDecoration(labelText: _copy(context, 'Role')),
          items: [
            for (final role in _roles)
              DropdownMenuItem(
                value: role,
                child: Text(_copy(context, _role(role))),
              ),
          ],
          onChanged: (value) => setState(() => _roleCode = value ?? _roleCode),
        ),
        SwitchListTile(
          title: Text(_copy(context, 'Active')),
          contentPadding: EdgeInsets.zero,
          value: _active,
          onChanged: (value) => setState(() => _active = value),
        ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(_copy(context, 'Cancel')),
      ),
      FilledButton(
        onPressed: _email.isEmpty
            ? null
            : () => Navigator.pop(context, (
                email: _email,
                role: _roleCode,
                active: _active,
              )),
        child: Text(_copy(context, 'Save')),
      ),
    ],
  );
}

class StaffApprovalsPanel extends ConsumerStatefulWidget {
  const StaffApprovalsPanel({super.key});

  @override
  ConsumerState<StaffApprovalsPanel> createState() => _StaffApprovalsState();
}

class _StaffApprovalsState extends ConsumerState<StaffApprovalsPanel> {
  bool _busy = false;

  Future<void> _submit(String rpc, Map<String, Object?> params) async {
    final client = ref.read(connectedClientProvider);
    if (_busy || client == null) return;
    setState(() => _busy = true);
    try {
      await client.rpc(rpc, params: params);
      if (mounted) ref.invalidate(_approvalsPanel);
    } catch (_) {
      if (mounted) _feedback(context, 'Could not complete this staff action.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _edit(String kind, Object? current) async {
    final result = await showDialog<String>(
      context: context,
      builder: (_) => _FieldDialog(
        title: 'Set a threshold',
        label: 'Whole amount',
        helper: 'Blank disables this threshold.',
        initial: current?.toString() ?? '',
        numeric: true,
        action: 'Save',
      ),
    );
    if (!mounted || result == null) return;
    await _submit('save_staff_approval_threshold', {
      'p_kind': kind,
      'p_threshold': int.tryParse(result),
    });
  }

  @override
  Widget build(BuildContext context) => ref
      .watch(_approvalsPanel)
      .when(
        loading: () => const LinearProgressIndicator(),
        error: (_, _) => TextButton(
          onPressed: () => ref.invalidate(_approvalsPanel),
          child: Text(_copy(context, 'Try again')),
        ),
        data: (data) {
          final owner = data['can_review'] == true;
          final thresholds = _map(data['thresholds']);
          final requests = _records(data['requests']);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      _copy(context, 'Approvals'),
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  IconButton(
                    tooltip: _copy(context, 'Refresh'),
                    onPressed: _busy
                        ? null
                        : () => ref.invalidate(_approvalsPanel),
                    icon: const Icon(Icons.refresh),
                  ),
                ],
              ),
              if (owner)
                ExpansionTile(
                  key: const PageStorageKey('staff-approval-thresholds'),
                  title: Text(_copy(context, 'Approval thresholds')),
                  children: [
                    for (final kind in _kinds)
                      ListTile(
                        title: Text(_copy(context, _kind(kind))),
                        subtitle: Text(
                          thresholds[kind] == null
                              ? _copy(context, 'Off')
                              : '${thresholds[kind]} ${_copy(context, _units[kind]!)}',
                        ),
                        onTap: _busy
                            ? null
                            : () => _edit(kind, thresholds[kind]),
                      ),
                  ],
                ),
              if (requests.isEmpty) Text(_copy(context, 'No approvals yet.')),
              for (final request in requests)
                ExpansionTile(
                  key: PageStorageKey(request['id']),
                  title: Text(
                    _copy(context, _kind(request['kind'] as String? ?? '')),
                  ),
                  subtitle: Text(
                    [
                      _copy(context, request['status'] as String? ?? ''),
                      request['requester_name']?.toString() ?? '',
                      _localDate(context, request['requested_at']),
                    ].where((part) => part.isNotEmpty).join(' · '),
                  ),
                  childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  expandedCrossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Align(
                      alignment: AlignmentDirectional.centerStart,
                      child: Text(request['reason']?.toString() ?? ''),
                    ),
                    SelectableText(
                      const JsonEncoder.withIndent(
                        '  ',
                      ).convert(request['payload']),
                    ),
                    if (owner &&
                        request['status'] == 'pending' &&
                        request['is_mine'] != true)
                      Wrap(
                        spacing: 8,
                        children: [
                          TextButton(
                            onPressed: _busy
                                ? null
                                : () => _resolve(request, false),
                            child: Text(_copy(context, 'Reject')),
                          ),
                          FilledButton(
                            onPressed: _busy
                                ? null
                                : () => _resolve(request, true),
                            child: Text(_copy(context, 'Approve')),
                          ),
                        ],
                      ),
                  ],
                ),
            ],
          );
        },
      );

  Future<void> _resolve(Map<String, dynamic> request, bool decision) => _submit(
    'resolve_staff_approval',
    {'p_id': request['id'], 'p_approve': decision},
  );
}

// Only the authenticated server's structured approval response may prompt a
// request. A handled result still means the original transaction did not run.
Future<bool> offerStaffApprovalRequest(
  BuildContext context,
  SupabaseClient? client,
  Object error,
) async {
  if (error is! PostgrestException || error.code != 'PT428' || client == null) {
    return false;
  }
  final detail = error.details;
  Map<String, dynamic> data;
  try {
    data = _map(detail is String ? jsonDecode(detail) : detail);
  } on FormatException {
    return false;
  }
  final kind = data['kind'];
  final payload = _map(data['payload']);
  final value = data['value'];
  if (kind is! String ||
      !_kinds.contains(kind) ||
      payload.isEmpty ||
      value is! num) {
    return false;
  }
  if (!context.mounted) return true;
  final reason = await showDialog<String>(
    context: context,
    builder: (_) => _FieldDialog(
      title: 'This operation needs owner approval.',
      label: 'Why is this needed?',
      details:
          '${_copy(context, _kind(kind))} · $value ${_copy(context, _units[kind]!)}',
      action: 'Request approval',
    ),
  );
  if (reason == null || !context.mounted) return true;
  try {
    await client.rpc(
      'request_staff_approval',
      params: {'p_kind': kind, 'p_payload': payload, 'p_reason': reason},
    );
    if (context.mounted) {
      ProviderScope.containerOf(
        context,
        listen: false,
      ).invalidate(_approvalsPanel);
      _feedback(
        context,
        'Approval requested. Retry the same operation once it is approved.',
      );
    }
  } catch (_) {
    if (context.mounted) {
      _feedback(context, 'Could not complete this staff action.');
    }
  }
  return true;
}

class _FieldDialog extends StatefulWidget {
  const _FieldDialog({
    required this.title,
    required this.label,
    required this.action,
    this.initial = '',
    this.helper,
    this.details,
    this.numeric = false,
  });

  final String title, label, action, initial;
  final String? helper, details;
  final bool numeric;

  @override
  State<_FieldDialog> createState() => _FieldDialogState();
}

class _FieldDialogState extends State<_FieldDialog> {
  late String _value = widget.initial;

  @override
  Widget build(BuildContext context) {
    final valid = widget.numeric
        ? _value.isEmpty || (int.tryParse(_value) ?? -1) >= 0
        : _value.isNotEmpty;
    return AlertDialog(
      scrollable: true,
      title: Text(_copy(context, widget.title)),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.details != null) Text(widget.details!),
          TextFormField(
            initialValue: _value,
            maxLength: widget.numeric ? 10 : 200,
            decoration: InputDecoration(
              labelText: _copy(context, widget.label),
              helperText: widget.helper == null
                  ? null
                  : _copy(context, widget.helper!),
              helperMaxLines: 2,
            ),
            keyboardType: widget.numeric
                ? TextInputType.number
                : TextInputType.text,
            onChanged: (value) => setState(() => _value = value.trim()),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(_copy(context, 'Cancel')),
        ),
        FilledButton(
          onPressed: valid ? () => Navigator.pop(context, _value) : null,
          child: Text(_copy(context, widget.action)),
        ),
      ],
    );
  }
}
