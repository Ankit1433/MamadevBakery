import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/models.dart';
import '../../core/providers.dart';
import '../../data/records.dart';
import '../customer/localization.dart';

const _paymentBuildEnabled = bool.fromEnvironment('ENABLE_RAZORPAY');
final _idPattern = RegExp(r'^[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}$');
final _ticketPattern = RegExp(r'^[a-f0-9]{64}$');

bool isGatewayOrder(BakeryOrder order) =>
    order.fulfillment != Fulfillment.counter &&
    order.payment != PaymentMethod.cash;

final onlineCheckoutEnabledProvider = FutureProvider<bool>((ref) async {
  final client = ref.watch(connectedClientProvider);
  final user = ref.watch(userProvider).valueOrNull;
  if (!_paymentBuildEnabled || client == null || user == null) return false;
  try {
    return await client.rpc('razorpay_enabled') == true;
  } on PostgrestException {
    return false;
  }
});

final gatewayPaymentsProvider = Provider<GatewayPayments?>((ref) {
  final client = ref.watch(connectedClientProvider);
  return client == null ? null : GatewayPayments(client);
});

enum GatewayHandoffState { ready, pending, paid }

class GatewayHandoff {
  const GatewayHandoff(this.orderId, this.state, this.checkoutUrl);

  final String orderId;
  final GatewayHandoffState state;
  final Uri? checkoutUrl;

  Future<void> open() async {
    final url = checkoutUrl;
    if (url == null) return;
    final opened = await launchUrl(
      url,
      mode: LaunchMode.externalApplication,
      webOnlyWindowName: '_self',
    );
    if (!opened) {
      throw const BakeryException(
        'Could not open checkout. Resume payment from Orders.',
      );
    }
  }
}

class PaymentReservationClosed extends BakeryException {
  const PaymentReservationClosed()
    : super('This payment reservation has closed.');
}

class GatewayPayments {
  const GatewayPayments(this.client);

  final SupabaseClient client;

  Future<GatewayHandoff> prepare(CheckoutRequest request) async => _handoff(
    await _call({'action': 'prepare', 'checkout': writeRequest(request)}),
  );

  Future<GatewayHandoff> resume(String orderId) async =>
      _handoff(await _call({'action': 'resume', 'order_id': orderId}));

  Future<String> refund(String orderId) async {
    final result = await _call({'action': 'refund', 'order_id': orderId});
    final state = result['state'];
    if (state is String &&
        {'processed', 'queued', 'submitted', 'failed'}.contains(state)) {
      return state;
    }
    throw const BakeryException('Could not verify the refund status.');
  }

  Future<Map<String, dynamic>> _call(Map<String, dynamic> body) async {
    try {
      final response = await client.functions.invoke(
        'razorpay-checkout',
        body: body,
      );
      final data = response.data;
      if (data is Map<String, dynamic>) return data;
    } on FunctionException catch (error) {
      final details = error.details;
      if (details is Map && details['code'] == 'closed') {
        throw const PaymentReservationClosed();
      }
      final message = details is Map ? details['message'] : null;
      if (message is String && message.isNotEmpty && message.length <= 200) {
        throw BakeryException(message);
      }
    }
    throw const BakeryException(
      'Payment service is unavailable. Please try again.',
    );
  }

  GatewayHandoff _handoff(Map<String, dynamic> data) {
    final id = data['order_id'];
    final state = data['state'];
    if (id is! String || !_idPattern.hasMatch(id)) {
      throw const BakeryException('The online order could not be verified.');
    }
    if (state == 'paid') {
      return GatewayHandoff(id, GatewayHandoffState.paid, null);
    }
    if (state == 'pending') {
      return GatewayHandoff(id, GatewayHandoffState.pending, null);
    }
    final value = data['checkout_url'];
    final url = value is String ? Uri.tryParse(value) : null;
    if (state != 'ready' ||
        url == null ||
        !url.hasAuthority ||
        url.userInfo.isNotEmpty ||
        url.hasQuery ||
        !url.path.endsWith('/razorpay-checkout.html') ||
        !_ticketPattern.hasMatch(url.fragment) ||
        (url.scheme != 'https' &&
            !(url.scheme == 'http' &&
                {'localhost', '127.0.0.1', '::1'}.contains(url.host))) ||
        (kIsWeb && url.origin != Uri.base.origin)) {
      throw const BakeryException('The payment page could not be verified.');
    }
    return GatewayHandoff(id, GatewayHandoffState.ready, url);
  }
}

class ResumeOnlinePaymentButton extends ConsumerStatefulWidget {
  const ResumeOnlinePaymentButton({super.key, required this.order});

  final BakeryOrder order;

  @override
  ConsumerState<ResumeOnlinePaymentButton> createState() =>
      _ResumeOnlinePaymentButtonState();
}

class _ResumeOnlinePaymentButtonState
    extends ConsumerState<ResumeOnlinePaymentButton> {
  bool _busy = false;

  Future<void> _resume() async {
    final client = ref.read(gatewayPaymentsProvider);
    if (_busy || client == null) return;
    setState(() => _busy = true);
    try {
      final result = await client.resume(widget.order.id);
      await result.open();
      if (!mounted) return;
      switch (result.state) {
        case GatewayHandoffState.paid:
          ref.invalidate(ordersProvider);
        case GatewayHandoffState.pending:
          _show('Payment is being prepared. Please try again shortly.');
        case GatewayHandoffState.ready:
          break;
      }
    } on BakeryException catch (error) {
      if (error is PaymentReservationClosed && mounted) {
        ref.invalidate(ordersProvider);
      }
      _show(error.message);
    } catch (_) {
      _show('Could not resume payment. Please try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _show(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(cx(context, message))));
  }

  @override
  Widget build(BuildContext context) {
    if (!isGatewayOrder(widget.order) ||
        widget.order.paid ||
        widget.order.status != OrderStatus.awaitingConfirmation ||
        ref.watch(onlineCheckoutEnabledProvider).valueOrNull != true) {
      return const SizedBox.shrink();
    }
    return FilledButton.icon(
      onPressed: _busy ? null : _resume,
      icon: const Icon(Icons.payment_outlined),
      label: Text(cx(context, 'Resume online payment')),
    );
  }
}

class GatewayRefundButton extends ConsumerStatefulWidget {
  const GatewayRefundButton({super.key, required this.order});

  final BakeryOrder order;

  @override
  ConsumerState<GatewayRefundButton> createState() =>
      _GatewayRefundButtonState();
}

class _GatewayRefundButtonState extends ConsumerState<GatewayRefundButton> {
  bool _busy = false;

  Future<void> _refund() async {
    final client = ref.read(gatewayPaymentsProvider);
    if (client == null || _busy) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Request gateway refund?'),
        content: Text(
          'Return ${money(widget.order.quote.total)} using the original payment method.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Request refund'),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    setState(() => _busy = true);
    try {
      final state = await client.refund(widget.order.id);
      if (!mounted) return;
      ref.invalidate(adminOrdersProvider);
      _show(switch (state) {
        'processed' => 'Refund confirmed by Razorpay.',
        'failed' => 'The refund needs review in Razorpay.',
        _ =>
          'Refund requested. Its status will update after gateway confirmation.',
      });
    } on BakeryException catch (error) {
      _show(error.message);
    } catch (_) {
      _show('Could not verify the refund status. Check again before retrying.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _show(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    if (!isGatewayOrder(widget.order) ||
        !widget.order.paid ||
        !{
          OrderStatus.cancelled,
          OrderStatus.delivered,
        }.contains(widget.order.status) ||
        ref.watch(gatewayPaymentsProvider) == null) {
      return const SizedBox.shrink();
    }
    return OutlinedButton.icon(
      onPressed: _busy ? null : _refund,
      icon: const Icon(Icons.currency_rupee_outlined),
      label: const Text('Request Razorpay refund'),
    );
  }
}
