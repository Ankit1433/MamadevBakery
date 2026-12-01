import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'app.dart';
import 'core/design.dart';
import 'core/providers.dart';
import 'core/repository.dart';
import 'core/runtime_config.dart';
import 'data/demo_repository.dart';
import 'data/supabase_repository.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    final config = RuntimeConfig.fromClientSettings(
      url: const String.fromEnvironment('SUPABASE_URL'),
      publishableKey: const String.fromEnvironment('SUPABASE_PUBLISHABLE_KEY'),
      requireConnectedBackend: const bool.fromEnvironment(
        'REQUIRE_CONNECTED_BACKEND',
      ),
    );
    final BakeryRepository repository;
    SupabaseClient? client;
    if (config.isDemo) {
      repository = DemoBakeryRepository(await SharedPreferences.getInstance());
    } else {
      final configured = await Supabase.initialize(
        url: config.url,
        publishableKey: config.publishableKey,
      );
      client = configured.client;
      repository = SupabaseBakeryRepository(client);
    }
    runApp(
      ProviderScope(
        overrides: [
          repositoryProvider.overrideWithValue(repository),
          connectedClientProvider.overrideWithValue(client),
        ],
        child: const SmartBakeryApp(),
      ),
    );
  } catch (error, stack) {
    FlutterError.reportError(
      FlutterErrorDetails(
        exception: error,
        stack: stack,
        context: ErrorDescription('starting the bakery'),
      ),
    );
    runApp(
      MaterialApp(
        title: bakeryName,
        theme: bakeryTheme(Brightness.light),
        home: const Scaffold(
          body: Center(
            child: Padding(
              padding: EdgeInsets.all(24),
              child: Text(
                'The bakery could not start. Check the app configuration and reload.',
              ),
            ),
          ),
        ),
      ),
    );
  }
}
