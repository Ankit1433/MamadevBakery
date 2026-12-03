import 'package:flutter/material.dart';

import '../../core/design.dart';
import '../../core/models.dart';
import 'localization.dart';

const customerDesktop = 860.0;
const customerWidth = 1200.0;

double customerTextAdjustedWidth(BuildContext context, double width) {
  final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
  return scale > 1 ? width / scale : width;
}

Color panelColor(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark
    ? const Color(0xFF302421)
    : BakeryColors.paper;

Color borderColor(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark
    ? const Color(0xFF493932)
    : BakeryColors.line;

Color mutedColor(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark
    ? const Color(0xFFD2BEB4)
    : BakeryColors.muted;

class CustomerPage extends StatelessWidget {
  const CustomerPage({
    super.key,
    required this.children,
    this.width = customerWidth,
  });

  final List<Widget> children;
  final double width;

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= customerDesktop;
    return SafeArea(
      top: false,
      bottom: false,
      child: SingleChildScrollView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        child: Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: width),
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                wide ? 32 : 16,
                wide ? 28 : 16,
                wide ? 32 : 16,
                32,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: children,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class BakeryPhoto extends StatefulWidget {
  const BakeryPhoto(
    this.source, {
    super.key,
    this.fit = BoxFit.cover,
    this.alignment = Alignment.center,
  });

  final String source;
  final BoxFit fit;
  final Alignment alignment;

  @override
  State<BakeryPhoto> createState() => _BakeryPhotoState();
}

class _BakeryPhotoState extends State<BakeryPhoto> {
  late ImageProvider<Object>? _image = _resolve(widget.source);

  @override
  void didUpdateWidget(covariant BakeryPhoto oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.source != oldWidget.source) {
      _image = _resolve(widget.source);
    }
  }

  ImageProvider<Object>? _resolve(String source) {
    if (source.startsWith('assets/')) return AssetImage(source);

    final uri = Uri.tryParse(source);
    if (uri == null) return null;
    if (uri.scheme == 'https' || uri.scheme == 'http') {
      return NetworkImage(source);
    }

    final inline = uri.data;
    if (inline != null &&
        inline.isBase64 &&
        const {
          'image/png',
          'image/jpeg',
          'image/webp',
        }.contains(inline.mimeType)) {
      try {
        return MemoryImage(inline.contentAsBytes());
      } on FormatException {
        return null;
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final fallback = ColoredBox(
      color: colors.secondaryContainer,
      child: Center(
        child: Icon(
          Icons.bakery_dining_outlined,
          color: colors.onSecondaryContainer,
          size: 38,
        ),
      ),
    );
    final image = _image;
    if (image == null) return fallback;
    return Image(
      image: image,
      fit: widget.fit,
      alignment: widget.alignment,
      width: double.infinity,
      height: double.infinity,
      errorBuilder: (_, __, ___) => fallback,
    );
  }
}

class BakeryPanel extends StatelessWidget {
  const BakeryPanel({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(20),
  });
  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) => Container(
    padding: padding,
    decoration: BoxDecoration(
      color: panelColor(context),
      border: Border.all(color: borderColor(context)),
      borderRadius: BorderRadius.circular(18),
    ),
    child: child,
  );
}

class PageHeading extends StatelessWidget {
  const PageHeading(this.title, {super.key, this.subtitle});
  final String title;
  final String? subtitle;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 20),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          header: true,
          child: Text(
            title,
            style: Theme.of(context).textTheme.headlineMedium?.copyWith(
              fontWeight: FontWeight.w800,
              letterSpacing: -0.7,
            ),
          ),
        ),
        if (subtitle != null) ...[
          const SizedBox(height: 6),
          Text(subtitle!, style: TextStyle(color: mutedColor(context))),
        ],
      ],
    ),
  );
}

class CustomerNotice extends StatelessWidget {
  const CustomerNotice({
    super.key,
    required this.icon,
    required this.message,
    this.detail,
    this.action,
  });
  final IconData icon;
  final String message;
  final String? detail;
  final Widget? action;

  @override
  Widget build(BuildContext context) => BakeryPanel(
    padding: const EdgeInsets.symmetric(vertical: 36, horizontal: 20),
    child: Column(
      children: [
        Icon(icon, size: 34, color: Theme.of(context).colorScheme.primary),
        const SizedBox(height: 14),
        Text(
          message,
          textAlign: TextAlign.center,
          style: Theme.of(
            context,
          ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold),
        ),
        if (detail != null) ...[
          const SizedBox(height: 6),
          Text(
            detail!,
            textAlign: TextAlign.center,
            style: TextStyle(color: mutedColor(context)),
          ),
        ],
        if (action != null) ...[const SizedBox(height: 18), action!],
      ],
    ),
  );
}

class CustomerError extends StatelessWidget {
  const CustomerError(this.error, {super.key, this.retry});
  final Object error;
  final VoidCallback? retry;

  @override
  Widget build(BuildContext context) => CustomerNotice(
    icon: Icons.error_outline,
    message: cx(context, 'Something went wrong'),
    detail: cx(context, errorText(error)),
    action: retry == null
        ? null
        : OutlinedButton(
            onPressed: retry,
            child: Text(cx(context, 'Try again')),
          ),
  );
}

class CustomerLoading extends StatelessWidget {
  const CustomerLoading({super.key});

  @override
  Widget build(BuildContext context) => Semantics(
    label: cx(context, 'Loading'),
    liveRegion: true,
    child: BakeryPanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final factor in [0.52, 1.0, 0.82])
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 7),
              child: FractionallySizedBox(
                widthFactor: factor,
                alignment: Alignment.centerLeft,
                child: Container(
                  height: 21,
                  decoration: BoxDecoration(
                    color: borderColor(context),
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
              ),
            ),
        ],
      ),
    ),
  );
}

class QuantityControl extends StatelessWidget {
  const QuantityControl({
    super.key,
    required this.productName,
    required this.quantity,
    required this.onRemove,
    required this.onAdd,
  });
  final String productName;
  final int quantity;
  final VoidCallback? onRemove, onAdd;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    const touchTarget = BoxConstraints.tightFor(width: 48, height: 48);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.primary.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            constraints: touchTarget,
            tooltip: cx(context, 'Decrease quantity of {product}', {
              'product': productName,
            }),
            onPressed: onRemove,
            icon: const Icon(Icons.remove, size: 18),
          ),
          Semantics(
            label: cx(context, 'Quantity {count}', {'count': quantity}),
            excludeSemantics: true,
            liveRegion: true,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 24),
              child: Text(
                '$quantity',
                textAlign: TextAlign.center,
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
          ),
          IconButton(
            constraints: touchTarget,
            tooltip: cx(context, 'Increase quantity of {product}', {
              'product': productName,
            }),
            onPressed: onAdd,
            icon: const Icon(Icons.add, size: 18),
          ),
        ],
      ),
    );
  }
}

bool allowsHomeDelivery(DeliveryZone zone) => zone.active && !zone.preorderOnly;

String fulfillmentLabel(Fulfillment fulfillment) => switch (fulfillment) {
  Fulfillment.pickup => 'Store pickup',
  Fulfillment.delivery => 'Home delivery',
  Fulfillment.society => 'Society delivery',
  Fulfillment.counter => 'In-store sale',
};

String orderNumber(String id) =>
    id.length <= 8 ? id.toUpperCase() : id.substring(0, 8).toUpperCase();

String errorText(Object error) =>
    error is BakeryException ? error.message : 'Please try again in a moment.';

void notifyCustomer(BuildContext context, String message) =>
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
