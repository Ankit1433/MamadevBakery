import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

bool get supportsAndroidReceiptPrinting =>
    !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

const _printing = MethodChannel('in.smartbakery.smart_bakery/printing');

Future<bool> printAndroidReceipt(
  Uint8List pdf, {
  required String title,
  required int widthMm,
}) async {
  if (!supportsAndroidReceiptPrinting) return false;
  try {
    return await _printing.invokeMethod<bool>('printReceipt', {
          'pdf': pdf,
          'title': title,
          'widthMm': widthMm,
        }) ??
        false;
  } on PlatformException {
    return false;
  } on MissingPluginException {
    return false;
  }
}
