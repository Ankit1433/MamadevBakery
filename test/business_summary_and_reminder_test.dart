import 'dart:async';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_bakery/core/models.dart';
import 'package:smart_bakery/core/providers.dart';
import 'package:smart_bakery/features/analytics/analytics_panel.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _account = 'a1400000-0000-4000-8000-000000000011';

void main() {
  testWidgets(
    'daily summary provides a legacy fallback on the hosted baseline',
    (tester) async {
      final calls = <String>[];
      final client = _RpcFixtureClient((name, _) {
        calls.add(name);
        if (name == 'get_bakery_business_day') {
          throw const PostgrestException(
            message: 'Fixture RPC missing',
            code: 'PGRST202',
          );
        }
        return {'enabled': true, 'net_revenue_paise': 23450};
      });
      await _mount(tester, client, const OwnerDailySummaryCard());

      expect(calls, ['get_bakery_business_day', 'get_bakery_owner_day']);
      expect(find.text('Net sales · ₹234.50'), findsOneWidget);
      expect(find.text('Export daily PDF'), findsNothing);
    },
  );

  testWidgets(
    'daily summary shows distinct sales, collections and PDF actions',
    (tester) async {
      final client = _RpcFixtureClient((name, _) {
        expect(name, 'get_bakery_business_day');
        return {
          'enabled': true,
          'net_revenue_paise': 23450,
          'gross_sales_paise': 24050,
          'cash_collections_paise': 14005,
          'upi_collections_paise': 10045,
        };
      });
      await _mount(tester, client, const OwnerDailySummaryCard());

      await tester.tap(find.text('Sales, collections and balances'));
      await tester.pumpAndSettle();
      expect(find.text('Total sales before refunds · ₹240.50'), findsOneWidget);
      expect(find.text('Cash collected · ₹140.05'), findsOneWidget);
      expect(find.text('UPI collected · ₹100.45'), findsOneWidget);
      expect(
        find.text('Estimated operating profit · Unavailable'),
        findsOneWidget,
      );
      late _PdfSaveFixture picker;
      final exportAction = find.text('Export daily PDF');
      await tester.ensureVisible(exportAction);
      await tester.runAsync(() async {
        picker = _PdfSaveFixture();
        FilePicker.platform = picker;
        await tester.tap(exportAction);
        await picker.finished.future.timeout(const Duration(seconds: 8));
      });
      await tester.pumpAndSettle();
      expect(
        picker.name,
        matches(RegExp(r'^bakery-daily-summary-\d{4}-\d{2}-\d{2}\.pdf$')),
      );
      expect(picker.data, isNotNull);
      expect(String.fromCharCodes(picker.data!.take(4)), '%PDF');
      expect(picker.data!.length, greaterThan(1000));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'reminder prepares the selected draft in the saved recipient language',
    (tester) async {
      Map<String, dynamic>? submitted;
      final client = _RpcFixtureClient((name, params) {
        if (name == 'prepare_shop_payment_reminder') {
          submitted = params;
          return {'locale': 'gu', 'outstanding': 12345, 'due_on': '2026-12-03'};
        }
        if (name == 'get_shop_payment_reminder_history') {
          return <String, Object?>{};
        }
        expect(name, 'list_shop_payment_reminders');
        return [
          {
            'party': 'customer',
            'target_id': _account,
            'label': 'Fixture buyer',
            'outstanding': 12345,
            'due_on': '2026-12-03',
            'manual_opt_in': true,
            'ready': submitted == null,
          },
        ];
      });
      await _mount(
        tester,
        client,
        const ShopPaymentRemindersPanel(languageCode: 'hi'),
      );

      expect(find.text('भुगतान अनुस्मारक'), findsOneWidget);
      await tester.tap(find.text('अनुस्मारक तैयार करें'));
      await tester.pumpAndSettle();

      expect(submitted, containsPair('p_party', 'customer'));
      expect(submitted, containsPair('p_target', _account));
      expect(submitted?['p_request_id'], matches(RegExp(r'^[0-9a-f-]{36}$')));
      expect(find.textContaining('તમારી બાકી ઉધારી ₹123.45'), findsOneWidget);
      expect(find.text('WhatsApp से साझा करें'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}

Future<void> _mount(
  WidgetTester tester,
  SupabaseClient client,
  Widget child,
) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        connectedClientProvider.overrideWithValue(client),
        userProvider.overrideWith(
          (ref) => Stream.value(
            const BakeryUser('fixture', 'owner@example.invalid', isAdmin: true),
          ),
        ),
      ],
      child: MaterialApp(
        home: Scaffold(body: SingleChildScrollView(child: child)),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

class _RpcFixtureClient implements SupabaseClient {
  const _RpcFixtureClient(this.respond);

  final Object? Function(String, Map<String, dynamic>?) respond;

  @override
  PostgrestFilterBuilder<T> rpc<T>(
    String fn, {
    Map<String, dynamic>? params,
    get = false,
  }) => _CompletedRpc(Future<T>.sync(() => respond(fn, params) as T));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _CompletedRpc<T> implements PostgrestFilterBuilder<T> {
  _CompletedRpc(this.result);

  final Future<T> result;

  @override
  Future<R> then<R>(FutureOr<R> Function(T) onValue, {Function? onError}) =>
      result.then(onValue, onError: onError);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _PdfSaveFixture extends FilePicker {
  String? name;
  Uint8List? data;
  final finished = Completer<void>();

  @override
  Future<String?> saveFile({
    String? dialogTitle,
    String? fileName,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Uint8List? bytes,
    bool lockParentWindow = false,
  }) async {
    name = fileName;
    data = bytes;
    finished.complete();
    return fileName;
  }
}
