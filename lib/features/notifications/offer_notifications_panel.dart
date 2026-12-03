import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/providers.dart';
import '../customer/localization.dart';
import '../customer/widgets.dart';

const _announcementCopy = <String, (String, String)>{
  'Announce {code}?': ('{code}ની જાહેરાત કરવી છે?', '{code} की घोषणा करें?'),
  'Queue a coupon alert for customers who opted in and enabled push '
      'on a device. The shop can queue one announcement every 24 hours.': (
    'સંમતિ આપીને ઉપકરણ પર પુશ સૂચનાઓ ચાલુ કરનાર ગ્રાહકોને કૂપનની સૂચના મોકલો. '
        'દુકાન દર ૨૪ કલાકે એક જાહેરાત મોકલી શકે છે.',
    'सहमति देकर डिवाइस पर पुश सूचनाएँ चालू करने वाले ग्राहकों के लिए कूपन की सूचना कतार में लगाएँ। '
        'दुकान हर 24 घंटे में एक घोषणा कतार में लगा सकती है।',
  ),
  'Cancel': ('રદ કરો', 'रद्द करें'),
  'Queue announcement': ('જાહેરાત કતારમાં મૂકો', 'घोषणा कतार में लगाएँ'),
  'No new deliveries were queued.': (
    'કોઈ નવી સૂચના કતારમાં ઉમેરાઈ નથી.',
    'कोई नई सूचना कतार में नहीं जुड़ी।',
  ),
  'Queued for {count} subscribed devices.': (
    '{count} સબ્સ્ક્રાઇબ કરેલ ઉપકરણો માટે કતારમાં મૂકાઈ.',
    '{count} सदस्यता वाले डिवाइस के लिए कतार में लगी।',
  ),
  'Could not queue the announcement. Try again.': (
    'જાહેરાત કતારમાં મૂકી શકાઈ નહીં. ફરી પ્રયાસ કરો.',
    'घोषणा कतार में नहीं लगी। फिर से कोशिश करें।',
  ),
  'Retry loading offer announcements': (
    'ઑફરની જાહેરાતો ફરી લોડ કરો',
    'ऑफ़र की घोषणाएँ फिर लोड करें',
  ),
  'Offer announcements': ('ઑફરની જાહેરાતો', 'ऑफ़र की घोषणाएँ'),
  'Announcing offers requires notifications, marketing and coupons to be enabled.':
      (
        'ઑફરની જાહેરાત માટે સૂચનાઓ, માર્કેટિંગ અને કૂપન ચાલુ હોવા જોઈએ.',
        'ऑफ़र की घोषणा के लिए सूचनाएँ, मार्केटिंग और कूपन चालू होने चाहिए।',
      ),
  'There are no active coupons available to announce.': (
    'જાહેરાત માટે કોઈ સક્રિય કૂપન નથી.',
    'घोषणा के लिए कोई सक्रिय कूपन उपलब्ध नहीं है।',
  ),
  'Choose an active coupon': ('સક્રિય કૂપન પસંદ કરો', 'सक्रिय कूपन चुनें'),
  'Announce offer': ('ઑફરની જાહેરાત કરો', 'ऑफ़र की घोषणा करें'),
  '{sent} sent, {pending} pending, {stopped} stopped': (
    '{sent} મોકલ્યાં, {pending} બાકી, {stopped} અટકાવ્યાં',
    '{sent} भेजे गए, {pending} बाकी, {stopped} रोके गए',
  ),
};

String _offerCopy(
  BuildContext context,
  String label, [
  Map<String, Object?> fields = const {},
]) {
  final (gujarati, hindi) = _announcementCopy[label]!;
  var copy = customerLocalized(
    context,
    english: label,
    gujarati: gujarati,
    hindi: hindi,
  );
  for (final field in fields.entries) {
    copy = copy.replaceAll('{${field.key}}', '${field.value}');
  }
  return copy;
}

final _announcementProvider = FutureProvider.autoDispose<Map<String, dynamic>?>(
  (ref) async {
    final user = ref.watch(userProvider).valueOrNull;
    final client = ref.watch(connectedClientProvider);
    if (user?.isAdmin != true || client == null) return null;
    try {
      final data = await client.rpc('get_bakery_offer_announcements');
      return Map<String, dynamic>.from(data as Map);
    } on PostgrestException catch (error) {
      if (error.code == 'PGRST202') return null;
      rethrow;
    }
  },
);

class OfferNotificationsPanel extends ConsumerStatefulWidget {
  const OfferNotificationsPanel({super.key});

  @override
  ConsumerState<OfferNotificationsPanel> createState() =>
      _OfferNotificationsPanelState();
}

class _OfferNotificationsPanelState
    extends ConsumerState<OfferNotificationsPanel> {
  bool _sending = false;
  String? _code, _status;

  Future<void> _send(String code) async {
    final client = ref.read(connectedClientProvider);
    if (client == null || _sending) return;
    setState(() {
      _sending = true;
      _status = null;
    });
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(_offerCopy(context, 'Announce {code}?', {'code': code})),
          content: Text(
            _offerCopy(
              context,
              'Queue a coupon alert for customers who opted in and enabled push '
              'on a device. The shop can queue one announcement every 24 hours.',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(_offerCopy(context, 'Cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(_offerCopy(context, 'Queue announcement')),
            ),
          ],
        ),
      );
      if (!mounted || confirmed != true) return;
      final devices =
          await client.rpc(
                'enqueue_bakery_offer_announcement',
                params: {'p_coupon_code': code},
              )
              as int;
      if (!mounted) return;
      setState(() {
        _code = null;
        _status = devices == 0
            ? _offerCopy(context, 'No new deliveries were queued.')
            : _offerCopy(context, 'Queued for {count} subscribed devices.', {
                'count': devices,
              });
      });
      ref.invalidate(_announcementProvider);
    } on PostgrestException catch (error) {
      if (mounted) {
        setState(() {
          _status = switch (error.code) {
            '22023' || '55000' => error.message,
            _ => _offerCopy(
              context,
              'Could not queue the announcement. Try again.',
            ),
          };
        });
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _status = _offerCopy(
            context,
            'Could not queue the announcement. Try again.',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final data = ref.watch(_announcementProvider);
    return data.when(
      loading: () => const SizedBox.shrink(),
      error: (_, _) => TextButton(
        onPressed: () => ref.invalidate(_announcementProvider),
        child: Text(_offerCopy(context, 'Retry loading offer announcements')),
      ),
      data: (result) {
        if (result == null) return const SizedBox.shrink();
        final enabled = result['enabled'] == true;
        final codes =
            (result['codes'] as List?)?.whereType<String>().toList() ??
            const <String>[];
        final recent =
            (result['recent'] as List?)?.whereType<Map>() ?? const <Map>[];
        final selected = codes.contains(_code) ? _code : null;
        return BakeryPanel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _offerCopy(context, 'Offer announcements'),
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 8),
              if (!enabled)
                Text(
                  _offerCopy(
                    context,
                    'Announcing offers requires notifications, marketing and coupons to be enabled.',
                  ),
                )
              else if (codes.isEmpty)
                Text(
                  _offerCopy(
                    context,
                    'There are no active coupons available to announce.',
                  ),
                )
              else ...[
                DropdownButton<String>(
                  isExpanded: true,
                  value: selected,
                  hint: Text(_offerCopy(context, 'Choose an active coupon')),
                  items: [
                    for (final code in codes)
                      DropdownMenuItem(value: code, child: Text(code)),
                  ],
                  onChanged: _sending
                      ? null
                      : (code) => setState(() => _code = code),
                ),
                FilledButton.tonal(
                  onPressed: selected == null || _sending
                      ? null
                      : () => _send(selected),
                  child: Text(_offerCopy(context, 'Announce offer')),
                ),
              ],
              if (_status case final status?)
                Semantics(liveRegion: true, child: Text(status)),
              for (final entry in recent)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(entry['coupon_code'].toString()),
                  subtitle: Text(
                    _offerCopy(
                      context,
                      '{sent} sent, {pending} pending, {stopped} stopped',
                      {
                        'sent': entry['sent'],
                        'pending': entry['pending'],
                        'stopped': entry['discarded'],
                      },
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}
