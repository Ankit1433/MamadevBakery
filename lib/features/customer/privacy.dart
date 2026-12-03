import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/models.dart';
import '../../core/providers.dart';
import 'cart_state.dart';
import 'localization.dart';
import 'widgets.dart';

final _deletionAvailable = FutureProvider.autoDispose.family<bool, String>((
  ref,
  accountId,
) async {
  final client = ref.watch(connectedClientProvider);
  if (client == null || client.auth.currentUser?.id != accountId) return false;
  return await client.rpc<bool>('customer_account_deletion_available');
});

class CustomerPrivacyPanel extends ConsumerStatefulWidget {
  const CustomerPrivacyPanel({super.key, required this.account});

  final BakeryUser account;

  @override
  ConsumerState<CustomerPrivacyPanel> createState() =>
      _CustomerPrivacyPanelState();
}

class _CustomerPrivacyPanelState extends ConsumerState<CustomerPrivacyPanel> {
  bool _busy = false;

  Future<void> _delete() async {
    final client = ref.read(connectedClientProvider);
    final account = widget.account;
    if (_busy || client == null || client.auth.currentUser?.id != account.id) {
      return;
    }
    final password = await showDialog<String>(
      context: context,
      builder: (_) => const _ConfirmDeletion(),
    );
    if (!mounted ||
        password == null ||
        client.auth.currentUser?.id != account.id) {
      return;
    }

    final messenger = ScaffoldMessenger.of(context);
    final cart = ref.read(cartProvider.notifier);
    final removed = cx(context, 'Your account has been deleted.');
    setState(() => _busy = true);
    try {
      final authentication = await client.auth.signInWithPassword(
        email: account.email,
        password: password,
      );
      if (authentication.user?.id != account.id) {
        throw const BakeryException('Sign in again to manage your account.');
      }
      await client.rpc<void>(
        'delete_customer_account',
        params: {'p_account_id': account.id},
      );
      if (client.auth.currentUser?.id == account.id) {
        cart.clear();
        try {
          // The remote account is gone. The SDK also clears the local session.
          await client.auth.signOut();
        } catch (_) {
          // A remote sign-out response cannot undo the completed deletion.
        }
      }
      if (messenger.mounted) {
        messenger.showSnackBar(SnackBar(content: Text(removed)));
      }
    } on AuthException catch (error) {
      _showError(switch (error.code) {
        'invalid_credentials' => 'Password incorrect. Please try again.',
        'over_request_rate_limit' =>
          'Too many attempts. Wait a few minutes and try again.',
        _ => 'Account deletion failed. Please try again.',
      });
    } on PostgrestException catch (error) {
      _showError(switch (error.code) {
        'PT409' =>
          'Resolve open orders and payments before deleting your account.',
        'PT422' => 'Confirm your password again to delete your account.',
        '42501' => 'Sign in again to manage your account.',
        _ => 'Account deletion failed. Please try again.',
      });
    } on BakeryException catch (error) {
      _showError(error.message);
    } catch (_) {
      _showError('Account deletion failed. Please try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _showError(String message) {
    if (mounted) notifyCustomer(context, cx(context, message));
  }

  @override
  Widget build(BuildContext context) {
    final available = ref.watch(_deletionAvailable(widget.account.id));
    if (available.valueOrNull != true) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: BakeryPanel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              cx(context, 'Privacy'),
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 10),
            OutlinedButton.icon(
              key: const ValueKey('delete-customer-account'),
              onPressed: _busy ? null : _delete,
              icon: const Icon(Icons.person_remove_outlined),
              label: Text(cx(context, 'Delete account')),
            ),
            if (_busy)
              LinearProgressIndicator(
                semanticsLabel: cx(context, 'Deleting your account…'),
              ),
          ],
        ),
      ),
    );
  }
}

class _ConfirmDeletion extends StatefulWidget {
  const _ConfirmDeletion();

  @override
  State<_ConfirmDeletion> createState() => _ConfirmDeletionState();
}

class _ConfirmDeletionState extends State<_ConfirmDeletion> {
  final _form = GlobalKey<FormState>();
  final _password = TextEditingController();

  void _confirm() {
    if (_form.currentState!.validate()) Navigator.pop(context, _password.text);
  }

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      scrollable: true,
      title: Text(cx(context, 'Delete your account?')),
      content: Form(
        key: _form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              cx(
                context,
                'This permanently removes your account, saved addresses, rewards and preferences. The bakery keeps sales records with your contact details removed. Finish any open orders or refunds first.',
              ),
            ),
            const SizedBox(height: 12),
            TextFormField(
              key: const ValueKey('account-deletion-password'),
              controller: _password,
              decoration: InputDecoration(labelText: cx(context, 'Password')),
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              textInputAction: TextInputAction.done,
              onFieldSubmitted: (_) => _confirm(),
              validator: (value) => (value?.isEmpty ?? true)
                  ? cx(context, 'Enter your password.')
                  : null,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(cx(context, 'Cancel')),
        ),
        FilledButton(
          key: const ValueKey('confirm-account-deletion'),
          onPressed: _confirm,
          child: Text(cx(context, 'Permanently delete')),
        ),
      ],
    );
  }
}
