import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:smart_bakery/core/models.dart';
import 'package:smart_bakery/data/product_image.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'recognizes supported image signatures and normalizes extensions',
    () async {
      final pixel = image.Image(width: 1, height: 1);
      final jpeg = image.encodeJpg(pixel);
      final png = image.encodePng(pixel);
      final webp = (await rootBundle.load(
        'assets/images/bread.webp',
      )).buffer.asUint8List();

      expect(validateProductImage('Bread.JPEG', jpeg), (
        extension: 'jpeg',
        mime: 'image/jpeg',
      ));
      expect(validateProductImage('Bread.png', png).mime, 'image/png');
      expect(validateProductImage('Bread.webp', webp).mime, 'image/webp');
    },
  );

  test('rejects unsupported, mismatched or oversized uploads', () {
    final png = image.encodePng(image.Image(width: 1, height: 1));
    final invalid = throwsA(isA<BakeryException>());
    expect(() => validateProductImage('Bread.jpg', png), invalid);
    expect(() => validateProductImage('Bread.svg', png), invalid);
    expect(() => validateProductImage('png', png), invalid);
    expect(
      () => validateProductImage('Bread.png', Uint8List.fromList([0x89, 0x50])),
      invalid,
    );
    expect(() => validateProductImage('Bread.png', Uint8List(0)), invalid);
    expect(
      () => validateProductImage('Bread.png', Uint8List(5 * 1024 * 1024 + 1)),
      invalid,
    );
  });
}
