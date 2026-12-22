import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;

const _latestReleaseUrl =
    'https://api.github.com/repos/Aazhs/ChronoVault/releases/latest';
const _latestReleasePageUrl =
    'https://github.com/Aazhs/ChronoVault/releases/latest';

class AppUpdateInfo {
  const AppUpdateInfo({
    required this.current,
    required this.latest,
    required this.url,
    required this.downloadAvailable,
  });

  final String current;
  final String latest;
  final Uri url;
  final bool downloadAvailable;

  bool get newerRelease => _compareVersion(latest, current) > 0;
  bool get available => newerRelease && downloadAvailable;
}

/// Checks the public release metadata. It never blocks startup and never
/// downloads or installs an executable without an explicit user action.
class AppUpdateService {
  const AppUpdateService();

  String get currentVersion =>
      const String.fromEnvironment('CV_VERSION', defaultValue: '1.0.0');

  Future<AppUpdateInfo?> check() async {
    if (kIsWeb) return null;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 5);
    try {
      final request = await client.getUrl(Uri.parse(_latestReleaseUrl));
      request.headers.set(
        HttpHeaders.acceptHeader,
        'application/vnd.github+json',
      );
      request.headers.set(HttpHeaders.userAgentHeader, 'ChronoVault');
      final response = await request.close().timeout(
        const Duration(seconds: 8),
      );
      if (response.statusCode != HttpStatus.ok) {
        return await _checkReleasePage(client);
      }
      final body = await response.transform(utf8.decoder).join();
      final json = jsonDecode(body);
      if (json is! Map<String, dynamic> ||
          json['draft'] == true ||
          json['prerelease'] == true) {
        return null;
      }
      final tag = json['tag_name'];
      final html = json['html_url'];
      if (tag is! String || html is! String || !tag.startsWith('v')) {
        return null;
      }
      final assets = (json['assets'] as List?)
          ?.whereType<Map<String, dynamic>>()
          .map((asset) => asset['name'])
          .whereType<String>()
          .toSet();
      return AppUpdateInfo(
        current: currentVersion,
        latest: tag.substring(1),
        url:
            Uri.tryParse(html) ??
            Uri.parse('https://github.com/Aazhs/ChronoVault/releases/latest'),
        downloadAvailable: _hasDownloadForThisPlatform(assets ?? const {}),
      );
    } on Object {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  /// GitHub can rate-limit anonymous API calls. The public release page has
  /// the same stable tag redirect and remains available in that case.
  Future<AppUpdateInfo?> _checkReleasePage(HttpClient client) async {
    try {
      final request = await client.getUrl(Uri.parse(_latestReleasePageUrl));
      request.headers.set(HttpHeaders.userAgentHeader, 'ChronoVault');
      final response = await request.close().timeout(
        const Duration(seconds: 8),
      );
      if (response.statusCode != HttpStatus.ok) return null;
      final body = await response.transform(utf8.decoder).join();
      final match = RegExp(
        r'releases/tag/(v[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9A-Za-z.-]+)?)',
      ).firstMatch(body);
      final tag = match?.group(1);
      if (tag == null) return null;
      return AppUpdateInfo(
        current: currentVersion,
        latest: tag.substring(1),
        url: Uri.parse(
          'https://github.com/Aazhs/ChronoVault/releases/tag/$tag',
        ),
        // The page is the source of truth when API asset metadata is
        // unavailable. iOS still cannot install an unsigned public bundle.
        downloadAvailable: !Platform.isIOS,
      );
    } on Object {
      return null;
    }
  }
}

bool _hasDownloadForThisPlatform(Set<String> assets) {
  if (Platform.isIOS) return false;
  if (Platform.isAndroid) {
    return assets.any((name) => name.startsWith('chronovault-android-'));
  }
  if (Platform.isMacOS) {
    return assets.contains('chronovault-macos-universal.zip');
  }
  if (Platform.isWindows) return assets.contains('chronovault-windows-x64.zip');
  if (Platform.isLinux) return assets.contains('chronovault-linux-x64.tar.gz');
  return false;
}

int _compareVersion(String a, String b) {
  List<int> numbers(String value) => value
      .split('-')
      .first
      .split('.')
      .map((part) => int.tryParse(part) ?? 0)
      .take(3)
      .toList(growable: false);
  final left = numbers(a);
  final right = numbers(b);
  for (var i = 0; i < 3; i++) {
    final comparison = (left.length > i ? left[i] : 0).compareTo(
      right.length > i ? right[i] : 0,
    );
    if (comparison != 0) return comparison;
  }
  return 0;
}
