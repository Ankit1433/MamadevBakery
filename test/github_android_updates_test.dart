import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:smart_bakery/features/updates/github_android_updates.dart';

const _revision = 'abcdef1234567890abcdef1234567890abcdef12';
const _manifest = {
  'packageId': 'in.smartbakery.smart_bakery',
  'versionCode': 3,
  'versionName': '1.1.1',
  'revision': _revision,
};

void main() {
  test('v1.4 update metadata sends a v1.3 device to the pinned artifact', () {
    const release = {
      'packageId': 'in.smartbakery.smart_bakery',
      'revision': _revision,
      'versionCode': 6,
      'versionName': '1.4.0',
      'downloadUrl': 'https://example.invalid/other.apk',
    };
    final update = AndroidUpdate.fromManifest(
      release,
      5,
      installedVersionName: '1.3.0',
    );
    expect(update?.apk.host, 'raw.githubusercontent.com');
    expect(
      update?.apk.path,
      '/Ankit1433/MamadevBakery/$_revision/Mamadev-Bakery-1.4.0-staging-arm64.apk',
    );
    expect(AndroidUpdate.fromManifest(release, 6), isNull);
  });

  test(
    'only a newer build resolves to a pinned APK in the bakery repository',
    () {
      final update = AndroidUpdate.fromManifest(_manifest, 2);
      expect(update?.versionName, '1.1.1');
      expect(
        update?.apk.toString(),
        'https://raw.githubusercontent.com/Ankit1433/MamadevBakery/'
        '$_revision/Mamadev-Bakery-1.1.1-staging-arm64.apk',
      );
      expect(AndroidUpdate.fromManifest(_manifest, 3), isNull);
      expect(AndroidUpdate.fromManifest(_manifest, 4), isNull);
    },
  );

  test(
    'rejects mismatched packages and malformed version or revision data',
    () {
      for (final fields in <Map<String, Object>>[
        {'packageId': 'example.other'},
        {'versionCode': '3'},
        {'versionCode': 2200000000},
        {'versionName': '1.1/other'},
        {'versionName': '1.01.1'},
        {'versionName': '1.1.1\n'},
        {'revision': '$_revision\n'},
        {'revision': '0000000000000000000000000000000000000000'},
        {'revision': '../other'},
        {'revision': 'https://example.com/other.apk'},
      ]) {
        expect(
          AndroidUpdate.fromManifest({..._manifest, ...fields}, 2),
          isNull,
        );
      }
      expect(AndroidUpdate.fromManifest(null, 2), isNull);
    },
  );

  test(
    'rejects an apparent version downgrade and accepts a rebuilt version',
    () {
      expect(
        AndroidUpdate.fromManifest(_manifest, 2, installedVersionName: '1.2.0'),
        isNull,
      );
      expect(
        AndroidUpdate.fromManifest(_manifest, 2, installedVersionName: '1.1.1'),
        isNotNull,
      );
      expect(
        AndroidUpdate.fromManifest(
          {..._manifest, 'versionName': '1.10.0'},
          2,
          installedVersionName: '1.9.9',
        ),
        isNotNull,
      );
    },
  );

  testWidgets('asks before opening the APK URL', (tester) async {
    Uri? opened;
    await tester.pumpWidget(
      MaterialApp(
        home: AndroidUpdatePrompt(
          check: () async => AndroidUpdate.fromManifest(_manifest, 2),
          child: const Scaffold(body: Text('Storefront')),
          openDownload: (uri) async {
            opened = uri;
            return true;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Update available'), findsOneWidget);
    expect(find.text('Version 1.1.1 is ready to download.'), findsOneWidget);
    expect(opened, isNull);
    await tester.tap(find.text('Download update'));
    await tester.pumpAndSettle();
    expect(opened, AndroidUpdate.fromManifest(_manifest, 2)?.apk);
    expect(find.text('Update available'), findsNothing);
  });

  testWidgets('a late update check does not interrupt another screen', (
    tester,
  ) async {
    final result = Completer<AndroidUpdate?>();
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        home: AndroidUpdatePrompt(
          check: () => result.future,
          child: const Scaffold(body: Text('Storefront')),
        ),
      ),
    );
    navigator.currentState!.push<void>(
      MaterialPageRoute(builder: (_) => const Scaffold(body: Text('Checkout'))),
    );
    await tester.pumpAndSettle();
    result.complete(AndroidUpdate.fromManifest(_manifest, 2));
    await tester.pumpAndSettle();
    expect(find.text('Checkout'), findsOneWidget);
    expect(find.text('Update available'), findsNothing);
  });
}
