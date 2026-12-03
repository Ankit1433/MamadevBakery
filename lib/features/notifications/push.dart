import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/models.dart';
import '../../core/providers.dart';
import '../customer/addresses.dart';
import 'push_platform.dart';

const _enabled = bool.fromEnvironment('ENABLE_PUSH_NOTIFICATIONS');
const _project = String.fromEnvironment('BAKERY_FIREBASE_PROJECT_ID');
const _sender = String.fromEnvironment('BAKERY_FIREBASE_MESSAGING_SENDER_ID');
const _vapid = String.fromEnvironment('BAKERY_FIREBASE_WEB_VAPID_KEY');

String? get _platform => kIsWeb
    ? 'web'
    : switch (defaultTargetPlatform) {
        TargetPlatform.android => 'android',
        TargetPlatform.iOS => 'ios',
        _ => null,
      };

FirebaseOptions? get _options {
  if (!_enabled || _project.isEmpty || _sender.isEmpty) return null;
  final (apiKey, appId) = switch (_platform) {
    'web' when _vapid.isNotEmpty => (
      const String.fromEnvironment('BAKERY_FIREBASE_WEB_API_KEY'),
      const String.fromEnvironment('BAKERY_FIREBASE_WEB_APP_ID'),
    ),
    'android' => (
      const String.fromEnvironment('BAKERY_FIREBASE_ANDROID_API_KEY'),
      const String.fromEnvironment('BAKERY_FIREBASE_ANDROID_APP_ID'),
    ),
    'ios' => (
      const String.fromEnvironment('BAKERY_FIREBASE_IOS_API_KEY'),
      const String.fromEnvironment('BAKERY_FIREBASE_IOS_APP_ID'),
    ),
    _ => ('', ''),
  };
  if (apiKey.isEmpty || appId.isEmpty) return null;
  return FirebaseOptions(
    apiKey: apiKey,
    appId: appId,
    messagingSenderId: _sender,
    projectId: _project,
  );
}

class PushPreferences {
  const PushPreferences({
    this.available = false,
    this.registered = false,
    this.offersAvailable = false,
    this.offersEnabled = false,
    this.birthdayAvailable = false,
  });
  final bool available,
      registered,
      offersAvailable,
      offersEnabled,
      birthdayAvailable;
}

class BakeryNotification {
  const BakeryNotification({
    required this.id,
    required this.title,
    required this.body,
    required this.createdAt,
    required this.read,
    this.orderId,
    this.status,
    this.kind = 'order',
    this.offerCode,
  });

  factory BakeryNotification.fromRow(Map<String, dynamic> row) {
    final status = row['order_status'];
    return BakeryNotification(
      id: row['id'] as String,
      title: row['title'] as String,
      body: row['body'] as String,
      createdAt: DateTime.parse(row['created_at'] as String),
      read: row['read_at'] != null,
      orderId: row['order_id'] as String?,
      kind: row['notification_kind'] as String? ?? 'order',
      offerCode: row['offer_code'] as String?,
      status: OrderStatus.values.where((entry) {
        final snake = entry.name.replaceAllMapped(
          RegExp(r'[A-Z]'),
          (match) => '_${match.group(0)!.toLowerCase()}',
        );
        return snake == status;
      }).firstOrNull,
    );
  }

  final String id, title, body, kind;
  final String? orderId, offerCode;
  final OrderStatus? status;
  final DateTime createdAt;
  final bool read;
}

final pushServiceProvider = Provider<OrderPushService?>((ref) {
  final client = ref.watch(connectedClientProvider);
  return client == null ? null : OrderPushService(client);
});

final pushPreferencesProvider = FutureProvider<PushPreferences>((ref) {
  final user = ref.watch(userProvider).valueOrNull;
  final service = ref.watch(pushServiceProvider);
  if (user == null || service == null) {
    return Future.value(const PushPreferences());
  }
  return service.preferences();
});

final bakeryNotificationsProvider = FutureProvider<List<BakeryNotification>>((
  ref,
) {
  final user = ref.watch(userProvider).valueOrNull;
  final service = ref.watch(pushServiceProvider);
  if (user == null || service == null) return Future.value([]);
  return service.notifications();
});

class OrderPushService {
  OrderPushService(this._client);

  static const _installationKey = 'bakery.push.installation.v1';
  static const _consentedUserKey = 'bakery.push.consented-user.v1';
  static const _orderNotificationFields =
      'id,title,body,created_at,read_at,order_id,order_status';
  static const _notificationFields =
      '$_orderNotificationFields,notification_kind,offer_code';

  final SupabaseClient _client;
  Future<String>? _installation;
  Future<FirebaseMessaging>? _messaging;
  String? _consentedUser;
  bool _legacyInbox = false;

  bool get configured => _options != null;

  Future<String> _readInstallation() async {
    final storage = SharedPreferencesAsync();
    final existing = await storage.getString(_installationKey);
    if (existing != null) return existing;
    final id = customerRequestId();
    await storage.setString(_installationKey, id);
    return id;
  }

  Future<String> _installationId() async {
    final pending = _installation ??= _readInstallation();
    try {
      return await pending;
    } catch (_) {
      _installation = null;
      rethrow;
    }
  }

  Future<PushPreferences> preferences() async {
    final result =
        await _client.rpc(
              'bakery_push_preferences',
              params: {'p_installation': await _installationId()},
            )
            as Map;
    if (result.containsKey('offers_available')) _legacyInbox = false;
    final registered = result['registered'] == true;
    if (registered) _consentedUser = _client.auth.currentUser?.id;
    return PushPreferences(
      available: result['available'] == true,
      registered: registered,
      offersAvailable: result['offers_available'] == true,
      offersEnabled: result['offers_enabled'] == true,
      birthdayAvailable: result['birthday_available'] == true,
    );
  }

  Future<void> setOfferConsent(bool enabled) async {
    await _client.rpc(
      'set_bakery_offer_consent',
      params: {'p_enabled': enabled},
    );
  }

  Future<FirebaseMessaging> messaging() async {
    final options = _options;
    if (options == null) {
      throw const BakeryException(
        'Push is unavailable on this device. Order updates are available in the app.',
      );
    }
    final pending = _messaging ??= _initialize(options);
    try {
      return await pending;
    } catch (_) {
      _messaging = null;
      rethrow;
    }
  }

  Future<FirebaseMessaging> _initialize(FirebaseOptions options) async {
    if (Firebase.apps.where((app) => app.name == '[DEFAULT]').isEmpty) {
      await Firebase.initializeApp(options: options);
    }
    final messaging = FirebaseMessaging.instance;
    if (!await messaging.isSupported()) {
      throw const BakeryException(
        'Push is unavailable on this device. Order updates are available in the app.',
      );
    }
    return messaging;
  }

  Future<void> enable({required String userId, required String locale}) async {
    if (!configured || _client.auth.currentUser?.id != userId) return;
    // Browser permission starts during the user's explicit button gesture.
    final browserAllowed = await requestBrowserPushPermission();
    if (browserAllowed == false) throw _permissionDenied;
    final firebase = await messaging();
    final permission = browserAllowed == true
        ? await firebase.getNotificationSettings()
        : await firebase.requestPermission(
            alert: true,
            badge: true,
            sound: true,
          );
    if (!_permitted(permission.authorizationStatus)) throw _permissionDenied;
    final token = await firebase.getToken(vapidKey: kIsWeb ? _vapid : null);
    if (token == null) {
      throw const BakeryException('This device could not register for push.');
    }
    await _register(token: token, userId: userId, locale: locale);
  }

  static const _permissionDenied = BakeryException(
    'Notification permission was not granted. Check this device’s settings.',
  );

  bool _permitted(AuthorizationStatus status) =>
      status == AuthorizationStatus.authorized ||
      status == AuthorizationStatus.provisional;

  Future<bool> refresh({required String userId, required String locale}) async {
    if (!configured || _client.auth.currentUser?.id != userId) return false;
    final firebase = await messaging();
    final settings = await firebase.getNotificationSettings();
    if (!_permitted(settings.authorizationStatus)) {
      await disable();
      return false;
    }
    final token = await firebase.getToken(vapidKey: kIsWeb ? _vapid : null);
    return token != null &&
        await renew(token: token, userId: userId, locale: locale);
  }

  Future<bool> renew({
    required String token,
    required String userId,
    required String locale,
  }) async {
    if (_client.auth.currentUser?.id != userId) return false;
    return await _client.rpc(
          'refresh_bakery_push',
          params: {
            'p_installation': await _installationId(),
            'p_user': userId,
            'p_token': token,
            'p_language': locale,
          },
        ) ==
        true;
  }

  Future<void> _register({
    required String token,
    required String userId,
    required String locale,
  }) async {
    final platform = _platform;
    if (platform == null || _client.auth.currentUser?.id != userId) return;
    await _client.rpc(
      'enable_bakery_push',
      params: {
        'p_installation': await _installationId(),
        'p_user': userId,
        'p_token': token,
        'p_platform': platform,
        'p_language': locale,
      },
    );
    _consentedUser = userId;
    try {
      await SharedPreferencesAsync().setString(_consentedUserKey, userId);
    } catch (_) {
      // The server still has consent and the current session can revoke it.
    }
  }

  Future<void> disableForSignOut(String userId) async {
    String? storedUser;
    try {
      storedUser = await SharedPreferencesAsync().getString(_consentedUserKey);
    } catch (_) {
      // The active session still tracks any known registration.
    }
    if (_consentedUser == userId || storedUser == userId) await disable();
  }

  Future<void> disable() async {
    await _client.rpc(
      'disable_bakery_push',
      params: {'p_installation': await _installationId()},
    );
    _consentedUser = null;
    try {
      await SharedPreferencesAsync().remove(_consentedUserKey);
    } catch (_) {
      // Retrying server revocation on a later sign-out is safe.
    }
    // The server stops delivery even if provider cleanup is temporarily offline.
    if (_messaging case final pending?) {
      try {
        await (await pending).deleteToken();
      } catch (_) {
        // Server consent has already been revoked.
      }
    }
  }

  Future<T> _readInbox<T>(Future<T> Function(String fields) read) async {
    if (!_legacyInbox) {
      try {
        return await read(_notificationFields);
      } on PostgrestException catch (error) {
        if (error.code != '42703' && error.code != 'PGRST204') rethrow;
        // Existing deployments can keep reading order notices before upgrading.
        _legacyInbox = true;
      }
    }
    return read(_orderNotificationFields);
  }

  Future<List<BakeryNotification>> notifications() async => (await _readInbox(
    (fields) => _client
        .from('notifications')
        .select(fields)
        .order('created_at', ascending: false)
        .limit(30),
  )).map(BakeryNotification.fromRow).toList();

  Future<BakeryNotification?> notification(String id) async {
    final row = await _readInbox(
      (fields) => _client
          .from('notifications')
          .select(fields)
          .eq('id', id)
          .maybeSingle(),
    );
    return row == null ? null : BakeryNotification.fromRow(row);
  }

  Future<void> markRead(String id) async {
    await _client.rpc('mark_bakery_notification_read', params: {'p_id': id});
  }
}
