import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../core/routes.dart';
import '../customer/localization.dart';

Uri? growthShareLink(String route, {String? origin}) {
  final configured =
      origin ?? const String.fromEnvironment('BAKERY_PUBLIC_WEB_URL');
  final loadedPage = kIsWeb ? Uri.base : null;
  final base = configured.isNotEmpty
      ? Uri.tryParse(configured)
      : loadedPage == null
      ? null
      : Uri(
          scheme: loadedPage.scheme,
          host: loadedPage.host,
          port: loadedPage.hasPort ? loadedPage.port : null,
        );
  if (base == null ||
      base.scheme != 'https' ||
      !base.hasAuthority ||
      base.host.isEmpty ||
      base.userInfo.isNotEmpty ||
      base.hasQuery ||
      base.hasFragment ||
      !route.startsWith('/') ||
      route.startsWith('//')) {
    return null;
  }
  final path = base.path.isEmpty ? '/' : base.path;
  return Uri(
    scheme: 'https',
    host: base.host,
    port: base.hasPort ? base.port : null,
    path: path,
    fragment: route,
  );
}

class GrowthShareButton extends StatelessWidget {
  const GrowthShareButton.product({
    required this.productId,
    required this.title,
    super.key,
  }) : campaignId = null,
       couponCode = null;

  const GrowthShareButton.campaign({
    required this.campaignId,
    required this.title,
    required this.couponCode,
    super.key,
  }) : productId = null;

  final String title;
  final String? productId, campaignId, couponCode;

  @override
  Widget build(BuildContext context) {
    final route = productId != null
        ? BakeryRoutes.product(productId!)
        : Uri(
            path: '/offers',
            queryParameters: {'campaign': campaignId},
          ).toString();
    final link = growthShareLink(route);
    if (link == null) return const SizedBox.shrink();
    String copy(String english, String gujarati, String hindi) =>
        customerLocalized(
          context,
          english: english,
          gujarati: gujarati,
          hindi: hindi,
        );
    return OutlinedButton.icon(
      onPressed: () => showDialog<void>(
        context: context,
        builder: (context) => SimpleDialog(
          title: Text(copy('Share', 'શેર કરો', 'शेयर करें')),
          children: [
            SimpleDialogOption(
              onPressed: () async {
                final text = couponCode == null
                    ? '$title\n$link'
                    : copy(
                        '$title\nUse coupon $couponCode\n$link',
                        '$title\nકૂપન $couponCode વાપરો\n$link',
                        '$title\nकूपन $couponCode इस्तेमाल करें\n$link',
                      );
                final messenger = ScaffoldMessenger.of(context);
                final navigator = Navigator.of(context);
                try {
                  await Clipboard.setData(ClipboardData(text: text));
                  if (!context.mounted) return;
                  navigator.pop();
                  messenger.showSnackBar(
                    SnackBar(
                      content: Text(
                        copy(
                          'Link copied.',
                          'લિંક કૉપી થઈ.',
                          'लिंक कॉपी हो गया।',
                        ),
                      ),
                    ),
                  );
                } catch (_) {
                  if (!context.mounted) return;
                  messenger.showSnackBar(
                    SnackBar(
                      content: Text(
                        copy(
                          'Could not copy the link.',
                          'લિંક કૉપી ન થઈ.',
                          'लिंक कॉपी नहीं हो सका।',
                        ),
                      ),
                    ),
                  );
                }
              },
              child: Text(
                copy(
                  'Copy shareable link',
                  'શેર કરવા માટે લિંક કૉપી કરો',
                  'शेयर करने के लिए लिंक कॉपी करें',
                ),
              ),
            ),
            SimpleDialogOption(
              onPressed: () => _saveQr(context, link),
              child: Text(
                copy(
                  'Save QR code PDF',
                  'QR કોડ PDF સાચવો',
                  'QR कोड PDF सहेजें',
                ),
              ),
            ),
          ],
        ),
      ),
      icon: const Icon(Icons.ios_share_outlined),
      label: Text(copy('Share', 'શેર કરો', 'शेयर करें')),
    );
  }

  Future<void> _saveQr(BuildContext context, Uri link) async {
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final document = pw.Document();
      document.addPage(
        pw.Page(
          build: (_) => pw.Center(
            child: pw.Column(
              mainAxisSize: pw.MainAxisSize.min,
              children: [
                pw.Text('Mamadev Bakery'),
                pw.SizedBox(height: 18),
                pw.BarcodeWidget(
                  barcode: pw.Barcode.qrCode(),
                  data: link.toString(),
                  width: 180,
                  height: 180,
                ),
                pw.SizedBox(height: 10),
                pw.Text(link.toString(), textAlign: pw.TextAlign.center),
              ],
            ),
          ),
        ),
      );
      await FilePicker.platform.saveFile(
        fileName: 'mamadev-bakery-qr.pdf',
        type: FileType.custom,
        allowedExtensions: ['pdf'],
        bytes: await document.save(),
      );
      if (context.mounted) navigator.pop();
    } catch (_) {
      if (!context.mounted) return;
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            customerLocalized(
              context,
              english: 'Could not save the QR code.',
              gujarati: 'QR કોડ સાચવી શકાયો નહીં.',
              hindi: 'QR कोड सहेजा नहीं जा सका।',
            ),
          ),
        ),
      );
    }
  }
}
