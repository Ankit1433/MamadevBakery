import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/providers.dart';
import '../customer/widgets.dart';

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
          title: Text('Announce $code?'),
          content: const Text(
            'Queue a coupon alert for customers who opted in and enabled push '
            'on a device. The shop can queue one announcement every 24 hours.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Queue announcement'),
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
            ? 'No new deliveries were queued.'
            : 'Queued for $devices subscribed devices.';
      });
      ref.invalidate(_announcementProvider);
    } on PostgrestException catch (error) {
      if (mounted) {
        setState(() {
          _status = switch (error.code) {
            '22023' || '55000' => error.message,
            _ => 'Could not queue the announcement. Try again.',
          };
        });
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _status = 'Could not queue the announcement. Try again.',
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
        child: const Text('Retry loading offer announcements'),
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
                'Offer announcements',
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 8),
              if (!enabled)
                const Text(
                  'Announcing offers requires notifications, marketing and coupons to be enabled.',
                )
              else if (codes.isEmpty)
                const Text('There are no active coupons available to announce.')
              else ...[
                DropdownButton<String>(
                  isExpanded: true,
                  value: selected,
                  hint: const Text('Choose an active coupon'),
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
                  child: const Text('Announce offer'),
                ),
              ],
              if (_status case final status?)
                Semantics(liveRegion: true, child: Text(status)),
              for (final entry in recent)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(entry['coupon_code'].toString()),
                  subtitle: Text(
                    "${entry['sent']} sent, ${entry['pending']} pending, "
                    "${entry['discarded']} stopped",
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}
