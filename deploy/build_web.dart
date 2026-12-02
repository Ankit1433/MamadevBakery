import 'dart:convert';
import 'dart:io';

import 'package:smart_bakery/core/runtime_config.dart';

Future<void> main() async {
  final environment = Platform.environment;
  String setting(String name, [String fallback = '']) =>
      environment[name] ?? fallback;

  final requiredBackend = setting('REQUIRE_CONNECTED_BACKEND', 'true');
  final flags = <String, String>{
    'REQUIRE_CONNECTED_BACKEND': requiredBackend,
    'ENABLE_COUPONS': setting('ENABLE_COUPONS', 'false'),
    'ENABLE_RAZORPAY': setting('ENABLE_RAZORPAY', 'false'),
    'ENABLE_PUSH_NOTIFICATIONS': setting('ENABLE_PUSH_NOTIFICATIONS', 'false'),
    'ENABLE_CAMERA_SCANNER': setting('ENABLE_CAMERA_SCANNER', 'false'),
  };
  if (flags.values.any((value) => value != 'true' && value != 'false')) {
    stderr.writeln('Client feature flags must use true or false.');
    exitCode = 64;
    return;
  }

  final RuntimeConfig backend;
  try {
    backend = RuntimeConfig.fromClientSettings(
      url: setting('SUPABASE_URL'),
      publishableKey: setting('SUPABASE_PUBLISHABLE_KEY'),
      requireConnectedBackend: requiredBackend == 'true',
    );
  } on FormatException catch (error) {
    stderr.writeln(error.message);
    exitCode = 64;
    return;
  }

  final payments = flags['ENABLE_RAZORPAY'] == 'true';
  if (payments && backend.isDemo) {
    stderr.writeln('Razorpay checkout needs a connected Supabase backend.');
    exitCode = 64;
    return;
  }

  final publicSettings = <String, String>{
    'BAKERY_NAME': setting('BAKERY_NAME', 'The Neighbourhood Bakery'),
    'BAKERY_WHATSAPP': setting('BAKERY_WHATSAPP'),
    'SUPABASE_URL': backend.url,
    'SUPABASE_PUBLISHABLE_KEY': backend.publishableKey,
    ...flags,
    for (final name in [
      'BAKERY_FIREBASE_PROJECT_ID',
      'BAKERY_FIREBASE_MESSAGING_SENDER_ID',
      'BAKERY_FIREBASE_WEB_API_KEY',
      'BAKERY_FIREBASE_WEB_APP_ID',
      'BAKERY_FIREBASE_WEB_VAPID_KEY',
    ])
      name: setting(name),
  };
  final push = flags['ENABLE_PUSH_NOTIFICATIONS'] == 'true';
  final firebase = {
    'apiKey': publicSettings['BAKERY_FIREBASE_WEB_API_KEY']!,
    'projectId': publicSettings['BAKERY_FIREBASE_PROJECT_ID']!,
    'messagingSenderId': publicSettings['BAKERY_FIREBASE_MESSAGING_SENDER_ID']!,
    'appId': publicSettings['BAKERY_FIREBASE_WEB_APP_ID']!,
  };
  if (push &&
      (backend.isDemo ||
          firebase.values.any((value) => value.isEmpty) ||
          publicSettings['BAKERY_FIREBASE_WEB_VAPID_KEY']!.isEmpty)) {
    stderr.writeln(
      'Web push needs a connected store and public Firebase configuration.',
    );
    exitCode = 64;
    return;
  }

  final process = await Process.start('flutter', [
    'build',
    'web',
    '--release',
    '--no-pub',
    '--no-web-resources-cdn',
    '--no-wasm-dry-run',
    for (final entry in publicSettings.entries)
      '--dart-define=${entry.key}=${entry.value}',
  ], mode: ProcessStartMode.inheritStdio);
  exitCode = await process.exitCode;
  if (exitCode == 0) {
    final config = File('build/web/bakery-firebase-config.js');
    if (push) {
      await config.writeAsString(
        'self.bakeryFirebaseConfig = ${jsonEncode(firebase)};\n',
      );
    } else if (await config.exists()) {
      await config.delete();
    }
  }
  final gatewayConfig = File('build/web/razorpay-public-config.json');
  if (exitCode == 0 && !payments && await gatewayConfig.exists()) {
    await gatewayConfig.delete();
  }
  if (exitCode == 0 && payments) {
    final api = Uri.parse(backend.url);
    final endpoint = api.replace(
      pathSegments: [
        ...api.pathSegments.where((segment) => segment.isNotEmpty),
        'functions',
        'v1',
        'razorpay-checkout',
      ],
    );
    await gatewayConfig.writeAsString(
      '${jsonEncode({'api_url': endpoint.toString()})}\n',
    );
  }
}
