import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/routes.dart';
import 'addresses.dart';
import 'widgets.dart';

class ProfileScreen extends ConsumerWidget {
  const ProfileScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final user = ref.watch(userProvider);
    final returnTo = GoRouterState.of(context).uri.queryParameters['returnTo'];
    final checkout = returnTo == BakeryRoutes.checkout;
    return CustomerPage(
      width: 800,
      children: [
        const PageHeading('Your profile'),
        user.when(
          data:
              (account) =>
                  account == null
                      ? _SignInForm(checkout: checkout)
                      : _AccountDetails(account: account, checkout: checkout),
          loading: CustomerLoading.new,
          error:
              (error, _) => CustomerError(
                error,
                retry: () => ref.invalidate(userProvider),
              ),
        ),
      ],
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
          _message =
              'Check your email for the confirmation link, then sign in.';
          _creating = false;
        });
      }
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _failed = true;
        _message = errorText(error);
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final demo = ref.watch(repositoryProvider).isDemo;
    return BakeryPanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            _creating ? 'Create your account' : 'Sign in',
            style: Theme.of(
              context,
            ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w800),
          ),
          const SizedBox(height: 5),
          Text(
            demo
                ? 'Demo mode uses sample accounts and stores orders on this device.'
                : 'Access your saved addresses and track your orders.',
            style: TextStyle(color: mutedColor(context)),
          ),
          const SizedBox(height: 16),
          if (demo) ...[
            FilledButton.icon(
              key: const ValueKey('demo-customer'),
              onPressed: _busy ? null : () => _submit(demo: true),
              icon: const Icon(Icons.person_outline),
              label: const Text('Use demo customer'),
            ),
            if (!widget.checkout) ...[
              const SizedBox(height: 8),
              OutlinedButton.icon(
                key: const ValueKey('demo-admin'),
                onPressed:
                    _busy ? null : () => _submit(demo: true, admin: true),
                icon: const Icon(Icons.store_outlined),
                label: const Text('Use demo admin'),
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
                        decoration: const InputDecoration(
                          labelText: 'Name',
                          counterText: '',
                        ),
                        validator:
                            (value) =>
                                (value?.trim().isEmpty ?? true)
                                    ? 'Enter your name.'
                                    : null,
                      ),
                      const SizedBox(height: 12),
                    ],
                    TextFormField(
                      controller: _email,
                      enabled: !_busy,
                      maxLength: 254,
                      keyboardType: TextInputType.emailAddress,
                      textInputAction: TextInputAction.next,
                      autofillHints: const [AutofillHints.email],
                      decoration: const InputDecoration(
                        labelText: 'Email',
                        counterText: '',
                      ),
                      validator:
                          (value) =>
                              !RegExp(
                                    r'^[^\s@]+@[^\s@]+\.[^\s@]+$',
                                  ).hasMatch(value?.trim() ?? '')
                                  ? 'Enter a valid email address.'
                                  : null,
                    ),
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
                        labelText: 'Password',
                        suffixIcon: IconButton(
                          onPressed:
                              () => setState(
                                () => _hidePassword = !_hidePassword,
                              ),
                          tooltip:
                              _hidePassword ? 'Show password' : 'Hide password',
                          icon: Icon(
                            _hidePassword
                                ? Icons.visibility_outlined
                                : Icons.visibility_off_outlined,
                          ),
                        ),
                      ),
                      validator: (value) {
                        if (value == null || value.isEmpty) {
                          return 'Enter your password.';
                        }
                        if (_creating && value.length < 8) {
                          return 'Use at least 8 characters.';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 16),
                    FilledButton(
                      key: const ValueKey('profile-submit'),
                      onPressed: _busy ? null : _submit,
                      child: Text(_creating ? 'Create account' : 'Sign in'),
                    ),
                    TextButton(
                      onPressed:
                          _busy
                              ? null
                              : () => setState(() {
                                _creating = !_creating;
                                _message = null;
                              }),
                      child: Text(
                        _creating
                            ? 'I already have an account'
                            : 'Create an account',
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
                color:
                    _failed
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
      builder:
          (context) => AlertDialog(
            title: const Text('Remove saved address?'),
            content: Text('Remove ${address.label} from your saved addresses.'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Remove'),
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
                  user.name.isEmpty ? 'Bakery customer' : user.name,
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
                      child: const Text('Return to checkout'),
                    ),
                  if (user.isAdmin)
                    FilledButton.icon(
                      onPressed: () => context.go(BakeryRoutes.admin),
                      icon: const Icon(Icons.dashboard_outlined),
                      label: const Text('Admin dashboard'),
                    ),
                  OutlinedButton.icon(
                    onPressed: _signingOut ? null : _signOut,
                    icon: const Icon(Icons.logout),
                    label: Text(_signingOut ? 'Signing out…' : 'Sign out'),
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
                    'Saved addresses',
                    style: Theme.of(context).textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  TextButton.icon(
                    key: const ValueKey('address-add'),
                    onPressed: () => editCustomerAddress(context),
                    icon: const Icon(Icons.add),
                    label: const Text('Add address'),
                  ),
                ],
              ),
              ref
                  .watch(addressesProvider)
                  .when(
                    data:
                        (items) =>
                            items.isEmpty
                                ? Text(
                                  'Save an address for local delivery.',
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
                                          tooltip: 'Address options',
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
                                          itemBuilder:
                                              (_) => const [
                                                PopupMenuItem(
                                                  value: 'edit',
                                                  child: Text('Edit'),
                                                ),
                                                PopupMenuItem(
                                                  value: 'remove',
                                                  child: Text('Remove'),
                                                ),
                                              ],
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                    loading: () => const LinearProgressIndicator(),
                    error:
                        (error, _) => CustomerError(
                          error,
                          retry: () => ref.invalidate(addressesProvider),
                        ),
                  ),
            ],
          ),
        ),
        if (hasWhatsAppSupport) ...[
          const SizedBox(height: 16),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: () => contactBakery(context),
              icon: const Icon(Icons.chat_outlined),
              label: const Text('WhatsApp support'),
            ),
          ),
        ],
      ],
    );
  }
}

String get _whatsAppNumber => supportWhatsApp.replaceAll(RegExp(r'\D'), '');

bool get hasWhatsAppSupport =>
    _whatsAppNumber.length >= 10 && _whatsAppNumber.length <= 15;

Future<void> contactBakery(BuildContext context, {String? orderId}) async {
  if (!hasWhatsAppSupport) return;
  final message =
      orderId == null
          ? 'Hello, I have a question for the bakery.'
          : 'Hello, I have a question about order #${orderNumber(orderId)}.';
  try {
    final opened = await launchUrl(
      Uri.https('wa.me', '/$_whatsAppNumber', {'text': message}),
      mode: LaunchMode.externalApplication,
    );
    if (!opened && context.mounted) {
      notifyCustomer(context, 'WhatsApp could not be opened.');
    }
  } catch (_) {
    if (context.mounted) {
      notifyCustomer(context, 'WhatsApp could not be opened.');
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
