import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/models.dart';
import '../../core/providers.dart';
import 'localization.dart';
import 'widgets.dart';

final _customerCreditProvider = FutureProvider.autoDispose
    .family<Map<String, dynamic>?, String>((ref, accountId) async {
      final client = ref.watch(connectedClientProvider);
      if (client == null ||
          ref.watch(userProvider).valueOrNull?.id != accountId) {
        return null;
      }
      try {
        final result = await client.rpc('get_my_store_credit');
        return result is Map ? Map<String, dynamic>.from(result) : null;
      } on PostgrestException catch (error) {
        if (error.code == 'PGRST202' || error.code == '42883') return null;
        rethrow;
      }
    });

class CustomerStoreCredit extends ConsumerWidget {
  const CustomerStoreCredit({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final account = ref.watch(userProvider).valueOrNull;
    if (account == null) return const SizedBox.shrink();
    final result = ref.watch(_customerCreditProvider(account.id)).valueOrNull;
    final balance = (result?['balance'] as num?)?.toInt() ?? 0;
    final entries = (result?['entries'] as List?)?.whereType<Map>() ?? const [];
    if (balance == 0 && entries.isEmpty) return const SizedBox.shrink();

    String creditCopy(String english, String gujarati, String hindi) =>
        customerLocalized(
          context,
          english: english,
          gujarati: gujarati,
          hindi: hindi,
        );

    return BakeryPanel(
      child: ExpansionTile(
        key: PageStorageKey(account.id),
        tilePadding: EdgeInsets.zero,
        leading: const Icon(Icons.account_balance_wallet_outlined),
        title: Text(
          creditCopy('Store credit', 'દુકાનની ક્રેડિટ', 'दुकान का क्रेडिट'),
        ),
        subtitle: Text(money(balance)),
        children: [
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: Text(
              creditCopy(
                'Use at the bakery counter. This balance cannot be withdrawn.',
                'બેકરીના કાઉન્ટર પર વાપરો. આ રકમ રોકડમાં ઉપાડી શકાતી નથી.',
                'बेकरी के काउंटर पर इस्तेमाल करें। इस राशि को नकद नहीं निकाल सकते।',
              ),
            ),
          ),
          for (final entry in entries.take(10))
            if (entry['amount'] case final num paise)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  paise < 0
                      ? creditCopy(
                          'Credit used',
                          'ક્રેડિટ વપરાઈ',
                          'क्रेडिट इस्तेमाल हुआ',
                        )
                      : creditCopy(
                          'Credit added',
                          'ક્રેડિટ ઉમેરાઈ',
                          'क्रेडिट जोड़ा गया',
                        ),
                ),
                subtitle: _entryDate(context, entry['created_at']),
                trailing: Text(
                  '${paise < 0 ? '−' : '+'}${money(paise.toInt().abs())}',
                ),
              ),
        ],
      ),
    );
  }

  Widget? _entryDate(BuildContext context, Object? value) {
    final date = value is String ? DateTime.tryParse(value)?.toLocal() : null;
    if (date == null) return null;
    return Text(MaterialLocalizations.of(context).formatShortDate(date));
  }
}
