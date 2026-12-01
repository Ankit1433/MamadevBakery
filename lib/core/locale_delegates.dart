import 'package:flutter/cupertino.dart' show CupertinoLocalizations;
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart'
    deferred as sdk;

// Fetch Flutter's additional language data only when a shopper selects it.
const bakeryLocaleDelegates = <LocalizationsDelegate<dynamic>>[
  _IndianLocaleDelegate<MaterialLocalizations>(_loadMaterial),
  _IndianLocaleDelegate<WidgetsLocalizations>(_loadWidgets),
  _IndianLocaleDelegate<CupertinoLocalizations>(_loadCupertino),
];

class _IndianLocaleDelegate<T> extends LocalizationsDelegate<T> {
  const _IndianLocaleDelegate(this._load);

  final Future<T> Function(Locale) _load;

  @override
  bool isSupported(Locale locale) =>
      locale.languageCode == 'gu' || locale.languageCode == 'hi';

  @override
  Future<T> load(Locale locale) => _load(locale);

  @override
  bool shouldReload(covariant LocalizationsDelegate<T> old) => false;
}

Future<MaterialLocalizations> _loadMaterial(Locale locale) async {
  await sdk.loadLibrary();
  return sdk.GlobalMaterialLocalizations.delegate.load(locale);
}

Future<WidgetsLocalizations> _loadWidgets(Locale locale) async {
  await sdk.loadLibrary();
  return sdk.GlobalWidgetsLocalizations.delegate.load(locale);
}

Future<CupertinoLocalizations> _loadCupertino(Locale locale) async {
  await sdk.loadLibrary();
  return sdk.GlobalCupertinoLocalizations.delegate.load(locale);
}
