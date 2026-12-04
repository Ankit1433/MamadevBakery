part of 'admin.dart';

final _advancedPosEnabled = FutureProvider.autoDispose<bool>((ref) async {
  final client = ref.watch(connectedClientProvider);
  if (!advancedPosBuild ||
      client == null ||
      ref.watch(userProvider).valueOrNull?.can('counter') != true) {
    return false;
  }
  try {
    return await client.rpc('advanced_pos_status') == true;
  } on PostgrestException catch (error) {
    if (error.code == 'PGRST202' || error.code == '42883') return false;
    rethrow;
  }
});

final _offlineCounterCached = FutureProvider.autoDispose.family<bool, String>((
  ref,
  scope,
) async {
  try {
    final (enabled, _) = await OfflineCounterStore(scope).catalog();
    return enabled;
  } catch (_) {
    return false;
  }
});

String _offlineCounterScope(String staffId) =>
    '${const String.fromEnvironment('SUPABASE_URL')}.$staffId';

class _OfflineCounterFallback extends ConsumerWidget {
  const _OfflineCounterFallback({required this.error, required this.fallback});
  final Object error;
  final Widget fallback;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!advancedPosBuild ||
        kIsWeb ||
        error is PostgrestException ||
        (error is AuthException && error is! AuthRetryableFetchException)) {
      return fallback;
    }
    final client = ref.watch(connectedClientProvider);
    final staffId = client?.auth.currentSession?.user.id;
    if (client == null || staffId == null) return fallback;
    final previousSetup = ref
        .watch(_offlineCounterCached(_offlineCounterScope(staffId)))
        .valueOrNull;
    if (previousSetup != true) return fallback;
    final language = ref.watch(customerLocaleProvider).languageCode;
    final copy = _Copy(language == 'gu', hindi: language == 'hi');

    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: copy('Back to shop'),
          onPressed: () => context.go(BakeryRoutes.home),
          icon: const Icon(Icons.arrow_back),
        ),
        title: Text(copy('Offline counter')),
        actions: [
          IconButton(
            tooltip: copy('Retry staff access'),
            onPressed: () => ref.invalidate(userProvider),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: _AdvancedPosSession(
          key: ValueKey(staffId),
          staffId: staffId,
          client: client,
          copy: copy,
          localOnly: true,
        ),
      ),
    );
  }
}

class _AdvancedPosPanel extends ConsumerWidget {
  const _AdvancedPosPanel({required this.copy});
  final _Copy copy;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!advancedPosBuild || kIsWeb) return const SizedBox.shrink();
    final staff = ref.watch(userProvider).valueOrNull;
    final client = ref.watch(connectedClientProvider);
    if (staff?.can('counter') != true || client == null) {
      return const SizedBox.shrink();
    }
    return _AdvancedPosSession(
      key: ValueKey(staff!.id),
      staffId: staff.id,
      client: client,
      copy: copy,
    );
  }
}

class _AdvancedPosSession extends ConsumerStatefulWidget {
  const _AdvancedPosSession({
    required this.staffId,
    required this.client,
    required this.copy,
    this.localOnly = false,
    super.key,
  });

  final String staffId;
  final SupabaseClient client;
  final _Copy copy;
  final bool localOnly;

  @override
  ConsumerState<_AdvancedPosSession> createState() =>
      _AdvancedPosSessionState();
}

class _AdvancedPosSessionState extends ConsumerState<_AdvancedPosSession> {
  late final _store = OfflineCounterStore(_offlineCounterScope(widget.staffId));
  List<CounterItem> _catalogue = [];
  List<CounterDraft> _drafts = [];
  final _bill = <String, CounterDraftLine>{};
  String? _heldId;
  String _search = '', _status = '';
  bool _busy = false, _allowed = false;
  PosPaper _paper = PosPaper.narrow;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final (knownEnabled, catalogue) = await _store.catalog();
      final records = await _store.drafts();
      if (!mounted) return;
      setState(() {
        _allowed = knownEnabled;
        _catalogue = catalogue;
        _drafts = records;
      });
    } catch (_) {
      if (!mounted) return;
      setState(
        () =>
            _status = widget.copy('The saved counter data could not be read.'),
      );
    }
    if (mounted && !widget.localOnly) await _refresh();
  }

  Future<void> _refresh() => _run(() async {
    try {
      final client = widget.client;
      final enabled = await client.rpc('advanced_pos_status') == true;
      if (!mounted) return;
      if (!enabled) {
        await _store.clearCatalog();
        if (mounted) setState(() => _allowed = false);
        return;
      }
      final products = await ref
          .read(repositoryProvider)
          .products(includeInactive: true);
      final snapshot = products
          .where((product) => product.active && product.price > 0)
          .map(CounterItem.fromProduct)
          .toList();
      await _store.cacheCatalog(snapshot);
      if (!mounted) return;
      setState(() {
        _allowed = true;
        _catalogue = snapshot;
        _status = widget.copy('Catalogue refreshed.');
      });
    } on PostgrestException catch (error) {
      if (!const {'PGRST202', '42883', '42501'}.contains(error.code)) rethrow;
      await _store.clearCatalog();
      if (mounted) setState(() => _allowed = false);
    }
  });

  Future<void> _run(Future<void> Function() action) async {
    if (_busy || !mounted) return;
    setState(() {
      _busy = true;
      _status = '';
    });
    try {
      await action();
    } on PostgrestException catch (error) {
      if (mounted) setState(() => _status = error.message);
    } catch (_) {
      if (mounted) {
        setState(
          () => _status = widget.copy(
            'Could not finish this action. Check your connection and try again.',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _change(CounterItem item, int delta) {
    final previous = _bill[item.id];
    final quantity = (previous?.quantity ?? 0) + delta;
    if (_busy || quantity > 99 || (_bill.length >= 50 && previous == null)) {
      return;
    }
    setState(() {
      if (quantity <= 0) {
        _bill.remove(item.id);
      } else {
        _bill[item.id] = CounterDraftLine(previous?.item ?? item, quantity);
      }
    });
  }

  Future<void> _reload() async {
    final drafts = await _store.drafts();
    if (mounted) setState(() => _drafts = drafts);
  }

  Future<void> _save(CounterDraftStatus status) => _run(() async {
    if (_bill.isEmpty) return;
    final draft = CounterDraft(
      id: _heldId ?? newCounterDraftId(),
      date: DateTime.now(),
      lines: _bill.values.toList(),
      status: status,
    );
    await _store.save(draft);
    if (!mounted) return;
    setState(() {
      _bill.clear();
      _heldId = null;
      _status = status == CounterDraftStatus.held
          ? widget.copy('Bill saved on this device.')
          : widget.copy('Draft saved. Cash has not been recorded.');
    });
    await _reload();
  });

  void _resume(CounterDraft draft) {
    if (_bill.isNotEmpty) return;
    setState(() {
      _heldId = draft.id;
      _bill.addEntries(draft.lines.map((line) => MapEntry(line.item.id, line)));
    });
  }

  Future<bool> _confirm(String title, String details) async =>
      await _showAdminDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(widget.copy(title)),
          content: Text(details),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(widget.copy('Back')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(widget.copy(title)),
            ),
          ],
        ),
      ) ==
      true;

  Future<void> _sync(CounterDraft draft) => _run(() async {
    final confirmed = await _confirm(
      'Sync cash sale',
      '${money(draft.total)}\n'
          '${widget.copy('Confirm you received the cash. Retry this same draft if the response is lost.')}',
    );
    if (!confirmed || !mounted) return;
    Map<String, dynamic> order;
    try {
      final result = await widget.client.rpc(
        'sync_offline_counter',
        params: {...draft.syncParameters, 'p_staff_id': widget.staffId},
      );
      order = Map<String, dynamic>.from(result as Map);
    } on PostgrestException catch (error) {
      if (const {'PT409', 'P0001', '22023'}.contains(error.code)) {
        await _store.save(
          draft.withResult(CounterDraftStatus.conflict, message: error.message),
        );
        await _reload();
      }
      rethrow;
    }
    // Once the server has recorded the sale, only the same draft ID may retry
    // if a device error prevents writing this local result.
    await _store.save(
      draft.withResult(
        CounterDraftStatus.synced,
        orderId: order['id'] as String,
      ),
    );
    if (!mounted) return;
    _refreshProducts(ref);
    ref.invalidate(adminOrdersProvider);
    _status = widget.copy(
      'Sale recorded. Open Orders for the confirmed receipt.',
    );
    await _reload();
  });

  Future<void> _cancel(CounterDraft draft) => _run(() async {
    if (draft.status == CounterDraftStatus.held) {
      if (draft.id == _heldId) return;
      await _store.deleteHeld(draft.id);
    } else {
      final confirmed = await _confirm(
        'Cancel provisional draft',
        widget.copy(
          'This prevents future sync. A recorded sale must be refunded from Orders.',
        ),
      );
      if (!confirmed || !mounted) return;
      await widget.client.rpc(
        'cancel_offline_counter',
        params: {'p_client_id': draft.id, 'p_staff_id': widget.staffId},
      );
      await _store.save(draft.withResult(CounterDraftStatus.cancelled));
    }
    await _reload();
  });

  Future<void> _savePdf(String name, Future<Uint8List> Function() build) =>
      _run(() async {
        final bytes = await build();
        if (!mounted || widget.client.auth.currentUser?.id != widget.staffId) {
          return;
        }
        await _savePosPdf(name, bytes);
      });

  @override
  Widget build(BuildContext context) {
    if (!_allowed) return const SizedBox.shrink();
    final copy = widget.copy;
    final matches = _catalogue
        .where(
          (item) =>
              '${item.name} ${item.barcode}'.toLowerCase().contains(_search),
        )
        .take(30);

    return _Panel(
      child: ExpansionTile(
        tilePadding: EdgeInsets.zero,
        title: Text(copy('Counter drafts and labels')),
        subtitle: Text(
          copy('A draft needs an online stock check before it becomes a sale.'),
        ),
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: Wrap(
              spacing: 12,
              children: [
                OutlinedButton.icon(
                  onPressed: _busy || widget.localOnly ? null : _refresh,
                  icon: const Icon(Icons.refresh),
                  label: Text(copy('Refresh catalogue')),
                ),
                DropdownButton<PosPaper>(
                  value: _paper,
                  items: [
                    for (final paper in PosPaper.values)
                      DropdownMenuItem(
                        value: paper,
                        child: Text('${paper.millimeters} mm'),
                      ),
                  ],
                  onChanged: _busy
                      ? null
                      : (paper) {
                          if (paper != null) setState(() => _paper = paper);
                        },
                ),
              ],
            ),
          ),
          TextField(
            enabled: !_busy,
            onChanged: (query) =>
                setState(() => _search = query.toLowerCase().trim()),
            decoration: InputDecoration(
              labelText: copy('Search products or scan a barcode'),
            ),
            onSubmitted: (query) {
              final item = _catalogue
                  .where((item) => item.barcode == query.trim())
                  .firstOrNull;
              if (item != null) _change(item, 1);
            },
          ),
          for (final item in matches)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text(item.name),
              subtitle: Text(money(item.price)),
              trailing: Wrap(
                children: [
                  if (printablePosBarcode(item.barcode))
                    IconButton(
                      tooltip: copy('Save barcode label'),
                      onPressed: _busy
                          ? null
                          : () => _savePdf(
                              'barcode-${item.id}.pdf',
                              () => posBarcodeLabel(item, _paper),
                            ),
                      icon: const Icon(Icons.barcode_reader),
                    ),
                  IconButton(
                    tooltip: '${copy('Add to bill')} · ${item.name}',
                    onPressed: _busy ? null : () => _change(item, 1),
                    icon: const Icon(Icons.add),
                  ),
                ],
              ),
            ),
          if (_bill.isNotEmpty) ...[
            const Divider(),
            _PanelTitle(copy('Current bill')),
            for (final line in _bill.values)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text('${line.quantity} × ${line.item.name}'),
                trailing: IconButton(
                  tooltip: '${copy('Decrease quantity')} · ${line.item.name}',
                  onPressed: _busy ? null : () => _change(line.item, -1),
                  icon: const Icon(Icons.remove),
                ),
              ),
            _AmountRow(
              copy('Estimated total'),
              _bill.values.fold(
                0,
                (int total, line) => total + line.item.price * line.quantity,
              ),
            ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton(
                  onPressed: _busy
                      ? null
                      : () => _save(CounterDraftStatus.held),
                  child: Text(copy('Hold bill')),
                ),
                FilledButton(
                  onPressed: _busy
                      ? null
                      : () => _save(CounterDraftStatus.provisional),
                  child: Text(copy('Save provisional draft')),
                ),
              ],
            ),
          ],
          if (_drafts.isNotEmpty) ...[
            const Divider(),
            _PanelTitle(copy('Saved bills on this device')),
            for (final draft in _drafts) _draftCard(draft, copy),
          ],
          if (_busy) const LinearProgressIndicator(),
          if (_status.isNotEmpty)
            Semantics(liveRegion: true, child: Text(_status)),
        ],
      ),
    );
  }

  Widget _draftCard(CounterDraft draft, _Copy copy) {
    final held = draft.status == CounterDraftStatus.held;
    final pending =
        draft.status == CounterDraftStatus.provisional ||
        draft.status == CounterDraftStatus.conflict;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${copy(switch (draft.status) {
              CounterDraftStatus.held => 'Held bill',
              CounterDraftStatus.provisional => 'Provisional draft',
              CounterDraftStatus.conflict => 'Needs review',
              CounterDraftStatus.synced => 'Sale recorded',
              CounterDraftStatus.cancelled => 'Cancelled draft',
            })} · ${_dateTimeLabel(draft.date)} · ${money(draft.total)}',
          ),
          if (draft.message.isNotEmpty) Text(draft.message),
          if (draft.orderId.isNotEmpty) Text(_orderNumber(draft.orderId)),
          Wrap(
            spacing: 8,
            children: [
              if (held)
                TextButton(
                  onPressed: _busy || _bill.isNotEmpty
                      ? null
                      : () => _resume(draft),
                  child: Text(copy('Resume held bill')),
                ),
              if (pending && !widget.localOnly)
                TextButton(
                  onPressed: _busy ? null : () => _sync(draft),
                  child: Text(copy('Sync cash sale')),
                ),
              if (held || (pending && !widget.localOnly))
                TextButton(
                  onPressed: _busy || _heldId == draft.id
                      ? null
                      : () => _cancel(draft),
                  child: Text(
                    copy(
                      held ? 'Remove held bill' : 'Cancel provisional draft',
                    ),
                  ),
                ),
              if (pending)
                TextButton(
                  onPressed: _busy
                      ? null
                      : () => _savePdf(
                          'provisional-${draft.id}.pdf',
                          () => posProvisionalReceipt(
                            draft,
                            ref.read(storeNameProvider),
                            _paper,
                          ),
                        ),
                  child: Text(copy('Save provisional PDF')),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

Future<void> _savePosPdf(String name, Uint8List bytes) async {
  await FilePicker.platform.saveFile(
    fileName: name,
    type: FileType.custom,
    allowedExtensions: const ['pdf'],
    bytes: bytes,
  );
}
