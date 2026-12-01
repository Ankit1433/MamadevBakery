import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:smart_bakery/core/runtime_config.dart';

const _publishable = 'sb_publishable_bakery-test';

String _legacyKey(String role) {
  final body = base64Url.encode(utf8.encode(jsonEncode({'role': role})));
  return 'eyJhbGciOiJIUzI1NiJ9.$body.signature';
}

RuntimeConfig _read(
  String url, {
  String key = _publishable,
  bool connected = false,
}) => RuntimeConfig.fromClientSettings(
  url: url,
  publishableKey: key,
  requireConnectedBackend: connected,
);

void main() {
  test('empty public settings only start demo when demo is permitted', () {
    expect(_read('', key: '').isDemo, isTrue);
    expect(() => _read('', key: '', connected: true), throwsFormatException);
    expect(() => _read('', connected: true), throwsFormatException);
    expect(
      () => _read('https://bakery.example', key: ''),
      throwsFormatException,
    );
  });

  test('configured HTTPS URL and publishable or legacy anon key connect', () {
    final config = _read(
      ' https://bakery.example ',
      key: ' $_publishable ',
      connected: true,
    );
    expect(config.isDemo, isFalse);
    expect(config.url, 'https://bakery.example');
    expect(config.publishableKey, _publishable);
    expect(
      _read('https://bakery.example', key: _legacyKey('anon')).isDemo,
      isFalse,
    );
  });

  test('HTTP is permitted for local development hosts only', () {
    for (final host in ['localhost', '127.0.0.1', '[::1]', '10.0.2.2']) {
      expect(_read('http://$host:54321').isDemo, isFalse);
    }
    expect(() => _read('http://bakery.example'), throwsFormatException);
    expect(() => _read('http://localhost.example'), throwsFormatException);
  });

  test('credentials, query strings and fragments are rejected in the URL', () {
    for (final value in [
      'https://username:password@bakery.example',
      'https://bakery.example?password=private',
      'https://bakery.example/#private',
    ]) {
      expect(() => _read(value), throwsFormatException);
    }
  });

  test('secret, service role and malformed client tokens are rejected', () {
    for (final key in [
      'sb_secret_fixture',
      _legacyKey('service_role'),
      _legacyKey('authenticated'),
      'header.invalid-base64.signature',
      'sb_publishable_',
    ]) {
      expect(
        () => _read('https://bakery.example', key: key),
        throwsFormatException,
      );
    }
  });
}
