import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'growth_data.dart';
import 'growth_share.dart' deferred as share;
import 'retention_panels.dart' deferred as retention;

Future<void>? _retentionLibrary;
Future<void>? _shareLibrary;

Widget _afterLoad(Future<void> library, Widget Function() ready) =>
    FutureBuilder<void>(
      future: library,
      builder: (_, snapshot) =>
          snapshot.connectionState == ConnectionState.done && !snapshot.hasError
          ? ready()
          : const SizedBox.shrink(),
    );

class GrowthRetentionView extends StatelessWidget {
  const GrowthRetentionView({required this.flags, super.key});
  final GrowthFlags flags;

  @override
  Widget build(BuildContext context) => _afterLoad(
    _retentionLibrary ??= retention.loadLibrary(),
    () => retention.GrowthRetentionCustomerPanel(flags: flags),
  );
}

class GrowthCampaignView extends StatelessWidget {
  const GrowthCampaignView({this.campaignId, super.key});
  final String? campaignId;

  @override
  Widget build(BuildContext context) => _afterLoad(
    _retentionLibrary ??= retention.loadLibrary(),
    () => retention.GrowthCampaignPage(campaignId: campaignId),
  );
}

class ProductShareView extends StatelessWidget {
  const ProductShareView({
    required this.productId,
    required this.title,
    super.key,
  });
  final String productId, title;

  @override
  Widget build(BuildContext context) {
    if (const String.fromEnvironment('BAKERY_PUBLIC_WEB_URL').isEmpty &&
        (!kIsWeb || Uri.base.scheme != 'https')) {
      return const SizedBox.shrink();
    }
    return _afterLoad(
      _shareLibrary ??= share.loadLibrary(),
      () => share.GrowthShareButton.product(productId: productId, title: title),
    );
  }
}
