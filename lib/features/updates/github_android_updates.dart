import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../customer/localization.dart';

const githubAndroidUpdatesEnabled = bool.fromEnvironment(
  'ENABLE_GITHUB_ANDROID_UPDATES',
);

const _packageId = 'in.smartbakery.smart_bakery';
const _githubHost = 'raw.githubusercontent.com';
const _repositoryPath = '/Ankit1433/MamadevBakery';
final _manifest = Uri.https(
  _githubHost,
  '$_repositoryPath/android-updates/update.json',
);
final _revisionPattern = RegExp(r'^[a-f0-9]{40}$');
final _versionPattern = RegExp(
  r'^(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})\.(0|[1-9][0-9]{0,2})$',
);

int? _versionNumber(String? value) {
  if (value == null) return null;
  final parts = _versionPattern.firstMatch(value);
  if (parts == null || parts.end != value.length) return null;
  return int.parse(parts[1]!) * 1000000 +
      int.parse(parts[2]!) * 1000 +
      int.parse(parts[3]!);
}

class AndroidUpdate {
  const AndroidUpdate._(this.versionName, this.apk);

  final String versionName;
  final Uri apk;

  static AndroidUpdate? fromManifest(
    Object? value,
    int installedBuild, {
    String? installedVersionName,
  }) {
    if (value is! Map || value['packageId'] != _packageId) return null;
    final build = value['versionCode'];
    final version = value['versionName'];
    final revision = value['revision'];
    if (installedBuild <= 0 ||
        build is! int ||
        build <= installedBuild ||
        build > 2100000000 ||
        version is! String ||
        revision is! String ||
        revision.length != 40 ||
        !_revisionPattern.hasMatch(revision) ||
        revision == '0000000000000000000000000000000000000000') {
      return null;
    }
    final offeredVersion = _versionNumber(version);
    if (offeredVersion == null ||
        offeredVersion < (_versionNumber(installedVersionName) ?? 0)) {
      return null;
    }
    final apk = Uri.https(
      _githubHost,
      '$_repositoryPath/$revision/Mamadev-Bakery-$version-staging-arm64.apk',
    );
    return AndroidUpdate._(version, apk);
  }
}

class GitHubAndroidUpdates {
  static const _platform = MethodChannel('in.smartbakery.smart_bakery/updates');
  static const _timeout = Duration(seconds: 6);
  static const _maxManifestBytes = 8192;

  bool _checked = false;

  Future<AndroidUpdate?> checkOnce() async {
    if (_checked || kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return null;
    }
    _checked = true;
    HttpClient? client;
    try {
      final installation = await _installedApp().timeout(_timeout);
      final build = installation?['versionCode'];
      final versionName = installation?['versionName'];
      if (build is! int) return null;
      client = HttpClient()..connectionTimeout = _timeout;
      final manifest = await _readManifest(client).timeout(_timeout);
      return AndroidUpdate.fromManifest(
        manifest,
        build,
        installedVersionName: versionName is String ? versionName : null,
      );
    } catch (_) {
      // Network and provider failures must never block the storefront.
      return null;
    } finally {
      client?.close(force: true);
    }
  }

  Future<Map<String, Object?>?> _installedApp() async {
    try {
      return await _platform.invokeMapMethod<String, Object?>(
        'installedArm64App',
      );
    } on MissingPluginException {
      final build = await _platform.invokeMethod<int>('installedArm64Build');
      return build == null ? null : {'versionCode': build};
    }
  }

  Future<Object?> _readManifest(HttpClient client) async {
    final request = await client.getUrl(_manifest);
    request.followRedirects = false;
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    final response = await request.close();
    if (response.statusCode != HttpStatus.ok ||
        response.contentLength > _maxManifestBytes) {
      return null;
    }
    final bytes = <int>[];
    await for (final chunk in response) {
      if (bytes.length + chunk.length > _maxManifestBytes) return null;
      bytes.addAll(chunk);
    }
    return jsonDecode(utf8.decode(bytes));
  }
}

Future<bool> _openDownload(Uri uri) =>
    launchUrl(uri, mode: LaunchMode.externalApplication);

class AndroidUpdatePrompt extends StatefulWidget {
  const AndroidUpdatePrompt({
    required this.check,
    required this.child,
    this.openDownload = _openDownload,
    super.key,
  });

  final Future<AndroidUpdate?> Function() check;
  final Future<bool> Function(Uri) openDownload;
  final Widget child;

  @override
  State<AndroidUpdatePrompt> createState() => _AndroidUpdatePromptState();
}

class _AndroidUpdatePromptState extends State<AndroidUpdatePrompt> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _check());
  }

  Future<void> _check() async {
    if (!mounted) return;
    final update = await widget.check();
    if (!mounted ||
        update == null ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    final download = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(cx(context, 'Update available')),
        content: Text(
          cx(context, 'Version {version} is ready to download.', {
            'version': update.versionName,
          }),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(cx(context, 'Later')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(cx(context, 'Download update')),
          ),
        ],
      ),
    );
    if (!mounted || download != true) return;
    try {
      if (await widget.openDownload(update.apk)) return;
    } on PlatformException catch (_) {
      // Give the same retry message if Android has no browser available.
    }
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(cx(context, 'Could not open the update download.')),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
