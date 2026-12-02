import 'package:flutter/widgets.dart';

import 'features/admin/admin.dart';
import 'features/growth/staff_panel.dart';
import 'features/payments/payment_actions.dart';

Widget buildAdminEntry() => AdminScreen(
  growthPanel: (gujarati) => GrowthAdminPanel(gujarati: gujarati),
  onlineRefundAction: (order) => GatewayRefundButton(order: order),
);
