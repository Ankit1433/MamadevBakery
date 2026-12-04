part of 'analytics_panel.dart';

typedef _ReminderTarget = ({String party, String id});

_ReminderTarget _target(_Row row) =>
    (party: row['party'] as String, id: row['target_id'] as String);

Map<String, Object?> _targetParams(_ReminderTarget target) => {
  'p_party': target.party,
  'p_target': target.id,
};

final _paymentRemindersProvider = FutureProvider.autoDispose<List<_Row>?>((
  ref,
) async {
  final client = ref.watch(connectedClientProvider);
  if (client == null) return null;
  try {
    return _rows(await client.rpc('list_shop_payment_reminders'));
  } on PostgrestException catch (error) {
    if (_missingRpc(error)) return null;
    rethrow;
  }
});

final _paymentHistoryProvider = FutureProvider.autoDispose
    .family<_Row, _ReminderTarget>((ref, target) async {
      final client = ref.watch(connectedClientProvider);
      if (client == null) return {};
      return _row(
        await client.rpc(
          'get_shop_payment_reminder_history',
          params: _targetParams(target),
        ),
      );
    });

class ShopPaymentRemindersPanel extends ConsumerStatefulWidget {
  const ShopPaymentRemindersPanel({this.languageCode, super.key});

  final String? languageCode;

  @override
  ConsumerState<ShopPaymentRemindersPanel> createState() =>
      _ShopPaymentRemindersPanelState();
}

class _ShopPaymentRemindersPanelState
    extends ConsumerState<ShopPaymentRemindersPanel> {
  _ReminderTarget? _selected;
  final _pending = <_ReminderTarget, String>{};
  bool _busy = false;

  String get _language =>
      widget.languageCode ?? Localizations.localeOf(context).languageCode;
  String _copy(String text) => _translateAnalytics(_language, text);

  void _feedback(String message) {
    if (mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(_copy(message))));
    }
  }

  Future<void> _configure(_Row row, _ReminderTarget target) async {
    if (_busy) return;
    final client = ref.read(connectedClientProvider);
    if (client == null) return;
    final settings = await showDialog<_ReminderSettings>(
      context: context,
      builder: (_) =>
          _ReminderSetup(row: row, defaultLanguage: _language, copy: _copy),
    );
    if (!mounted || settings == null) return;
    setState(() => _busy = true);
    try {
      await client.rpc(
        'configure_shop_payment_reminder',
        params: {
          ..._targetParams(target),
          'p_due_on': _day(settings.dueOn),
          'p_repeat_days': settings.repeatDays,
          'p_locale': settings.locale,
          'p_manual_opt_in': settings.manualOptIn,
        },
      );
      if (!mounted) return;
      _pending.remove(target);
      ref.invalidate(_paymentRemindersProvider);
      _feedback('Reminder settings saved.');
    } catch (_) {
      _feedback(
        'Could not update the reminder. Refresh and check the balance and schedule.',
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _prepare(_ReminderTarget target) async {
    if (_busy) return;
    final client = ref.read(connectedClientProvider);
    if (client == null) return;
    setState(() => _busy = true);
    try {
      final draft = _row(
        await client.rpc(
          'prepare_shop_payment_reminder',
          params: {
            ..._targetParams(target),
            'p_request_id': _pending.putIfAbsent(target, newCounterDraftId),
          },
        ),
      );
      if (!mounted) return;
      _pending.remove(target);
      ref.invalidate(_paymentRemindersProvider);
      ref.invalidate(_paymentHistoryProvider(target));
      final message = _paymentReminderText(target.party, draft);
      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(_copy('Draft prepared')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SelectableText(message),
              const SizedBox(height: 12),
              Text(
                _copy(
                  'Choose the intended recipient in WhatsApp. The app does not send a message.',
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: message));
                _feedback('Message copied');
              },
              child: Text(_copy('Copy message')),
            ),
            TextButton(
              onPressed: () async {
                try {
                  if (await _openWhatsAppDraft(message)) return;
                } catch (_) {
                  // The owner can still copy the draft.
                }
                _feedback('Could not open WhatsApp. Copy the message instead.');
              },
              child: Text(_copy('Share via WhatsApp')),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: Text(_copy('Close')),
            ),
          ],
        ),
      );
    } catch (_) {
      if (mounted) ref.invalidate(_paymentRemindersProvider);
      _feedback(
        'Could not update the reminder. Refresh and check the balance and schedule.',
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ref
        .watch(_paymentRemindersProvider)
        .when(
          data: (rows) {
            if (rows == null) return const SizedBox.shrink();
            if (rows.isEmpty) {
              return Card(
                child: ListTile(
                  title: Text(_copy('Payment reminders')),
                  subtitle: Text(_copy('No balances to review.')),
                ),
              );
            }
            final row = rows.firstWhere(
              (row) => _target(row) == _selected,
              orElse: () => rows.first,
            );
            return _reminderPanel(rows, row);
          },
          loading: () => const SizedBox.shrink(),
          error: (_, _) => Card(
            child: ListTile(
              title: Text(_copy('Could not load payment reminders.')),
              trailing: IconButton(
                tooltip: _copy('Retry'),
                onPressed: () => ref.invalidate(_paymentRemindersProvider),
                icon: const Icon(Icons.refresh),
              ),
            ),
          ),
        );
  }

  Widget _reminderPanel(List<_Row> rows, _Row row) {
    final target = _target(row);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              _copy('Payment reminders'),
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 8),
            DropdownButton<_ReminderTarget>(
              isExpanded: true,
              value: target,
              hint: Text(_copy('Choose an account or invoice')),
              onChanged: _busy
                  ? null
                  : (value) => setState(() => _selected = value),
              items: [
                for (final entry in rows)
                  DropdownMenuItem(
                    value: _target(entry),
                    child: Text(
                      '${_copy(entry['party'] == 'customer' ? 'Customer' : 'Supplier')} · ${entry['label']}',
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
            ),
            Text(
              '${_copy('Outstanding balance')} · ${money(_integer(row['outstanding']))}',
            ),
            if (row['due_on'] != null)
              Text('${_copy('Due date')} · ${row['due_on']}'),
            if (_integer(row['overdue_days']) > 0)
              Text('${_copy('Days overdue')} · ${row['overdue_days']}'),
            if (row['manual_opt_in'] != true || row['due_on'] == null)
              Text(
                _copy(
                  'Reminder needs consent, an outstanding balance and a due date.',
                ),
              ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton(
                  onPressed: _busy ? null : () => _configure(row, target),
                  child: Text(_copy('Reminder setup')),
                ),
                FilledButton(
                  onPressed:
                      !_busy &&
                          (row['ready'] == true || _pending.containsKey(target))
                      ? () => _prepare(target)
                      : null,
                  child: Text(_copy('Prepare reminder')),
                ),
              ],
            ),
            _PaymentReminderHistory(
              key: ValueKey(target),
              target: target,
              copy: _copy,
            ),
          ],
        ),
      ),
    );
  }
}

class _PaymentReminderHistory extends StatelessWidget {
  const _PaymentReminderHistory({
    required this.target,
    required this.copy,
    super.key,
  });

  final _ReminderTarget target;
  final String Function(String) copy;

  @override
  Widget build(BuildContext context) => ExpansionTile(
    tilePadding: EdgeInsets.zero,
    expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
    title: Text(copy('Payment and draft history')),
    children: [
      Consumer(
        builder: (context, ref, _) => ref
            .watch(_paymentHistoryProvider(target))
            .when(
              data: (value) {
                final payments = _rows(value['payments']);
                final drafts = _rows(value['drafts']);
                if (payments.isEmpty && drafts.isEmpty) {
                  return Text(copy('No payments or drafts recorded.'));
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final entry in payments)
                      Text(
                        '${copy(target.party == 'customer' ? 'Repayment or balance adjustment' : (_integer(entry['amount']) < 0 ? 'Payment reversal' : 'Recorded payment'))} · '
                        '${entry['occurred_on']} · ${money(_integer(entry['amount']).abs())}',
                      ),
                    for (final draft in drafts)
                      Text(
                        '${copy('Draft prepared')} · ${_day(_suratTimestamp(draft['prepared_at']))} · '
                        '${money(_integer(draft['outstanding']))}',
                      ),
                  ],
                );
              },
              loading: () => const LinearProgressIndicator(),
              error: (_, _) => TextButton(
                onPressed: () =>
                    ref.invalidate(_paymentHistoryProvider(target)),
                child: Text(copy('Retry')),
              ),
            ),
      ),
    ],
  );
}

DateTime _suratTimestamp(Object? value) =>
    (DateTime.tryParse(value?.toString() ?? '') ?? DateTime.now()).toUtc().add(
      const Duration(hours: 5, minutes: 30),
    );

typedef _ReminderSettings = ({
  DateTime dueOn,
  int repeatDays,
  String locale,
  bool manualOptIn,
});

class _ReminderSetup extends StatefulWidget {
  const _ReminderSetup({
    required this.row,
    required this.defaultLanguage,
    required this.copy,
  });

  final _Row row;
  final String defaultLanguage;
  final String Function(String) copy;

  @override
  State<_ReminderSetup> createState() => _ReminderSetupState();
}

class _ReminderSetupState extends State<_ReminderSetup> {
  final _form = GlobalKey<FormState>();
  late DateTime? _date = DateTime.tryParse(
    widget.row['due_on']?.toString() ?? '',
  );
  late String _locale =
      widget.row['locale'] as String? ??
      (const {'en', 'hi', 'gu'}.contains(widget.defaultLanguage)
          ? widget.defaultLanguage
          : 'en');
  late bool _consent = widget.row['manual_opt_in'] == true;
  late final TextEditingController _days = TextEditingController(
    text: '${widget.row['repeat_days'] ?? 7}',
  );

  @override
  void dispose() {
    _days.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final today = _suratToday();
    final date = await showDatePicker(
      context: context,
      firstDate: DateTime(2000),
      lastDate: today.add(const Duration(days: 730)),
      initialDate: _date ?? today,
    );
    if (mounted && date != null) setState(() => _date = date);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.copy('Reminder setup')),
    content: Form(
      key: _form,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            OutlinedButton(
              onPressed: _pickDate,
              child: Text(
                _date == null
                    ? widget.copy('Choose a due date')
                    : '${widget.copy('Due date')} · ${_day(_date!)}',
              ),
            ),
            TextFormField(
              controller: _days,
              decoration: InputDecoration(
                labelText: widget.copy('Days between drafts (3–90)'),
              ),
              keyboardType: TextInputType.number,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(2),
              ],
              validator: (input) {
                final days = int.tryParse(input ?? '');
                return days != null && days >= 3 && days <= 90
                    ? null
                    : widget.copy('Enter a number between 3 and 90.');
              },
            ),
            DropdownButtonFormField<String>(
              initialValue: _locale,
              decoration: InputDecoration(
                labelText: widget.copy('Reminder language'),
              ),
              items: const [
                DropdownMenuItem(value: 'en', child: Text('English')),
                DropdownMenuItem(value: 'gu', child: Text('ગુજરાતી')),
                DropdownMenuItem(value: 'hi', child: Text('हिन्दी')),
              ],
              onChanged: (value) => setState(() => _locale = value ?? 'en'),
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              title: Text(widget.copy('Recipient agreed to payment reminders')),
              value: _consent,
              onChanged: (value) => setState(() => _consent = value == true),
            ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(widget.copy('Close')),
      ),
      FilledButton(
        onPressed: _date == null
            ? null
            : () {
                if (_form.currentState?.validate() != true) return;
                Navigator.pop(context, (
                  dueOn: _date!,
                  repeatDays: int.parse(_days.text),
                  locale: _locale,
                  manualOptIn: _consent,
                ));
              },
        child: Text(widget.copy('Save reminder settings')),
      ),
    ],
  );
}

String _paymentReminderText(String party, _Row draft) {
  final amount = money(_integer(draft['outstanding']));
  final date = draft['due_on'];
  if (party == 'supplier') {
    return switch (draft['locale']) {
      'gu' =>
        'નમસ્તે. અમારા હિસાબ મુજબ તમારા બિલની બાકી રકમ $amount છે અને ચુકવણીની તારીખ $date છે. હિસાબમાં ફેરફાર હોય તો કૃપા કરીને જણાવશો.',
      'hi' =>
        'नमस्ते। हमारे हिसाब में आपके बिल की बकाया राशि $amount है और भुगतान की देय तारीख $date है। हिसाब में कोई बदलाव हो तो कृपया बताएं।',
      _ =>
        'Hello. Our records show an outstanding balance of $amount on your invoice, due on $date. Please let us know if your records differ.',
    };
  }
  return switch (draft['locale']) {
    'gu' =>
      'નમસ્તે. અમારા હિસાબ મુજબ તમારી બાકી ઉધારી $amount છે અને ચુકવણીની તારીખ $date છે. હિસાબમાં ફેરફાર હોય તો કૃપા કરીને જણાવશો.',
    'hi' =>
      'नमस्ते। हमारे हिसाब में आपका बकाया उधार $amount है और भुगतान की देय तारीख $date है। हिसाब में कोई बदलाव हो तो कृपया बताएं।',
    _ =>
      'Hello. Our records show an Udhar balance of $amount, due on $date. Please let us know if your records differ.',
  };
}
