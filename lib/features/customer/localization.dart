import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'translations.dart';

const customerLocales = [Locale('en'), Locale('gu'), Locale('hi')];

final customerLocaleProvider =
    StateNotifierProvider<CustomerLocaleController, Locale>(
      (ref) => CustomerLocaleController(),
    );

class CustomerLocaleController extends StateNotifier<Locale> {
  CustomerLocaleController() : super(customerLocales.first) {
    unawaited(_restore());
  }

  static const _key = 'bakery.customer.locale.v1';
  bool _changed = false;
  Future<void> _writes = Future.value();

  Future<void> _restore() async {
    try {
      final code = await SharedPreferencesAsync().getString(_key);
      final locale = customerLocales
          .where((locale) => locale.languageCode == code)
          .firstOrNull;
      if (mounted && !_changed && locale != null) state = locale;
    } catch (_) {
      // Locale selection still works in this session if storage is unavailable.
    }
  }

  Future<void> setLocale(Locale locale) {
    final supported = customerLocales
        .where((entry) => entry.languageCode == locale.languageCode)
        .firstOrNull;
    if (supported == null) return Future.value();
    _changed = true;
    state = supported;
    return _writes = _writes.then((_) async {
      try {
        await SharedPreferencesAsync().setString(_key, supported.languageCode);
      } catch (_) {
        // A storage failure does not undo the in-session preference.
      }
    });
  }
}

String customerLocalized(
  BuildContext context, {
  required String english,
  required String gujarati,
  required String hindi,
}) => switch (Localizations.maybeLocaleOf(context)?.languageCode) {
  'gu' => gujarati,
  'hi' => hindi,
  _ => english,
};

final _copyFields = RegExp(r'\{([a-zA-Z]+)\}');

String cx(
  BuildContext context,
  String english, [
  Map<String, Object?> fields = const {},
]) {
  final pair = customerTranslations[english];
  final selected = pair == null
      ? english
      : customerLocalized(
          context,
          english: english,
          gujarati: pair.$1,
          hindi: pair.$2,
        );
  if (fields.isEmpty) return selected;
  return selected.replaceAllMapped(
    _copyFields,
    (match) => fields[match.group(1)]?.toString() ?? match.group(0)!,
  );
}
