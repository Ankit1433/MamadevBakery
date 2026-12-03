import 'dart:async';

import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/providers.dart';
import '../../core/routes.dart';
import '../customer/localization.dart';
import '../customer/widgets.dart';
import 'push.dart';

class CustomerPushBridge extends ConsumerStatefulWidget {
  const CustomerPushBridge({super.key, required this.child});
  final Widget child;

  @override
  ConsumerState<CustomerPushBridge> createState() => _CustomerPushBridgeState();
}

class _CustomerPushBridgeState extends ConsumerState<CustomerPushBridge> {
  String? _activeUser;
  int _revision = 0;
  StreamSubscription<String>? _tokens;
  StreamSubscription<RemoteMessage>? _messages, _openings;

  @override
  void initState() {
    super.initState();
    if (ref.read(pushServiceProvider)?.configured != true) return;
    ref.listenManual(pushPreferencesProvider, (previous, next) {
      final preferences = next.valueOrNull;
      final userId = ref.read(userProvider).valueOrNull?.id;
      final registered =
          preferences?.available == true && preferences?.registered == true;
      _setUser(registered ? userId : null);
    }, fireImmediately: true);
    ref.listenManual(userProvider, (previous, next) {
      final userId = next.valueOrNull?.id;
      if (userId != _activeUser) _setUser(null);
    });
    ref.listenManual(customerLocaleProvider, (previous, next) {
      final userId = _activeUser;
      final service = ref.read(pushServiceProvider);
      if (userId != null && service != null) {
        unawaited(_refresh(service, userId, next.languageCode));
      }
    });
  }

  void _setUser(String? userId) {
    if (_activeUser == userId) return;
    _activeUser = userId;
    final revision = ++_revision;
    _cancel();
    final service = ref.read(pushServiceProvider);
    if (userId != null && service != null) {
      unawaited(_bind(service, userId, revision));
    }
  }

  bool _isCurrent(String userId, int revision) =>
      mounted &&
      revision == _revision &&
      ref.read(userProvider).valueOrNull?.id == userId;

  Future<void> _refresh(
    OrderPushService service,
    String userId,
    String language,
  ) async {
    try {
      if (!await service.refresh(userId: userId, locale: language) && mounted) {
        ref.invalidate(pushPreferencesProvider);
      }
    } catch (_) {
      // The order feed remains available while a device is reconnecting.
    }
  }

  Future<void> _bind(
    OrderPushService service,
    String userId,
    int revision,
  ) async {
    try {
      final messaging = await service.messaging();
      if (!_isCurrent(userId, revision)) return;
      _messages = FirebaseMessaging.onMessage.listen((_) {
        if (_isCurrent(userId, revision)) {
          ref.invalidate(bakeryNotificationsProvider);
        }
      });
      _openings = FirebaseMessaging.onMessageOpenedApp.listen(
        (message) => unawaited(_open(service, message, userId, revision)),
      );
      _tokens = messaging.onTokenRefresh.listen((token) {
        if (!_isCurrent(userId, revision)) return;
        unawaited(_renew(service, token, userId));
      });
      final initial = await messaging.getInitialMessage();
      if (!_isCurrent(userId, revision)) return;
      if (initial != null) await _open(service, initial, userId, revision);
      if (_isCurrent(userId, revision)) {
        await _refresh(
          service,
          userId,
          ref.read(customerLocaleProvider).languageCode,
        );
      }
    } catch (_) {
      // Optional push never prevents ordinary browsing or order tracking.
    }
  }

  Future<void> _renew(
    OrderPushService service,
    String token,
    String userId,
  ) async {
    try {
      await service.renew(
        token: token,
        userId: userId,
        locale: ref.read(customerLocaleProvider).languageCode,
      );
    } catch (_) {
      // A later app start can retry the refresh.
    }
  }

  Future<void> _open(
    OrderPushService service,
    RemoteMessage message,
    String userId,
    int revision,
  ) async {
    if (!_isCurrent(userId, revision)) return;
    final id = message.data['notification_id'];
    if (id is! String || id.length != 36) return;
    try {
      final notice = await service.notification(id);
      if (!mounted || !_isCurrent(userId, revision) || notice == null) return;
      unawaited(service.markRead(id).catchError((Object _) {}));
      ref.invalidate(bakeryNotificationsProvider);
      final orderId = notice.orderId;
      context.go(
        orderId == null ? BakeryRoutes.profile : BakeryRoutes.order(orderId),
      );
    } catch (_) {
      // An expired or other account's notification cannot open an order.
    }
  }

  void _cancel() {
    unawaited(_tokens?.cancel());
    unawaited(_messages?.cancel());
    unawaited(_openings?.cancel());
  }

  @override
  void dispose() {
    _cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class OrderNotificationsPanel extends ConsumerStatefulWidget {
  const OrderNotificationsPanel({super.key});

  @override
  ConsumerState<OrderNotificationsPanel> createState() =>
      _OrderNotificationsPanelState();
}

class _OrderNotificationsPanelState
    extends ConsumerState<OrderNotificationsPanel> {
  bool _busy = false;
  String? _error;

  Future<void> _toggle(OrderPushService service, bool registered) async {
    final user = ref.read(userProvider).valueOrNull;
    if (user == null) return;
    final locale = ref.read(customerLocaleProvider).languageCode;
    await _update(
      () => registered
          ? service.disable()
          : service.enable(userId: user.id, locale: locale),
    );
  }

  Future<void> _update(Future<void> Function() change) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await change();
      if (mounted) ref.invalidate(pushPreferencesProvider);
    } catch (error) {
      if (mounted) setState(() => _error = errorText(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final service = ref.watch(pushServiceProvider);
    if (service == null) return const SizedBox.shrink();
    final preferences = ref.watch(pushPreferencesProvider);
    return preferences.when(
      loading: () => const SizedBox.shrink(),
      error: (error, _) => BakeryPanel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(cx(context, 'Order updates')),
            TextButton(
              onPressed: () => ref.invalidate(pushPreferencesProvider),
              child: Text(cx(context, 'Try again')),
            ),
          ],
        ),
      ),
      data: (settings) =>
          settings.available ||
              settings.registered ||
              settings.offersEnabled ||
              settings.birthdayAvailable
          ? Padding(
              padding: const EdgeInsets.only(top: 15),
              child: BakeryPanel(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      settings.birthdayAvailable ||
                              settings.offersAvailable ||
                              settings.offersEnabled
                          ? customerLocalized(
                              context,
                              english: 'Notifications',
                              gujarati: 'સૂચનાઓ',
                              hindi: 'सूचनाएँ',
                            )
                          : cx(context, 'Order updates'),
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    const SizedBox(height: 8),
                    if (settings.available || settings.registered)
                      Text(
                        cx(
                          context,
                          service.configured
                              ? 'Allow order updates on this device. You can turn them off at any time.'
                              : 'Push is unavailable on this device. Order updates are available in the app.',
                        ),
                      ),
                    if ((service.configured && settings.available) ||
                        settings.registered)
                      Align(
                        alignment: Alignment.centerLeft,
                        child: OutlinedButton.icon(
                          key: const ValueKey('push-preference-toggle'),
                          onPressed: _busy
                              ? null
                              : () => _toggle(service, settings.registered),
                          icon: Icon(
                            settings.registered
                                ? Icons.notifications_off_outlined
                                : Icons.notifications_active_outlined,
                          ),
                          label: Text(
                            cx(
                              context,
                              settings.registered
                                  ? 'Disable push'
                                  : 'Enable push',
                            ),
                          ),
                        ),
                      ),
                    if (settings.offersAvailable || settings.offersEnabled)
                      SwitchListTile.adaptive(
                        key: const ValueKey('offer-notification-consent'),
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          customerLocalized(
                            context,
                            english: 'Bakery offers',
                            gujarati: 'બેકરીની ઑફરો',
                            hindi: 'बेकरी के ऑफ़र',
                          ),
                        ),
                        subtitle: Text(
                          customerLocalized(
                            context,
                            english:
                                'Receive occasional coupon alerts on devices where push is enabled.',
                            gujarati:
                                'જ્યાં પુશ ચાલુ છે તે ઉપકરણો પર ક્યારેક કૂપનની સૂચના મેળવો.',
                            hindi:
                                'पुश चालू होने वाले डिवाइस पर कभी-कभी कूपन की सूचना पाएँ।',
                          ),
                        ),
                        value: settings.offersEnabled,
                        onChanged: _busy
                            ? null
                            : (enabled) => _update(
                                () => service.setOfferConsent(enabled),
                              ),
                      ),
                    if (_error case final message?)
                      Text(
                        cx(context, message),
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    if (settings.available || settings.birthdayAvailable)
                      _NotificationInbox(
                        includeOtherNotices:
                            settings.birthdayAvailable ||
                            settings.offersAvailable,
                      ),
                  ],
                ),
              ),
            )
          : const SizedBox.shrink(),
    );
  }
}

class _NotificationInbox extends ConsumerWidget {
  const _NotificationInbox({required this.includeOtherNotices});

  final bool includeOtherNotices;

  Future<void> _view(
    BuildContext context,
    WidgetRef ref,
    BakeryNotification notice,
  ) async {
    final service = ref.read(pushServiceProvider);
    final orderId = notice.orderId;
    if (service == null) return;
    if (!notice.read) {
      unawaited(
        service
            .markRead(notice.id)
            .then((_) {
              if (context.mounted) ref.invalidate(bakeryNotificationsProvider);
            })
            .catchError((Object _) {}),
      );
    }
    if (orderId != null) {
      context.push(BakeryRoutes.order(orderId));
    } else if (notice.kind == 'cart') {
      context.go(BakeryRoutes.cart);
    }
  }

  String _title(BuildContext context, BakeryNotification notice) =>
      switch (notice.kind) {
        'promotion' => customerLocalized(
          context,
          english: 'Bakery offer',
          gujarati: 'બેકરીની ઑફર',
          hindi: 'बेकरी का ऑफ़र',
        ),
        'cart' => customerLocalized(
          context,
          english: 'Cart reminder',
          gujarati: 'ટોપલીની યાદ',
          hindi: 'टोकरी की याद',
        ),
        'birthday' => customerLocalized(
          context,
          english: 'Birthday reminder',
          gujarati: 'જન્મદિવસની યાદ',
          hindi: 'जन्मदिन की याद',
        ),
        _ => cx(context, notice.status?.label ?? notice.title),
      };

  String _details(BuildContext context, BakeryNotification notice) {
    final day = MaterialLocalizations.of(
      context,
    ).formatShortDate(notice.createdAt.toLocal());
    final code = notice.offerCode;
    if (notice.kind == 'cart') {
      final text = customerLocalized(
        context,
        english: 'Your bakery cart may still have items.',
        gujarati: 'તમારી બેકરીની ટોપલીમાં હજી વસ્તુઓ હોઈ શકે છે.',
        hindi: 'आपकी बेकरी की टोकरी में सामान अब भी हो सकता है।',
      );
      return '$text\n$day';
    }
    if (notice.kind == 'birthday') {
      final text = customerLocalized(
        context,
        english: 'A birthday you saved is coming up this week.',
        gujarati: 'તમે સાચવેલો એક જન્મદિવસ આ અઠવાડિયે છે.',
        hindi: 'आपके सहेजे हुए जन्मदिनों में से एक इस हफ़्ते है।',
      );
      return '$text\n$day';
    }
    if (code == null) return day;
    final text = customerLocalized(
      context,
      english: 'Use code $code at checkout.',
      gujarati: 'ચેકઆઉટ વખતે $code કોડ વાપરો.',
      hindi: 'चेकआउट पर $code कोड इस्तेमाल करें।',
    );
    return '$text\n$day';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final inbox = ref.watch(bakeryNotificationsProvider);
    return inbox.when(
      loading: () => const Padding(
        padding: EdgeInsets.only(top: 8),
        child: LinearProgressIndicator(),
      ),
      error: (error, _) => CustomerError(
        error,
        retry: () => ref.invalidate(bakeryNotificationsProvider),
      ),
      data: (notices) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (notices.isEmpty) ...[
            const SizedBox(height: 12),
            if (includeOtherNotices)
              Text(
                customerLocalized(
                  context,
                  english: 'No notifications yet',
                  gujarati: 'હજુ કોઈ સૂચના નથી',
                  hindi: 'अभी कोई सूचना नहीं है',
                ),
              )
            else ...[
              Text(cx(context, 'No order updates yet')),
              Text(
                cx(
                  context,
                  'Updates appear when the bakery processes your order.',
                ),
                style: TextStyle(color: mutedColor(context)),
              ),
            ],
          ] else
            for (final notice in notices)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  notice.read
                      ? Icons.notifications_none_outlined
                      : Icons.notifications_active_outlined,
                  semanticLabel: notice.read ? null : cx(context, 'New update'),
                ),
                title: Text(_title(context, notice)),
                subtitle: Text(_details(context, notice)),
                trailing: notice.orderId != null || notice.kind == 'cart'
                    ? const Icon(Icons.chevron_right)
                    : null,
                onTap:
                    notice.orderId == null &&
                        notice.kind != 'cart' &&
                        notice.read
                    ? null
                    : () => _view(context, ref, notice),
              ),
        ],
      ),
    );
  }
}
