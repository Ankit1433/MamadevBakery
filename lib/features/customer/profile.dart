import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/routes.dart';
import '../notifications/notification_widgets.dart';
import '../notifications/push.dart';
import 'addresses.dart';
import 'appearance.dart';
import 'install_tile.dart';
import 'localization.dart';
import 'password_recovery.dart';
import 'privacy.dart';
import 'widgets.dart';

class ProfileScreen extends ConsumerWidget {
  const ProfileScreen({super.key, this.growthPanel});
  final Widget? growthPanel;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(userProvider);
    final query = GoRouterState.of(context).uri.queryParameters;
    final returnTo = query['returnTo'];
    final checkout = returnTo == BakeryRoutes.checkout;
    final recovery = ref.watch(customerPasswordRecoveryProvider);
    return CustomerPage(
      width: 800,
      children: [
        PageHeading(cx(context, 'Your profile')),
        const _CustomerLanguagePicker(),
        const SizedBox(height: 14),
        if (recovery.valueOrNull == true)
          const CustomerNewPasswordForm()
        else ...[
          if (kIsWeb &&
              query[recoveryQueryKey] == 'true' &&
              !recovery.isLoading)
            Padding(
              padding: const EdgeInsets.only(bottom: 14),
              child: CustomerNotice(
                icon: Icons.info_outline,
                message: cx(
                  context,
                  'Open a new password reset link in the browser that requested it.',
                ),
              ),
            ),
          user.when(
            data: (account) => account == null
                ? _SignInForm(checkout: checkout)
                : _AccountDetails(account: account, checkout: checkout),
            loading: CustomerLoading.new,
            error: (error, _) =>
                CustomerError(error, retry: () => ref.invalidate(userProvider)),
          ),
        ],
        if (recovery.valueOrNull != true &&
            user.valueOrNull != null &&
            growthPanel != null) ...[
          const SizedBox(height: 14),
          growthPanel!,
        ],
        const SizedBox(height: 14),
        const CustomerAppearancePicker(),
        const SizedBox(height: 14),
        const BakeryInstallTile(),
        if (hasWhatsAppSupport(ref.watch(storeWhatsAppProvider))) ...[
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: () => contactBakery(
                context,
                number: ref.read(storeWhatsAppProvider),
              ),
              icon: const Icon(Icons.chat_outlined),
              label: Text(cx(context, 'WhatsApp support')),
            ),
          ),
        ],
      ],
    );
  }
}

class _CustomerLanguagePicker extends ConsumerWidget {
  const _CustomerLanguagePicker();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selected = ref.watch(customerLocaleProvider);
    const labels = ['English', 'ગુજરાતી', 'हिन्दी'];
    return BakeryPanel(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        children: [
          Text(
            cx(context, 'Language'),
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
          for (final entry in customerLocales.indexed)
            ChoiceChip(
              key: ValueKey('customer-language-${entry.$2.languageCode}'),
              label: Text(labels[entry.$1]),
              selected: selected == entry.$2,
              onSelected: (_) =>
                  ref.read(customerLocaleProvider.notifier).setLocale(entry.$2),
            ),
        ],
      ),
    );
  }
}

class _SignInForm extends ConsumerStatefulWidget {
  const _SignInForm({required this.checkout});
  final bool checkout;

  @override
  ConsumerState<_SignInForm> createState() => _SignInFormState();
}

class _SignInFormState extends ConsumerState<_SignInForm> {
  final _form = GlobalKey<FormState>();
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _name = TextEditingController();
  bool _creating = false;
  bool _recovering = false;
  bool _busy = false;
  bool _hidePassword = true;
  String? _message;
  bool _failed = false;

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    _name.dispose();
    super.dispose();
  }

  Future<void> _submit({bool? demo, bool admin = false}) async {
    if (_busy || (demo != true && !_form.currentState!.validate())) return;
    final repository = ref.read(repositoryProvider);
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      if (demo == true) {
        await repository.signInDemo(admin: admin);
      } else if (_recovering) {
        await _sendRecoveryEmail();
        return;
      } else if (_creating) {
        await repository.signUp(
          _email.text.trim(),
          _password.text,
          _name.text.trim(),
        );
      } else {
        await repository.signIn(_email.text.trim(), _password.text);
      }
      if (!mounted) return;
      if (repository.currentUser != null) {
        if (widget.checkout && !admin) {
          _returnToCheckout(context);
        } else if (admin) {
          context.go(BakeryRoutes.admin);
        }
      } else {
        setState(() {
          _failed = false;
          _message = cx(
            context,
            'Check your email for the confirmation link, then sign in.',
          );
          _creating = false;
        });
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _failed = true;
        _message = cx(context, errorText(error));
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _sendRecoveryEmail() async {
    final client = ref.read(connectedClientProvider);
    if (!kIsWeb || client == null) return;
    final location = Uri.base;
    final callback = Uri(
      scheme: location.scheme,
      host: location.host,
      port: location.hasPort ? location.port : null,
      path: location.path,
      fragment: '${BakeryRoutes.profile}?$recoveryQueryKey=true',
    );
    try {
      await client.auth.resetPasswordForEmail(
        _email.text.trim(),
        redirectTo: callback.toString(),
      );
    } on AuthException catch (error) {
      if (!mounted) return;
      switch (error.code) {
        case 'over_email_send_rate_limit':
        case 'over_request_rate_limit':
          setState(() {
            _failed = true;
            _message = cx(
              context,
              'Too many attempts. Wait a few minutes and try again.',
            );
          });
          return;
        case 'user_not_found':
        case 'email_address_not_authorized':
          break;
        default:
          setState(() {
            _failed = true;
            _message = cx(
              context,
              'The reset link could not be sent. Please try again.',
            );
          });
          return;
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _failed = true;
          _message = cx(
            context,
            'The reset link could not be sent. Please try again.',
          );
        });
      }
      return;
    }
    if (!mounted) return;
    setState(() {
      _failed = false;
      _message = cx(
        context,
        'If the address is registered, open the email link in this browser.',
      );
    });
  }

  void _toggleRecovery() {
    setState(() {
      _password.clear();
      _recovering = !_recovering;
      _message = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final demo = ref.watch(repositoryProvider).isDemo;
    final canRecover = kIsWeb && ref.watch(connectedClientProvider) != null;
    return BakeryPanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            _recovering
                ? cx(context, 'Reset your password')
                : _creating
                ? cx(context, 'Create your account')
                : cx(context, 'Sign in'),
            style: Theme.of(
              context,
            ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 5),
          Text(
            _recovering
                ? cx(
                    context,
                    'Enter the email address for your bakery account.',
                  )
                : demo
                ? cx(
                    context,
                    'Demo mode uses sample accounts and stores orders on this device.',
                  )
                : cx(
                    context,
                    'Access your saved addresses and track your orders.',
                  ),
            style: TextStyle(color: mutedColor(context)),
          ),
          const SizedBox(height: 16),
          if (demo) ...[
            FilledButton.icon(
              key: const ValueKey('demo-customer'),
              onPressed: _busy ? null : () => _submit(demo: true),
              icon: const Icon(Icons.person_outline),
              label: Text(cx(context, 'Use demo customer')),
            ),
            if (!widget.checkout) ...[
              const SizedBox(height: 8),
              OutlinedButton.icon(
                key: const ValueKey('demo-admin'),
                onPressed: _busy
                    ? null
                    : () => _submit(demo: true, admin: true),
                icon: const Icon(Icons.store_outlined),
                label: Text(cx(context, 'Use demo admin')),
              ),
            ],
          ] else
            AutofillGroup(
              child: Form(
                key: _form,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_creating) ...[
                      TextFormField(
                        controller: _name,
                        enabled: !_busy,
                        maxLength: 80,
                        textInputAction: TextInputAction.next,
                        autofillHints: const [AutofillHints.name],
                        decoration: InputDecoration(
                          labelText: cx(context, 'Name'),
                          counterText: '',
                        ),
                        validator: (value) => (value?.trim().isEmpty ?? true)
                            ? cx(context, 'Enter your name.')
                            : null,
                      ),
                      const SizedBox(height: 12),
                    ],
                    TextFormField(
                      controller: _email,
                      enabled: !_busy,
                      maxLength: 254,
                      keyboardType: TextInputType.emailAddress,
                      textInputAction: _recovering
                          ? TextInputAction.done
                          : TextInputAction.next,
                      onFieldSubmitted: _recovering ? (_) => _submit() : null,
                      autofillHints: const [AutofillHints.email],
                      decoration: InputDecoration(
                        labelText: cx(context, 'Email'),
                        counterText: '',
                      ),
                      validator: (value) =>
                          !RegExp(
                            r'^[^\s@]+@[^\s@]+\.[^\s@]+$',
                          ).hasMatch(value?.trim() ?? '')
                          ? cx(context, 'Enter a valid email address.')
                          : null,
                    ),
                    if (!_recovering) ...[
                      const SizedBox(height: 12),
                      TextFormField(
                        controller: _password,
                        enabled: !_busy,
                        obscureText: _hidePassword,
                        autofillHints: [
                          _creating
                              ? AutofillHints.newPassword
                              : AutofillHints.password,
                        ],
                        textInputAction: TextInputAction.done,
                        onFieldSubmitted: (_) => _submit(),
                        decoration: InputDecoration(
                          labelText: cx(context, 'Password'),
                          suffixIcon: IconButton(
                            onPressed: () =>
                                setState(() => _hidePassword = !_hidePassword),
                            tooltip: _hidePassword
                                ? cx(context, 'Show password')
                                : cx(context, 'Hide password'),
                            icon: Icon(
                              _hidePassword
                                  ? Icons.visibility_outlined
                                  : Icons.visibility_off_outlined,
                            ),
                          ),
                        ),
                        validator: (value) {
                          if (value == null || value.isEmpty) {
                            return cx(context, 'Enter your password.');
                          }
                          if (_creating && value.length < 8) {
                            return cx(context, 'Use at least 8 characters.');
                          }
                          return null;
                        },
                      ),
                    ],
                    const SizedBox(height: 16),
                    FilledButton(
                      key: const ValueKey('profile-submit'),
                      onPressed: _busy ? null : _submit,
                      child: Text(
                        _recovering
                            ? cx(context, 'Send reset link')
                            : _creating
                            ? cx(context, 'Create account')
                            : cx(context, 'Sign in'),
                      ),
                    ),
                    if (!_recovering)
                      TextButton(
                        onPressed: _busy
                            ? null
                            : () => setState(() {
                                _creating = !_creating;
                                _message = null;
                              }),
                        child: Text(
                          _creating
                              ? cx(context, 'I already have an account')
                              : cx(context, 'Create an account'),
                        ),
                      ),
                    if (canRecover && !_creating)
                      TextButton(
                        onPressed: _busy ? null : _toggleRecovery,
                        child: Text(
                          cx(
                            context,
                            _recovering
                                ? 'Return to sign in'
                                : 'Forgot password?',
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          if (_busy) ...[
            const SizedBox(height: 12),
            const LinearProgressIndicator(),
          ],
          if (_message != null) ...[
            const SizedBox(height: 11),
            Text(
              _message!,
              style: TextStyle(
                color: _failed
                    ? Theme.of(context).colorScheme.error
                    : mutedColor(context),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _AccountDetails extends ConsumerStatefulWidget {
  const _AccountDetails({required this.account, required this.checkout});
  final BakeryUser account;
  final bool checkout;

  @override
  ConsumerState<_AccountDetails> createState() => _AccountDetailsState();
}

class _AccountDetailsState extends ConsumerState<_AccountDetails> {
  bool _signingOut = false;
  String? _deleting;

  Future<void> _signOut() async {
    setState(() => _signingOut = true);
    try {
      final push = ref.read(pushServiceProvider);
      if (push != null) await push.disableForSignOut(widget.account.id);
      if (!mounted) return;
      await ref.read(repositoryProvider).signOut();
      if (mounted) context.go(BakeryRoutes.profile);
    } catch (error) {
      if (!mounted) return;
      setState(() => _signingOut = false);
      notifyCustomer(context, errorText(error));
    }
  }

  Future<void> _delete(Address address) async {
    final accepted = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(cx(context, 'Remove saved address?')),
        content: Text(
          cx(context, 'Remove {name} from your saved addresses.', {
            'name': address.label,
          }),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(cx(context, 'Cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(cx(context, 'Remove')),
          ),
        ],
      ),
    );
    if (!mounted || accepted != true) return;
    setState(() => _deleting = address.id);
    try {
      await ref.read(repositoryProvider).deleteAddress(address.id);
      if (mounted) ref.invalidate(addressesProvider);
    } catch (error) {
      if (mounted) notifyCustomer(context, errorText(error));
    } finally {
      if (mounted) setState(() => _deleting = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = widget.account;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        BakeryPanel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const CircleAvatar(child: Icon(Icons.person_outline)),
                title: Text(
                  user.name.isEmpty
                      ? cx(context, 'Bakery customer')
                      : user.name,
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
                subtitle: Text(user.email),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 9,
                runSpacing: 6,
                children: [
                  if (widget.checkout)
                    FilledButton(
                      onPressed: () => _returnToCheckout(context),
                      child: Text(cx(context, 'Return to checkout')),
                    ),
                  if (user.isAdmin)
                    FilledButton.icon(
                      onPressed: () => context.go(BakeryRoutes.admin),
                      icon: const Icon(Icons.dashboard_outlined),
                      label: Text(cx(context, 'Admin dashboard')),
                    ),
                  OutlinedButton.icon(
                    onPressed: _signingOut ? null : _signOut,
                    icon: const Icon(Icons.logout),
                    label: Text(
                      _signingOut
                          ? cx(context, 'Signing out…')
                          : cx(context, 'Sign out'),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 15),
        BakeryPanel(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: 12,
                runSpacing: 4,
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Text(
                    cx(context, 'Saved addresses'),
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  TextButton.icon(
                    key: const ValueKey('address-add'),
                    onPressed: () => editCustomerAddress(context),
                    icon: const Icon(Icons.add),
                    label: Text(cx(context, 'Add address')),
                  ),
                ],
              ),
              ref
                  .watch(addressesProvider)
                  .when(
                    data: (items) => items.isEmpty
                        ? Text(
                            cx(context, 'Save an address for local delivery.'),
                            style: TextStyle(color: mutedColor(context)),
                          )
                        : Column(
                            children: [
                              for (final address in items) ...[
                                Divider(
                                  color: borderColor(context),
                                  height: 18,
                                ),
                                ListTile(
                                  contentPadding: EdgeInsets.zero,
                                  leading: const Icon(
                                    Icons.location_on_outlined,
                                  ),
                                  title: Text(
                                    address.label,
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                  subtitle: Text(
                                    '${address.line}\n${address.phone}',
                                  ),
                                  trailing: PopupMenuButton<String>(
                                    tooltip: cx(context, 'Address options'),
                                    enabled: _deleting == null,
                                    onSelected: (selection) {
                                      if (selection == 'edit') {
                                        editCustomerAddress(
                                          context,
                                          address: address,
                                        );
                                      } else {
                                        _delete(address);
                                      }
                                    },
                                    itemBuilder: (_) => [
                                      PopupMenuItem(
                                        value: 'edit',
                                        child: Text(cx(context, 'Edit')),
                                      ),
                                      PopupMenuItem(
                                        value: 'remove',
                                        child: Text(cx(context, 'Remove')),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ],
                          ),
                    loading: () => const LinearProgressIndicator(),
                    error: (error, _) => CustomerError(
                      error,
                      retry: () => ref.invalidate(addressesProvider),
                    ),
                  ),
            ],
          ),
        ),
        const OrderNotificationsPanel(),
        if (!user.isAdmin && ref.watch(connectedClientProvider) != null)
          CustomerPrivacyPanel(key: ValueKey(user.id), account: user),
      ],
    );
  }
}

String _whatsAppNumber(String raw) => raw.replaceAll(RegExp(r'\D'), '');

bool hasWhatsAppSupport(String raw) {
  final number = _whatsAppNumber(raw);
  return number.length >= 10 && number.length <= 15;
}

Future<void> contactBakery(
  BuildContext context, {
  required String number,
  String? orderId,
}) async {
  if (!hasWhatsAppSupport(number)) return;
  final message = orderId == null
      ? cx(context, 'Hello, I have a question for the bakery.')
      : cx(context, 'Hello, I have a question about order #{reference}.', {
          'reference': orderNumber(orderId),
        });
  try {
    final opened = await launchUrl(
      Uri.https('wa.me', '/${_whatsAppNumber(number)}', {'text': message}),
      mode: LaunchMode.externalApplication,
    );
    if (!opened && context.mounted) {
      notifyCustomer(context, cx(context, 'WhatsApp could not be opened.'));
    }
  } catch (_) {
    if (context.mounted) {
      notifyCustomer(context, cx(context, 'WhatsApp could not be opened.'));
    }
  }
}

void _returnToCheckout(BuildContext context) {
  if (context.canPop()) {
    context.pop();
  } else {
    context.go(BakeryRoutes.checkout);
  }
}
