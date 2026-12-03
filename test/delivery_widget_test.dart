import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../integration_test/support/delivery_flow.dart';

void main() {
  testWidgets(
    'mobile checkout keeps delivery selected and places a cash order',
    (tester) {
      return exerciseDeliveryFlow(tester, size: const Size(390, 844));
    },
  );
}
