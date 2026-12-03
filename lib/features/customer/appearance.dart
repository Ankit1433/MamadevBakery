import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'localization.dart';
import 'widgets.dart';

final appearanceProvider =
    StateNotifierProvider<AppearanceController, ThemeMode>(
      (ref) => AppearanceController(),
    );

class AppearanceController extends StateNotifier<ThemeMode> {
  AppearanceController() : super(ThemeMode.system) {
    unawaited(_restore());
  }

  static const _key = 'bakery.customer.appearance.v1';
  bool _changed = false;
  Future<void> _writes = Future.value();

  Future<void> _restore() async {
    try {
      final saved = await SharedPreferencesAsync().getString(_key);
      final mode = ThemeMode.values
          .where((mode) => mode.name == saved)
          .firstOrNull;
      if (mounted && !_changed && mode != null) state = mode;
    } catch (_) {
      // Keep the system default when local storage is unavailable.
    }
  }

  void choose(ThemeMode mode) {
    _changed = true;
    state = mode;
    _writes = _writes.then((_) async {
      try {
        await SharedPreferencesAsync().setString(_key, mode.name);
      } catch (_) {
        // The choice remains usable for this session.
      }
    });
  }
}

class CustomerAppearancePicker extends ConsumerWidget {
  const CustomerAppearancePicker({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final current = ref.watch(appearanceProvider);
    String label(ThemeMode theme) => switch (theme) {
      ThemeMode.system => customerLocalized(
        context,
        english: 'Device setting',
        gujarati: 'ઉપકરણની સેટિંગ',
        hindi: 'डिवाइस की सेटिंग',
      ),
      ThemeMode.light => customerLocalized(
        context,
        english: 'Light',
        gujarati: 'હળવો',
        hindi: 'हल्का',
      ),
      ThemeMode.dark => customerLocalized(
        context,
        english: 'Dark',
        gujarati: 'ઘેરો',
        hindi: 'गहरा',
      ),
    };
    final appearance = customerLocalized(
      context,
      english: 'Appearance',
      gujarati: 'દેખાવ',
      hindi: 'दिखावट',
    );
    return BakeryPanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(appearance, style: Theme.of(context).textTheme.titleMedium),
          Semantics(
            label: appearance,
            child: DropdownButton<ThemeMode>(
              isExpanded: true,
              value: current,
              items: [
                for (final mode in ThemeMode.values)
                  DropdownMenuItem(value: mode, child: Text(label(mode))),
              ],
              onChanged: (mode) {
                if (mode != null) {
                  ref.read(appearanceProvider.notifier).choose(mode);
                }
              },
            ),
          ),
        ],
      ),
    );
  }
}
