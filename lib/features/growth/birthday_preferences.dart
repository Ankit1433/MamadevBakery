import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';
import '../customer/localization.dart';
import 'growth_data.dart';

typedef _Birthday = ({int month, int day});

final _birthdayProvider = FutureProvider.autoDispose<_Birthday?>((ref) async {
  final client = ref.watch(connectedClientProvider);
  final user = ref.watch(userProvider).valueOrNull;
  if (client == null || user == null) return null;
  final data = growthObject(await client.rpc('growth_birthday_preferences'));
  if (data['enabled'] != true) return null;
  return (month: growthInt(data, 'month'), day: growthInt(data, 'day'));
});

class GrowthBirthdayPreferences extends ConsumerStatefulWidget {
  const GrowthBirthdayPreferences({super.key});

  @override
  ConsumerState<GrowthBirthdayPreferences> createState() =>
      _GrowthBirthdayPreferencesState();
}

class _GrowthBirthdayPreferencesState
    extends ConsumerState<GrowthBirthdayPreferences> {
  bool _saving = false;

  Future<void> _choose(_Birthday? birthday) async {
    final selected = await showDialog<_Birthday>(
      context: context,
      builder: (context) => _BirthdayDialog(birthday: birthday),
    );
    if (selected != null && mounted) await _save(selected);
  }

  Future<void> _save(_Birthday? birthday) async {
    final client = ref.read(connectedClientProvider);
    if (client == null || _saving) return;
    setState(() => _saving = true);
    try {
      await client.rpc(
        'save_growth_birthday_preferences',
        params: {
          'p_enabled': birthday != null,
          'p_month': birthday?.month,
          'p_day': birthday?.day,
        },
      );
      if (mounted) ref.invalidate(_birthdayProvider);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              _birthdayCopy(context, 'Could not save reminder settings.'),
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (ref.watch(connectedClientProvider) == null) {
      return const SizedBox.shrink();
    }
    final available =
        ref.watch(growthFlagsProvider).valueOrNull?.birthdayReminders == true;
    final state = ref.watch(_birthdayProvider);
    final birthday = state.valueOrNull;
    if (!available && birthday == null) return const SizedBox.shrink();

    final local = MaterialLocalizations.of(context);
    return Card.outlined(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ListTile(
            leading: const Icon(Icons.cake_outlined),
            title: Text(_birthdayCopy(context, 'Birthday reminders')),
            subtitle: Text(
              birthday == null
                  ? _birthdayCopy(
                      context,
                      'Get a reminder in the week before a birthday. We save only the month and day.',
                    )
                  : '${local.formatDecimal(birthday.day)}/${local.formatDecimal(birthday.month)}',
            ),
          ),
          if (state.isLoading) const LinearProgressIndicator(),
          if (state.hasError)
            TextButton(
              onPressed: () => ref.invalidate(_birthdayProvider),
              child: Text(cx(context, 'Try again')),
            ),
          if (state.hasValue)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: Wrap(
                spacing: 8,
                children: [
                  if (available)
                    TextButton(
                      onPressed: _saving ? null : () => _choose(birthday),
                      child: Text(
                        _birthdayCopy(
                          context,
                          birthday == null
                              ? 'Set a birthday reminder'
                              : 'Change birthday',
                        ),
                      ),
                    ),
                  if (birthday != null)
                    TextButton(
                      onPressed: _saving ? null : () => _save(null),
                      child: Text(
                        _birthdayCopy(context, 'Turn off and remove date'),
                      ),
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _BirthdayDialog extends StatefulWidget {
  const _BirthdayDialog({this.birthday});

  final _Birthday? birthday;

  @override
  State<_BirthdayDialog> createState() => _BirthdayDialogState();
}

class _BirthdayDialogState extends State<_BirthdayDialog> {
  late int? _month = widget.birthday?.month;
  late int? _day = widget.birthday?.day;

  int get _daysInMonth =>
      _month == null ? 0 : DateTime(2000, _month! + 1, 0).day;

  @override
  Widget build(BuildContext context) {
    final local = MaterialLocalizations.of(context);
    return AlertDialog(
      title: Text(_birthdayCopy(context, 'Set a birthday reminder')),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DropdownButtonFormField<int>(
              initialValue: _month,
              isExpanded: true,
              decoration: InputDecoration(
                labelText: _birthdayCopy(context, 'Month (1–12)'),
              ),
              items: [
                for (var month = 1; month <= 12; month++)
                  DropdownMenuItem(
                    value: month,
                    child: Text(local.formatDecimal(month)),
                  ),
              ],
              onChanged: (value) => setState(() {
                _month = value;
                if ((_day ?? 0) > _daysInMonth) _day = null;
              }),
            ),
            const SizedBox(height: 12),
            DropdownButtonFormField<int>(
              key: ValueKey(_month),
              initialValue: _day,
              isExpanded: true,
              decoration: InputDecoration(
                labelText: _birthdayCopy(context, 'Day of month'),
              ),
              items: [
                for (var day = 1; day <= _daysInMonth; day++)
                  DropdownMenuItem(
                    value: day,
                    child: Text(local.formatDecimal(day)),
                  ),
              ],
              onChanged: _month == null
                  ? null
                  : (value) => setState(() => _day = value),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(cx(context, 'Cancel')),
        ),
        FilledButton(
          onPressed: _month == null || _day == null
              ? null
              : () => Navigator.pop(context, (month: _month!, day: _day!)),
          child: Text(_birthdayCopy(context, 'Save and remind me')),
        ),
      ],
    );
  }
}

String _birthdayCopy(BuildContext context, String english) {
  final translated = _translations[english];
  return translated == null
      ? english
      : customerLocalized(
          context,
          english: english,
          gujarati: translated.$1,
          hindi: translated.$2,
        );
}

const _translations = {
  'Birthday reminders': ('જન્મદિવસની યાદ અપાવો', 'जन्मदिन की याद दिलाएँ'),
  'Get a reminder in the week before a birthday. We save only the month and day.': (
    'જન્મદિવસ પહેલાંના અઠવાડિયામાં યાદ અપાશે. અમે ફક્ત મહિનો અને તારીખ સાચવીએ છીએ.',
    'जन्मदिन से पहले के हफ़्ते में याद दिलाएँगे। हम सिर्फ़ महीना और तारीख़ सहेजते हैं।',
  ),
  'Could not save reminder settings.': (
    'યાદ અપાવવાની સેટિંગ્સ સાચવી શકાઈ નહીં.',
    'याद दिलाने की सेटिंग सहेजी नहीं जा सकी।',
  ),
  'Set a birthday reminder': (
    'જન્મદિવસની યાદ ગોઠવો',
    'जन्मदिन की याद सेट करें',
  ),
  'Change birthday': ('જન્મદિવસ બદલો', 'जन्मदिन बदलें'),
  'Turn off and remove date': (
    'બંધ કરો અને તારીખ દૂર કરો',
    'बंद करें और तारीख़ हटाएँ',
  ),
  'Month (1–12)': ('મહિનો (1–12)', 'महीना (1–12)'),
  'Day of month': ('મહિનાની તારીખ', 'महीने की तारीख़'),
  'Save and remind me': (
    'સાચવો અને મને યાદ અપાવો',
    'सहेजें और मुझे याद दिलाएँ',
  ),
};
