import 'package:flutter/widgets.dart';

import 'features/admin/admin.dart';
import 'features/growth/staff_panel.dart';
import 'features/notifications/offer_notifications_panel.dart';
import 'features/payments/payment_actions.dart';

Widget buildAdminRoute() => AdminScreen(
  growthPanel: (gujarati) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      GrowthAdminPanel(gujarati: gujarati),
      const OfferNotificationsPanel(),
    ],
  ),
  onlineRefundAction: (order) => GatewayRefundButton(order: order),
);
