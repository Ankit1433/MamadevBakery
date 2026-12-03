part of 'admin.dart';

class _RetailFeatureSetting extends ConsumerStatefulWidget {
  const _RetailFeatureSetting({required this.copy});

  final _Copy copy;

  @override
  ConsumerState<_RetailFeatureSetting> createState() =>
      _RetailFeatureSettingState();
}

class _RetailFeatureSettingState extends ConsumerState<_RetailFeatureSetting> {
  bool _busy = false;

  Future<void> _save(bool enabled) async {
    final client = ref.read(connectedClientProvider);
    if (_busy || client == null) return;
    setState(() => _busy = true);
    try {
      final saved = await _perform(context, () async {
        await client.rpc(
          'save_retail_counter_enabled',
          params: {'p_enabled': enabled},
        );
      });
      if (mounted && saved) ref.invalidate(_retailCounterEnabled);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final enabled = ref.watch(_retailCounterEnabled).valueOrNull;
    if (enabled == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: _Panel(
        padding: EdgeInsets.zero,
        child: SwitchListTile(
          title: Text(widget.copy('Retail counter operations')),
          subtitle: Text(
            widget.copy(
              'Use item returns, sale units, and approved customer accounts.',
            ),
          ),
          value: enabled,
          onChanged: _busy ? null : _save,
        ),
      ),
    );
  }
}
