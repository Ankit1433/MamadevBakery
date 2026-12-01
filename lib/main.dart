import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'app.dart';
import 'core/design.dart';
import 'core/providers.dart';
import 'core/repository.dart';
import 'data/demo_repository.dart';
import 'data/supabase_repository.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  const url = String.fromEnvironment('SUPABASE_URL');
  const publicKey = String.fromEnvironment('SUPABASE_PUBLISHABLE_KEY');
  try {
    final BakeryRepository repository;
    if (url.isEmpty && publicKey.isEmpty) {
      repository = DemoBakeryRepository(await SharedPreferences.getInstance());
    } else {
      if (url.isEmpty || publicKey.isEmpty) {
        throw const FormatException(
          'Both Supabase settings must be configured.',
        );
      }
      final configured = await Supabase.initialize(
        url: url,
        publishableKey: publicKey,
      );
      repository = SupabaseBakeryRepository(configured.client);
    }
    runApp(
      ProviderScope(
        overrides: [repositoryProvider.overrideWithValue(repository)],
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
