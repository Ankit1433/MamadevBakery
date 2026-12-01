import 'dart:convert';

class RuntimeConfig {
  const RuntimeConfig._(this.url, this.publishableKey);

  factory RuntimeConfig.fromClientSettings({
    required String url,
    required String publishableKey,
    bool requireConnectedBackend = false,
  }) {
    final cleanUrl = url.trim();
    final cleanKey = publishableKey.trim();
    if (cleanUrl.isEmpty && cleanKey.isEmpty && !requireConnectedBackend) {
      return const RuntimeConfig._('', '');
    }
    if (cleanUrl.isEmpty || cleanKey.isEmpty) {
      throw const FormatException(
        'Configure the Supabase URL and public client key.',
      );
    }
    final uri = Uri.tryParse(cleanUrl);
    const developmentHosts = {'localhost', '127.0.0.1', '::1', '10.0.2.2'};
    if (uri == null ||
        !uri.hasAuthority ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        (uri.scheme != 'https' &&
            !(uri.scheme == 'http' && developmentHosts.contains(uri.host)))) {
      throw const FormatException(
        'Use an HTTPS Supabase URL for a remote store.',
      );
    }
    if (!_isClientKey(cleanKey)) {
      throw const FormatException(
        'Use a Supabase publishable or legacy anon client key.',
      );
    }
    return RuntimeConfig._(cleanUrl, cleanKey);
  }

  final String url, publishableKey;

  bool get isDemo => url.isEmpty;

  static bool _isClientKey(String key) {
    if (RegExp(r'^sb_publishable_[A-Za-z0-9_-]+$').hasMatch(key)) return true;
    final segments = key.split('.');
    if (segments.length != 3 || segments.any((part) => part.isEmpty)) {
      return false;
    }
    try {
      final payload = jsonDecode(
        utf8.decode(base64Url.decode(base64Url.normalize(segments[1]))),
      );
      return payload is Map && payload['role'] == 'anon';
    } on FormatException {
      return false;
    }
  }
}
