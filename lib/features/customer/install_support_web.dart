import 'dart:js_interop';
import 'dart:js_interop_unsafe';

@JS('bakeryPwa')
external _BakeryPwa get _bakeryPwa;

extension type _BakeryPwa(JSObject _) implements JSObject {
  external JSBoolean available();
  external JSPromise<JSString> install();
}

bool get canOfferBakeryInstall =>
    globalContext.hasProperty('bakeryPwa'.toJS).toDart &&
    _bakeryPwa.available().toDart;

Future<String> requestBakeryInstall() async =>
    (await _bakeryPwa.install().toDart).toDart;
