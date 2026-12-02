import 'package:flutter/material.dart';

import 'install_support.dart';
import 'localization.dart';

class BakeryInstallTile extends StatefulWidget {
  const BakeryInstallTile({super.key});

  @override
  State<BakeryInstallTile> createState() => _BakeryInstallTileState();
}

class _BakeryInstallTileState extends State<BakeryInstallTile> {
  bool _busy = false;

  Future<void> _install() async {
    setState(() => _busy = true);
    String result;
    try {
      result = await requestBakeryInstall();
    } catch (_) {
      result = 'manual';
    }
    if (!mounted) return;
    setState(() => _busy = false);
    if (result != 'manual' && result != 'ios') return;
    await showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(cx(context, 'Install bakery app')),
        content: Text(
          cx(
            context,
            result == 'ios'
                ? 'In Safari, tap Share and choose Add to Home Screen.'
                : 'Open your browser menu and choose Install app or Add to Home Screen.',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(cx(context, 'Close')),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => canOfferBakeryInstall
      ? Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            key: const ValueKey('bakery-install'),
            onPressed: _busy ? null : _install,
            icon: const Icon(Icons.install_mobile_outlined),
            label: Text(cx(context, 'Install bakery app')),
          ),
        )
      : const SizedBox.shrink();
}
