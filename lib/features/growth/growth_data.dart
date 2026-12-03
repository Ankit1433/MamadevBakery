import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/models.dart';
import '../../core/providers.dart';
import '../customer/localization.dart';

const growthFlagLabels = {
  'coupons': 'Coupons',
  'combos': 'Component combos',
  'society_delivery': 'Society delivery',
  'loyalty': 'Loyalty points',
  'loyalty_redemption': 'Redeem loyalty points',
  'loyalty_online_redemption': 'Redeem points on online payments',
  'growth_group_baskets': 'Society group baskets',
  'growth_cart_reminders': 'Cart reminders',
  'growth_referral_checks': 'Additional referral checks',
  'referrals': 'Customer referrals',
  'recurring_orders': 'Weekly orders',
  'bulk_orders': 'Special-order requests',
  'personalized_catalogue': 'Personalized recommendations',
  'birthday_reminders': 'Birthday reminders',
  'growth_memberships': 'Membership programmes',
  'growth_membership_discounts': 'Membership discounts at checkout',
  'growth_feedback': 'Customer feedback',
  'growth_campaigns': 'Festival campaigns',
};

class GrowthFlags {
  const GrowthFlags([this._values = const {}]);

  factory GrowthFlags.fromJson(Map<String, dynamic> data) => GrowthFlags({
    for (final key in growthFlagLabels.keys)
      if (data.containsKey(key)) key: data[key] == true,
  });

  final Map<String, bool> _values;

  bool operator [](String key) => _values[key] ?? false;
  bool supports(String key) => _values.containsKey(key);
  bool get retentionReady => supports('growth_memberships');
  bool get memberships => this['growth_memberships'];
  bool get feedback => this['growth_feedback'];
  bool get campaigns => this['growth_campaigns'];
  bool get coupons => this['coupons'];
  bool get combos => this['combos'];
  bool get societyDelivery => this['society_delivery'];
  bool get loyalty => this['loyalty'];
  bool get loyaltyRedemption => this['loyalty_redemption'] && loyalty;
  bool get onlineLoyaltyRedemption =>
      this['loyalty_online_redemption'] && loyaltyRedemption;
  bool get referrals => this['referrals'];
  bool get recurringOrders => this['recurring_orders'];
  bool get bulkOrders => this['bulk_orders'];
  bool get personalizedCatalogue => this['personalized_catalogue'];
  bool get birthdayReminders => this['birthday_reminders'];
  bool get hasCustomerPanel =>
      loyalty || referrals || recurringOrders || bulkOrders;
}

class GrowthSlot {
  const GrowthSlot({
    required this.id,
    required this.label,
    required this.society,
    required this.remaining,
  });

  factory GrowthSlot.fromJson(Map<String, dynamic> row) => GrowthSlot(
    id: growthText(row, 'id'),
    label: growthText(row, 'label'),
    society: growthText(row, 'society'),
    remaining: growthInt(row, 'remaining'),
  );

  final String id, label, society;
  final int remaining;
  bool get isSociety => society.isNotEmpty;
}

final growthFlagsProvider = FutureProvider<GrowthFlags>((ref) async {
  final client = ref.watch(connectedClientProvider);
  if (client == null) return const GrowthFlags();
  return GrowthFlags.fromJson(growthObject(await client.rpc('growth_flags')));
});

class GrowthPurchaseSuggestions {
  const GrowthPurchaseSuggestions({
    this.frequentIds = const [],
    this.recommendedIds = const [],
  });

  factory GrowthPurchaseSuggestions.fromJson(Map<String, dynamic> data) =>
      GrowthPurchaseSuggestions(
        frequentIds: _productIds(data['frequent_ids']),
        recommendedIds: _productIds(data['recommended_ids']),
      );

  static List<String> _productIds(Object? value) =>
      value is List ? value.whereType<String>().toList(growable: false) : [];

  final List<String> frequentIds, recommendedIds;
}

final growthPurchaseSuggestionsProvider =
    FutureProvider.autoDispose<GrowthPurchaseSuggestions>((ref) async {
      final client = ref.watch(connectedClientProvider);
      final user = ref.watch(userProvider).valueOrNull;
      final enabled = ref
          .watch(growthFlagsProvider)
          .valueOrNull
          ?.personalizedCatalogue;
      if (client == null || user == null || user.isAdmin || enabled != true) {
        return const GrowthPurchaseSuggestions();
      }
      return GrowthPurchaseSuggestions.fromJson(
        growthObject(await client.rpc('growth_purchase_suggestions')),
      );
    });

final growthSlotsProvider = FutureProvider.autoDispose
    .family<List<GrowthSlot>, String>((ref, zoneId) async {
      final client = ref.watch(connectedClientProvider);
      if (client == null || zoneId.isEmpty) return [];
      final result = await client.rpc(
        'list_growth_slots',
        params: {'p_zone_id': zoneId},
      );
      return [for (final row in growthList(result)) GrowthSlot.fromJson(row)];
    });

final growthCustomerDataProvider =
    FutureProvider.autoDispose<Map<String, dynamic>>((ref) async {
      final client = ref.watch(connectedClientProvider);
      final user = ref.watch(userProvider).valueOrNull;
      return client == null || user == null
          ? {}
          : growthObject(await client.rpc('growth_customer_data'));
    });

final growthAdminDataProvider =
    FutureProvider.autoDispose<Map<String, dynamic>>((ref) async {
      final client = ref.watch(connectedClientProvider);
      final user = ref.watch(userProvider).valueOrNull;
      return client == null || user?.isAdmin != true
          ? {}
          : growthObject(await client.rpc('growth_admin_data'));
    });

Map<String, dynamic> growthObject(Object? value) =>
    value is Map ? Map<String, dynamic>.from(value) : {};

List<Map<String, dynamic>> growthList(Object? value) =>
    value is List ? value.map(growthObject).toList() : [];

String growthText(Map<String, dynamic> data, String key) =>
    data[key]?.toString() ?? '';

int growthInt(Map<String, dynamic> data, String key) =>
    (data[key] as num?)?.toInt() ?? 0;

String growthError(Object error) => switch (error) {
  PostgrestException(:final message) => message,
  BakeryException(:final message) => message,
  _ => 'The bakery service could not save this change. Try again.',
};

DateTime growthIndiaTime(DateTime value) =>
    value.toUtc().add(const Duration(hours: 5, minutes: 30));

DateTime growthToday() {
  final india = growthIndiaTime(DateTime.now());
  return DateTime(india.year, india.month, india.day);
}

DateTime growthIndiaInstant(DateTime day, int hour, int minute) => DateTime.utc(
  day.year,
  day.month,
  day.day,
  hour,
  minute,
).subtract(const Duration(hours: 5, minutes: 30));

String growthDate(DateTime value) =>
    '${value.year}-${value.month.toString().padLeft(2, '0')}-'
    '${value.day.toString().padLeft(2, '0')}';

const growthEnquiryLabels = {
  'bulk': 'Bulk order',
  'office': 'Office snack order',
  'celebration': 'Celebration order',
  'birthday': 'Birthday cake preorder',
  'festival': 'Festival hamper order',
};

String growthEnquiryCopy(BuildContext context, String english) {
  final translation = _enquiryTranslations[english];
  return translation == null
      ? cx(context, english)
      : customerLocalized(
          context,
          english: english,
          gujarati: translation.$1,
          hindi: translation.$2,
        );
}

const _enquiryTranslations = {
  'Birthday cake preorder': (
    'જન્મદિવસની કેકનો આગોતરો ઓર્ડર',
    'जन्मदिन के केक का प्रीऑर्डर',
  ),
  'Festival hamper order': (
    'તહેવારના હેમ્પરનો ઓર્ડર',
    'त्योहार के हैम्पर का ऑर्डर',
  ),
  'Choose a requested date': ('જોઈતી તારીખ પસંદ કરો', 'चाही गई तारीख़ चुनें'),
};

const growthEnquiryStatuses = {
  'pending': 'Pending',
  'in_progress': 'In progress',
  'closed': 'Closed',
};
