import 'dart:typed_data';

import '../core/models.dart';

({String extension, String mime}) validateProductImage(
  String name,
  Uint8List bytes,
) {
  if (bytes.isEmpty || bytes.length > 5 * 1024 * 1024) {
    throw const BakeryException('Choose an image under 5 MB.');
  }
  final separator = name.lastIndexOf('.');
  final extension = separator < 0
      ? ''
      : name.substring(separator + 1).toLowerCase();
  final mime = switch (extension) {
    'jpg' || 'jpeg' when _matches(bytes, [0xff, 0xd8, 0xff]) => 'image/jpeg',
    'png'
        when _matches(bytes, [
          0x89,
          0x50,
          0x4e,
          0x47,
          0x0d,
          0x0a,
          0x1a,
          0x0a,
        ]) =>
      'image/png',
    'webp'
        when _matches(bytes, [0x52, 0x49, 0x46, 0x46]) &&
            _matches(bytes, [0x57, 0x45, 0x42, 0x50], offset: 8) =>
      'image/webp',
    _ => throw const BakeryException('Choose a valid JPG, PNG or WebP image.'),
  };
  return (extension: extension, mime: mime);
}

bool _matches(Uint8List bytes, List<int> signature, {int offset = 0}) {
  if (bytes.length < offset + signature.length) return false;
  for (var index = 0; index < signature.length; index++) {
    if (bytes[offset + index] != signature[index]) return false;
  }
  return true;
}
