import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:web/web.dart' as web;

Future<bool?> requestBrowserPushPermission() async {
  if (!globalContext.hasProperty('Notification'.toJS).toDart) return false;
  return (await web.Notification.requestPermission().toDart).toDart ==
      'granted';
}
