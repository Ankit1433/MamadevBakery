import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/providers.dart';
import '../customer/cart_state.dart';
import '../customer/localization.dart';
import 'growth_data.dart';

final _cartReminderConsent = FutureProvider.autoDispose<bool>((ref) async {
  final client = ref.watch(connectedClientProvider);
  final user = ref.watch(userProvider).valueOrNull;
  if (client == null || user == null || user.isAdmin) return false;
  return await client.rpc('my_growth_cart_reminders') == true;
});

class GrowthCartReminderTracker extends ConsumerStatefulWidget {
  const GrowthCartReminderTracker({required this.child, super.key});
  final Widget child;

  @override
  ConsumerState<GrowthCartReminderTracker> createState() => _TrackerState();
}

class _TrackerState extends ConsumerState<GrowthCartReminderTracker> {
  Timer? _sendLater;

  @override
  void dispose() {
    _sendLater?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final flags = ref.watch(growthFlagsProvider).valueOrNull;
    final user = ref.watch(userProvider).valueOrNull;
    if (user == null ||
        user.isAdmin ||
        flags?['growth_cart_reminders'] != true ||
        ref.watch(_cartReminderConsent).valueOrNull != true) {
      _sendLater?.cancel();
      return widget.child;
    }
    ref.listen(cartProvider, (_, cart) {
      _sendLater?.cancel();
      _sendLater = Timer(const Duration(milliseconds: 400), () async {
        if (!mounted ||
            ref.read(userProvider).valueOrNull?.id != user.id ||
            ref.read(_cartReminderConsent).valueOrNull != true) {
          return;
        }
        try {
          await ref
              .read(connectedClientProvider)
              ?.rpc(
                'record_my_growth_cart_activity',
                params: {'p_has_items': cart.isNotEmpty},
              );
        } on Object {
          // Cart editing must continue when the optional reminder is unavailable.
        }
      });
    });
    return widget.child;
  }
}

class GrowthCartReminderSettings extends ConsumerStatefulWidget {
  const GrowthCartReminderSettings({super.key});

  @override
  ConsumerState<GrowthCartReminderSettings> createState() => _SettingsState();
}

class _SettingsState extends ConsumerState<GrowthCartReminderSettings> {
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    final flags = ref.watch(growthFlagsProvider).valueOrNull;
    final user = ref.watch(userProvider).valueOrNull;
    final client = ref.watch(connectedClientProvider);
    if (flags == null ||
        !flags.supports('growth_cart_reminders') ||
        client == null ||
        user == null ||
        user.isAdmin) {
      return const SizedBox.shrink();
    }
    final consent = ref.watch(_cartReminderConsent);
    if (!flags['growth_cart_reminders'] && consent.valueOrNull != true) {
      return const SizedBox.shrink();
    }
    final current = consent.valueOrNull;
    return SwitchListTile(
      contentPadding: EdgeInsets.zero,
      value: current ?? false,
      title: Text(
        customerLocalized(
          context,
          english: 'Cart reminders',
          gujarati: 'ટોપલીની યાદ અપાવો',
          hindi: 'टोकरी की याद दिलाएँ',
        ),
      ),
      subtitle: Text(
        customerLocalized(
          context,
          english:
              'Receive an in-app reminder after leaving items in your cart.',
          gujarati: 'ટોપલીમાં વસ્તુઓ રહી જાય તો એપ્લિકેશનમાં યાદ અપાશે.',
          hindi: 'टोकरी में सामान छूटने पर ऐप में याद दिलाएँ।',
        ),
      ),
      onChanged: _busy || current == null
          ? null
          : (enabled) async {
              setState(() => _busy = true);
              try {
                await client.rpc(
                  'set_my_growth_cart_reminders',
                  params: {
                    'p_enabled': enabled,
                    'p_has_items': ref.read(cartProvider).isNotEmpty,
                  },
                );
                if (mounted) ref.invalidate(_cartReminderConsent);
              } on Object catch (error) {
                if (context.mounted) {
                  ScaffoldMessenger.of(
                    context,
                  ).showSnackBar(SnackBar(content: Text(growthError(error))));
                }
              } finally {
                if (mounted) setState(() => _busy = false);
              }
            },
    );
  }
}
