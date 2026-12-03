import 'dart:math' as math;
import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart'
    show kIsWeb, defaultTargetPlatform, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/design.dart';
import '../../core/models.dart';
import '../../core/providers.dart';
import '../../core/routes.dart';
import '../../data/records.dart' show readOrder;
import '../analytics/analytics_panel.dart';
import '../customer/localization.dart';
import '../delivery/delivery_gateway.dart';
import '../pos/android_print.dart';
import '../pos/offline_counter.dart';
import '../pos/pos_documents.dart';
import 'catalogue_xlsx.dart';

part 'dashboard.dart';
part 'catalogue.dart';
part 'stock_history.dart';
part 'orders.dart';
part 'sales.dart';
part 'advanced_pos.dart';
part 'retail_checkout.dart';
part 'retail_feature_setting.dart';
part 'translations.dart';
part 'shop_operations.dart';
part 'shop_accounting.dart';
part 'cash_drawer.dart';
part 'shop_settings.dart';
part 'receipts.dart';
part 'delivery_reports.dart';
part 'delivery_operations.dart';

enum _Section {
  dashboard('Overview', Icons.dashboard_outlined),
  orders('Orders', Icons.receipt_long_outlined),
  products('Products', Icons.bakery_dining_outlined),
  inventory('Inventory', Icons.inventory_2_outlined),
  delivery('Delivery', Icons.local_shipping_outlined),
  counter('Counter billing', Icons.point_of_sale_outlined),
  purchases('Purchases', Icons.local_mall_outlined),
  accounting('Accounting', Icons.account_balance_outlined),
  cashClose('Cash close', Icons.account_balance_wallet_outlined),
  reports('Reports', Icons.bar_chart_outlined),
  analytics('Analytics', Icons.insights_outlined),
  growth('Growth', Icons.trending_up),
  settings('Store settings', Icons.settings_outlined);

  const _Section(this.label, this.icon);
  final String label;
  final IconData icon;
}

class AdminScreen extends ConsumerWidget {
  const AdminScreen({this.growthPanel, this.onlineRefundAction, super.key});

  final Widget Function(bool gujarati)? growthPanel;
  final Widget Function(BakeryOrder order)? onlineRefundAction;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final repository = ref.watch(repositoryProvider);
    final language = ref.watch(customerLocaleProvider).languageCode;
    final copy = _Copy(language == 'gu', hindi: language == 'hi');
    return ref
        .watch(userProvider)
        .when(
          loading: () =>
              const Scaffold(body: Center(child: CircularProgressIndicator())),
          error: (error, _) => _OfflineCounterFallback(
            error: error,
            fallback: Scaffold(
              body: Center(
                child: _Retry(
                  error: error,
                  retry: () => ref.invalidate(userProvider),
                  copy: copy,
                ),
              ),
            ),
          ),
          data: (user) {
            if (user?.isAdmin == true) {
              return _AdminConsole(
                key: ValueKey(user!.id),
                user: user,
                growthPanel: growthPanel,
                onlineRefundAction: onlineRefundAction,
              );
            }
            return Scaffold(
              body: Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 440),
                    child: _Panel(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Icon(Icons.lock_outline, size: 32),
                          const SizedBox(height: 16),
                          Text(
                            copy('Store management'),
                            style: Theme.of(context).textTheme.headlineSmall,
                          ),
                          const SizedBox(height: 8),
                          Text(
                            copy(
                              user == null
                                  ? 'Sign in with a staff account to manage the bakery.'
                                  : 'This account does not have staff access.',
                            ),
                          ),
                          const SizedBox(height: 20),
                          Wrap(
                            spacing: 10,
                            runSpacing: 10,
                            children: [
                              FilledButton(
                                onPressed: () => context.go(
                                  '${BakeryRoutes.profile}?returnTo=${BakeryRoutes.admin}',
                                ),
                                child: Text(copy('Go to account')),
                              ),
                              if (repository.isDemo)
                                OutlinedButton(
                                  onPressed: () => _perform(
                                    context,
                                    () => repository.signInDemo(admin: true),
                                  ),
                                  child: Text(copy('Open staff demo')),
                                ),
                              TextButton(
                                onPressed: () => context.go(BakeryRoutes.home),
                                child: Text(copy('Back to shop')),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        );
  }
}

class _AdminConsole extends ConsumerStatefulWidget {
  const _AdminConsole({
    required this.user,
    required this.growthPanel,
    required this.onlineRefundAction,
    super.key,
  });

  final BakeryUser user;
  final Widget Function(bool gujarati)? growthPanel;
  final Widget Function(BakeryOrder order)? onlineRefundAction;

  @override
  ConsumerState<_AdminConsole> createState() => _AdminConsoleState();
}

class _AdminConsoleState extends ConsumerState<_AdminConsole> {
  _Section _active = _Section.dashboard;

  @override
  Widget build(BuildContext context) {
    final language = ref.watch(customerLocaleProvider).languageCode;
    final copy = _Copy(language == 'gu', hindi: language == 'hi');
    final isDemo = ref.watch(repositoryProvider).isDemo;
    final wide = MediaQuery.sizeOf(context).width >= 1020;
    void select(_Section section) => setState(() => _active = section);

    Widget links({required bool inDrawer}) => _AdminLinks(
      selected: _active,
      copy: copy,
      isDemo: isDemo,
      storeName: ref.watch(storeNameProvider),
      showGrowth: widget.growthPanel != null,
      onSelect: (section) {
        if (inDrawer) Navigator.of(context).pop();
        select(section);
      },
      onShop: () => context.go(BakeryRoutes.home),
    );

    return Scaffold(
      drawer: wide ? null : Drawer(width: 250, child: links(inDrawer: true)),
      body: SafeArea(
        child: Row(
          children: [
            if (wide) SizedBox(width: 238, child: links(inDrawer: false)),
            Expanded(
              child: Column(
                children: [
                  _AdminTopBar(
                    wide: wide,
                    copy: copy,
                    name: widget.user.name.isEmpty
                        ? widget.user.email
                        : widget.user.name,
                    section: _active,
                    language: language,
                    onLocale: (code) => ref
                        .read(customerLocaleProvider.notifier)
                        .setLocale(Locale(code)),
                    onSignOut: () =>
                        _perform(context, ref.read(repositoryProvider).signOut),
                  ),
                  Expanded(
                    child: SingleChildScrollView(
                      key: PageStorageKey(_active),
                      padding: EdgeInsets.fromLTRB(
                        wide ? 34 : 16,
                        24,
                        wide ? 34 : 16,
                        32,
                      ),
                      child: Align(
                        alignment: Alignment.topCenter,
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 1250),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              switch (_active) {
                                _Section.dashboard => _Dashboard(
                                  copy: copy,
                                  onSelect: select,
                                  onlineRefundAction: widget.onlineRefundAction,
                                ),
                                _Section.orders => _Orders(
                                  copy: copy,
                                  onlineRefundAction: widget.onlineRefundAction,
                                ),
                                _Section.products => _Catalogue(copy: copy),
                                _Section.inventory => _Catalogue(
                                  copy: copy,
                                  inventory: true,
                                ),
                                _Section.delivery => _DeliveryOperations(
                                  copy: copy,
                                ),
                                _Section.counter => Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    _Counter(copy: copy),
                                    const SizedBox(height: 12),
                                    _AdvancedPosPanel(copy: copy),
                                  ],
                                ),
                                _Section.purchases => _ShopPurchases(
                                  copy: copy,
                                ),
                                _Section.cashClose => _CashDrawer(copy: copy),
                                _Section.accounting => Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    _OwnerHelp.accounting(copy),
                                    _ShopAccounting(copy: copy),
                                  ],
                                ),
                                _Section.reports => _Reports(copy: copy),
                                _Section.analytics => AnalyticsPanel(
                                  gujarati: copy.gujarati,
                                  languageCode: language,
                                ),
                                _Section.settings => Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    _ShopSettings(copy: copy),
                                    _RetailFeatureSetting(copy: copy),
                                  ],
                                ),
                                _Section.growth =>
                                  widget.growthPanel?.call(copy.gujarati) ??
                                      _ConnectOperations(copy: copy),
                              },
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AdminLinks extends StatelessWidget {
  const _AdminLinks({
    required this.selected,
    required this.copy,
    required this.onSelect,
    required this.onShop,
    required this.isDemo,
    required this.storeName,
    required this.showGrowth,
  });

  final _Section selected;
  final _Copy copy;
  final ValueChanged<_Section> onSelect;
  final VoidCallback onShop;
  final bool isDemo, showGrowth;
  final String storeName;

  @override
  Widget build(BuildContext context) => Material(
    color: BakeryColors.chocolate,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 24, 16, 16),
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: BakeryColors.peach,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Icon(
                    Icons.bakery_dining_outlined,
                    color: BakeryColors.chocolate,
                  ),
                ),
              ),
              const SizedBox(height: 14),
              Text(
                storeName,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 20,
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (isDemo) ...[
                const SizedBox(height: 5),
                Text(
                  copy('Local demo'),
                  style: const TextStyle(color: Color(0xFFFFB49A)),
                ),
              ],
              const SizedBox(height: 24),
              for (final section in _Section.values.where(
                (section) => showGrowth || section != _Section.growth,
              ))
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: ListTile(
                    dense: true,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    selected: selected == section,
                    selectedColor: BakeryColors.chocolate,
                    selectedTileColor: BakeryColors.peach,
                    textColor: const Color(0xFFE9D7CE),
                    iconColor: const Color(0xFFE9D7CE),
                    leading: Icon(section.icon),
                    title: Text(copy(section.label)),
                    onTap: () => onSelect(section),
                  ),
                ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.all(16),
          child: ListTile(
            onTap: onShop,
            iconColor: const Color(0xFFE9D7CE),
            textColor: const Color(0xFFE9D7CE),
            leading: const Icon(Icons.storefront_outlined),
            title: Text(copy('Back to shop')),
          ),
        ),
      ],
    ),
  );
}

class _AdminTopBar extends StatelessWidget {
  const _AdminTopBar({
    required this.wide,
    required this.copy,
    required this.name,
    required this.section,
    required this.language,
    required this.onLocale,
    required this.onSignOut,
  });

  final bool wide;
  final _Copy copy;
  final String name;
  final _Section section;
  final String language;
  final ValueChanged<String> onLocale;
  final VoidCallback onSignOut;

  @override
  Widget build(BuildContext context) {
    final compactLanguage =
        MediaQuery.sizeOf(context).width <
        310 * (MediaQuery.textScalerOf(context).scale(14) / 14);
    const languages = {'en': 'English', 'gu': 'ગુજરાતી', 'hi': 'हिन्दी'};
    return Material(
      color: _panelColor(context),
      child: Padding(
        padding: EdgeInsets.symmetric(horizontal: wide ? 28 : 12, vertical: 9),
        child: Row(
          children: [
            if (!wide)
              Builder(
                builder: (context) => IconButton(
                  tooltip: copy('Open menu'),
                  icon: const Icon(Icons.menu),
                  onPressed: () => Scaffold.of(context).openDrawer(),
                ),
              ),
            Expanded(
              child: Text(
                copy(wide ? 'Store management' : section.label),
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            PopupMenuButton<String>(
              initialValue: language,
              tooltip: copy('Language'),
              onSelected: onLocale,
              itemBuilder: (_) => [
                for (final entry in languages.entries)
                  PopupMenuItem(value: entry.key, child: Text(entry.value)),
              ],
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: compactLanguage
                    ? const Icon(Icons.translate)
                    : Text(languages[language] ?? languages['en']!),
              ),
            ),
            if (wide)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 180),
                  child: Text(name, overflow: TextOverflow.ellipsis),
                ),
              ),
            IconButton(
              onPressed: onSignOut,
              tooltip: copy('Sign out'),
              icon: const Icon(Icons.logout),
            ),
          ],
        ),
      ),
    );
  }
}

Color _panelColor(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark
    ? const Color(0xFF302421)
    : BakeryColors.paper;

Color _borderColor(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark
    ? const Color(0xFF57443E)
    : BakeryColors.line;

class _Panel extends StatelessWidget {
  const _Panel({
    required this.child,
    this.padding = const EdgeInsets.all(18),
    super.key,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) => Material(
    color: _panelColor(context),
    shape: RoundedRectangleBorder(
      side: BorderSide(color: _borderColor(context)),
      borderRadius: BorderRadius.circular(16),
    ),
    clipBehavior: Clip.antiAlias,
    child: Padding(padding: padding, child: child),
  );
}

class _Heading extends StatelessWidget {
  const _Heading({required this.title, this.subtitle, this.actions = const []});

  final String title;
  final String? subtitle;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 20),
    child: Wrap(
      spacing: 22,
      runSpacing: 12,
      alignment: WrapAlignment.spaceBetween,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              title,
              style: Theme.of(
                context,
              ).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.w700),
            ),
            if (subtitle != null) ...[
              const SizedBox(height: 5),
              Text(subtitle!),
            ],
          ],
        ),
        if (actions.isNotEmpty)
          Wrap(spacing: 8, runSpacing: 8, children: actions),
      ],
    ),
  );
}

class _Retry extends StatelessWidget {
  const _Retry({
    required this.error,
    required this.retry,
    this.copy = const _Copy(false),
  });

  final Object error;
  final VoidCallback retry;
  final _Copy copy;

  @override
  Widget build(BuildContext context) => _Panel(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(liveRegion: true, child: Text(error.toString())),
        const SizedBox(height: 8),
        TextButton(onPressed: retry, child: Text(copy('Try again'))),
      ],
    ),
  );
}

class _Read<T> extends StatelessWidget {
  const _Read({
    required this.value,
    required this.builder,
    required this.retry,
    required this.copy,
  });

  final AsyncValue<T> value;
  final Widget Function(T) builder;
  final VoidCallback retry;
  final _Copy copy;

  @override
  Widget build(BuildContext context) => value.when(
    data: builder,
    error: (error, _) => _Retry(error: error, retry: retry, copy: copy),
    loading: () => const _Panel(
      child: SizedBox(
        height: 120,
        child: Center(child: CircularProgressIndicator()),
      ),
    ),
  );
}

class _Empty extends StatelessWidget {
  const _Empty(this.message, {this.icon = Icons.inbox_outlined});

  final String message;
  final IconData icon;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 20),
    child: Column(
      children: [
        Icon(icon, size: 31, color: Theme.of(context).colorScheme.primary),
        const SizedBox(height: 9),
        Text(message, textAlign: TextAlign.center),
      ],
    ),
  );
}

Future<T?> _showAdminDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
}) => showDialog<T>(
  context: context,
  builder: (context) => Consumer(
    builder: (context, ref, _) {
      if (ref.watch(userProvider).valueOrNull?.isAdmin == true) {
        return builder(context);
      }
      final language = ref.watch(customerLocaleProvider).languageCode;
      final copy = _Copy(language == 'gu', hindi: language == 'hi');
      return AlertDialog(
        content: Text(copy('Staff access required.')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
        ],
      );
    },
  ),
);

Future<bool> _perform(
  BuildContext context,
  Future<void> Function() action, {
  String? success,
}) async {
  try {
    await action();
    if (context.mounted && success != null) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(success)));
    }
    return true;
  } catch (error) {
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(error.toString())));
    }
    return false;
  }
}

DateTime _indiaTime(DateTime date) =>
    date.toUtc().add(const Duration(hours: 5, minutes: 30));

DateTime _storeDay(DateTime date) {
  final local = _indiaTime(date);
  return DateTime.utc(local.year, local.month, local.day);
}

String _dateLabel(DateTime value) {
  final date = _indiaTime(value);
  return '${date.day.toString().padLeft(2, '0')}/${date.month.toString().padLeft(2, '0')}/${date.year}';
}

String _dateTimeLabel(DateTime value) {
  final date = _indiaTime(value);
  return '${_dateLabel(value)}  ${date.hour.toString().padLeft(2, '0')}:${date.minute.toString().padLeft(2, '0')}';
}

String _orderNumber(String id) =>
    '#${id.length > 8 ? id.substring(0, 8).toUpperCase() : id.toUpperCase()}';

String _relationLabel(Fulfillment fulfillment, _Copy copy) =>
    copy(switch (fulfillment) {
      Fulfillment.pickup => 'Store pickup',
      Fulfillment.delivery => 'Home delivery',
      Fulfillment.society => 'Society delivery',
      Fulfillment.counter => 'Counter sale',
    });

bool _isOpen(BakeryOrder order) => switch (order.status) {
  OrderStatus.delivered ||
  OrderStatus.cancelled ||
  OrderStatus.refunded => false,
  _ => true,
};

bool _isSale(BakeryOrder order) => order.status == OrderStatus.delivered;

void _refreshProducts(WidgetRef ref) {
  ref.invalidate(productsProvider);
  ref.invalidate(adminProductsProvider);
}

String _requestId() {
  final random = math.Random.secure();
  String hex(int count) =>
      List.generate(count, (_) => random.nextInt(16).toRadixString(16)).join();
  const variants = '89ab';
  return '${hex(8)}-${hex(4)}-4${hex(3)}-${variants[random.nextInt(4)]}${hex(3)}-${hex(12)}';
}
