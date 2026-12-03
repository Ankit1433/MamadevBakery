import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/providers.dart';
import '../../core/routes.dart';
import 'localization.dart';
import 'widgets.dart';

const recoveryQueryKey = 'reset-password';

final customerPasswordRecoveryProvider = StreamProvider.autoDispose<bool>((
  ref,
) async* {
  final client = ref.watch(connectedClientProvider);
  if (!kIsWeb || client == null) {
    yield false;
    return;
  }
  await for (final state in client.auth.onAuthStateChange) {
    switch (state.event) {
      case AuthChangeEvent.passwordRecovery:
        yield state.session != null;
      case AuthChangeEvent.initialSession:
      case AuthChangeEvent.signedIn:
      case AuthChangeEvent.signedOut:
      case AuthChangeEvent.userUpdated:
        yield false;
      default:
        break;
    }
  }
});

class CustomerNewPasswordForm extends ConsumerStatefulWidget {
  const CustomerNewPasswordForm({super.key});

  @override
  ConsumerState<CustomerNewPasswordForm> createState() =>
      _CustomerNewPasswordFormState();
}

class _CustomerNewPasswordFormState
    extends ConsumerState<CustomerNewPasswordForm> {
  final _form = GlobalKey<FormState>();
  final _password = TextEditingController();
  bool _busy = false;
  bool _hidePassword = true;

  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy || !_form.currentState!.validate()) return;
    final client = ref.read(connectedClientProvider);
    if (client == null || client.auth.currentSession == null) return;
    final messenger = ScaffoldMessenger.of(context);
    final router = GoRouter.of(context);
    final updated = cx(context, 'Your password has been updated.');
    setState(() => _busy = true);
    try {
      await client.auth.updateUser(UserAttributes(password: _password.text));
      router.go(BakeryRoutes.profile);
      if (messenger.mounted) {
        messenger.showSnackBar(SnackBar(content: Text(updated)));
      }
    } on AuthException catch (error) {
      if (mounted) {
        notifyCustomer(
          context,
          cx(context, switch (error.code) {
            'weak_password' => 'Choose a stronger password.',
            'same_password' => 'Choose a different password.',
            _ =>
              'Your password could not be updated. Try requesting a new link.',
          }),
        );
      }
    } catch (_) {
      if (mounted) {
        notifyCustomer(
          context,
          cx(
            context,
            'Your password could not be updated. Try requesting a new link.',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _cancel() async {
    if (_busy) return;
    final client = ref.read(connectedClientProvider);
    final router = GoRouter.of(context);
    setState(() => _busy = true);
    try {
      await client?.auth.signOut();
    } catch (_) {
      // GoTrue clears the local session before its remote sign-out request.
    } finally {
      router.go(BakeryRoutes.profile);
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => BakeryPanel(
    child: AutofillGroup(
      child: Form(
        key: _form,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              cx(context, 'Set a new password'),
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 12),
            TextFormField(
              controller: _password,
              enabled: !_busy,
              obscureText: _hidePassword,
              autofillHints: const [AutofillHints.newPassword],
              textInputAction: TextInputAction.done,
              onFieldSubmitted: (_) => _submit(),
              decoration: InputDecoration(
                labelText: cx(context, 'New password'),
                suffixIcon: IconButton(
                  tooltip: cx(
                    context,
                    _hidePassword ? 'Show password' : 'Hide password',
                  ),
                  icon: Icon(
                    _hidePassword
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                  ),
                  onPressed: _busy
                      ? null
                      : () => setState(() => _hidePassword = !_hidePassword),
                ),
              ),
              validator: (value) => (value?.length ?? 0) < 8
                  ? cx(context, 'Use at least 8 characters.')
                  : null,
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: _busy ? null : _submit,
              child: Text(cx(context, 'Save password')),
            ),
            TextButton(
              onPressed: _busy ? null : _cancel,
              child: Text(cx(context, 'Cancel')),
            ),
            if (_busy) const LinearProgressIndicator(),
          ],
        ),
      ),
    ),
  );
}
