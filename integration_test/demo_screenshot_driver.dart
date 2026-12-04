import 'dart:io';

import 'package:integration_test/integration_test_driver_extended.dart';

Future<void> main() async {
  final path = Platform.environment['BAKERY_QA_SCREENSHOT_DIR'];
  if (path == null || path.isEmpty) {
    throw StateError('Set BAKERY_QA_SCREENSHOT_DIR for demo browser evidence.');
  }
  final output = await Directory(path).create(recursive: true);
  final evidenceName = RegExp(
    r'^(pickup-order|staff-pickup|profile-(en|gu|hi))(-failure)?$',
  );

  await integrationDriver(
    responseDataCallback: null,
    onScreenshot: (name, bytes, [metadata]) async {
      if (!evidenceName.hasMatch(name) || bytes.isEmpty) return false;
      await File(
        '${output.path}${Platform.pathSeparator}$name.png',
      ).writeAsBytes(bytes);
      return true;
    },
  );
}
