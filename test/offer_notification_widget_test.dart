import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_bakery/features/notifications/notification_widgets.dart';
import 'package:smart_bakery/features/notifications/push.dart';

class _TestOffers extends Fake implements OrderPushService {
  _TestOffers({required this.enabled});

  bool enabled;
  final changes = <bool>[];

  @override
  bool get configured => false;

  @override
  Future<void> setOfferConsent(bool enabled) async {
    this.enabled = enabled;
    changes.add(enabled);
  }
}

void main() {
  for (final available in [true, false]) {
    testWidgets(
      available
          ? 'Offer consent can change without registering a push device'
          : 'Previously given offer consent remains revocable when offers pause',
      (tester) async {
        final service = _TestOffers(enabled: !available);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              pushServiceProvider.overrideWithValue(service),
              pushPreferencesProvider.overrideWith(
                (ref) async => PushPreferences(
                  offersEnabled: service.enabled,
                  offersAvailable: available,
                  available: available,
                ),
              ),
              bakeryNotificationsProvider.overrideWith((ref) async => []),
            ],
            child: const MaterialApp(
              home: Scaffold(body: OrderNotificationsPanel()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final toggle = find.byKey(const ValueKey('offer-notification-consent'));
        expect(tester.widget<SwitchListTile>(toggle).value, !available);
        expect(
          find.byKey(const ValueKey('push-preference-toggle')),
          findsNothing,
        );
        await tester.tap(toggle);
        await tester.pumpAndSettle();
        expect(service.changes, [available]);
        if (available) {
          expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
        } else {
          expect(toggle, findsNothing);
        }
      },
    );
  }

  testWidgets('Birthday and offer notices render in the profile inbox', (
    tester,
  ) async {
    final service = _TestOffers(enabled: false);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          pushServiceProvider.overrideWithValue(service),
          pushPreferencesProvider.overrideWith(
            (ref) async => const PushPreferences(birthdayAvailable: true),
          ),
          bakeryNotificationsProvider.overrideWith(
            (ref) async => [
              BakeryNotification(
                id: 'birthday',
                title: 'Birthday reminder',
                body: 'Birthday reminder',
                createdAt: DateTime(2026, 12, 3),
                read: false,
                kind: 'birthday',
              ),
              BakeryNotification(
                id: 'offer',
                title: 'Bakery offer',
                body: 'Offer reminder',
                createdAt: DateTime(2026, 12, 3),
                read: false,
                kind: 'promotion',
                offerCode: 'HELLO',
              ),
            ],
          ),
        ],
        child: const MaterialApp(
          home: Scaffold(body: OrderNotificationsPanel()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Birthday reminder'), findsOneWidget);
    expect(find.textContaining('Use code HELLO'), findsOneWidget);
  });
}
