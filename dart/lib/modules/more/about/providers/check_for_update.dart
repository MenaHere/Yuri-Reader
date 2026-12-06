import 'dart:convert';
import 'dart:developer';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:yuri_reader/repositories/settings_repository.dart';
import 'package:yuri_reader/services/fetch_sources_list.dart';
import 'package:yuri_reader/services/http/m_client.dart';
import 'package:yuri_reader/utils/platform_utils.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
part 'check_for_update.g.dart';

@riverpod
class CheckForAppUpdates extends _$CheckForAppUpdates {
  @override
  bool build() {
    return settingsRepository.current.checkForAppUpdates ?? true;
  }

  void set(bool value) {
    state = value;
    settingsRepository.update((s) => s.checkForAppUpdates = value);
  }
}

/// Convenience alias: (version, body, htmlUrl, assets, mangayomiBody).
/// [mangayomiBody] carries the latest upstream mangayomi release notes, shown
/// in the update dialog as a wrapped "Mangayomi changelog" section.
typedef UpdateInfo = (
  String,
  String,
  String,
  List<dynamic>,
  String,
);

/// Automatic update-check provider.
///
/// Respects the user's [checkForAppUpdatesProvider] preference.  Returns
/// [UpdateInfo] when a newer version exists and downloadable assets are ready,
/// `null` otherwise.
@riverpod
Future<UpdateInfo?> checkForUpdate(Ref ref) async {
  if (!ref.read(checkForAppUpdatesProvider)) return null;
  return _getUpdateIfAvailable();
}

/// Compares the running version against the latest release.
/// Returns [UpdateInfo] when an update is available and assets for the current
/// platform are ready, or `null` when already up-to-date or assets are still building.
Future<UpdateInfo?> _getUpdateIfAvailable() async {
  final info = await PackageInfo.fromPlatform();
  if (kDebugMode) {
    log(info.data.toString());
  }
  final latest = await _fetchLatestRelease();
  if (compareVersions(info.version, latest.$1) >= 0) {
    return null;
  }
  if (!_hasPlatformAssets(latest.$4)) {
    return null;
  }
  return latest;
}

/// Validates that release assets for the current platform are present.
/// Avoids notifying users while CI build workflows are still running.
bool _hasPlatformAssets(List<dynamic> assets) {
  if (assets.isEmpty) return false;

  final assetUrls = assets
      .whereType<String>()
      .map((url) => url.toLowerCase())
      .toList();
  if (assetUrls.isEmpty) return false;

  if (Platform.isAndroid) {
    if (isTv) {
      return assetUrls.any(
        (url) => url.endsWith('.apk') && url.contains('android-tv'),
      );
    }
    return assetUrls.any(
      (url) => url.endsWith('.apk') && !url.contains('android-tv'),
    );
  } else if (Platform.isIOS) {
    return assetUrls.any((url) => url.endsWith('.ipa'));
  } else if (Platform.isMacOS) {
    return assetUrls.any((url) => url.endsWith('.dmg') || url.endsWith('.pkg'));
  } else if (Platform.isWindows) {
    return assetUrls.any(
      (url) =>
          url.endsWith('.exe') ||
          url.endsWith('.msix') ||
          (url.endsWith('.zip') && url.contains('windows')),
    );
  } else if (Platform.isLinux) {
    return assetUrls.any((url) => url.endsWith('-linux.tar.gz'));
  }
  return true;
}

/// Performs an update check unconditionally, ignoring the auto-update setting.
Future<UpdateInfo?> performManualUpdateCheck() => _getUpdateIfAvailable();

/// Fetches the latest release info (Yuri-Reader + wrapped mangayomi notes)
/// without any version comparison - used by the "What's new" view.
Future<UpdateInfo> fetchLatestReleaseInfo() => _fetchLatestRelease();

Future<UpdateInfo> _fetchLatestRelease() async {
  final http = MClient.init(reqcopyWith: {'useDartHttpClient': true});
  final res = await http.get(
    Uri.parse(
      'https://api.github.com/repos/MenaHere/Yuri-Reader/releases/latest',
    ),
    headers: {'Accept': 'application/vnd.github.v3+json'},
  );
  if (res.statusCode != 200) {
    throw HttpException('GitHub releases check failed: ${res.statusCode}');
  }
  final release = jsonDecode(res.body) as Map<String, dynamic>;
  final tagName =
      (release['tag_name'] as String?) ?? (release['name'] as String?) ?? '';
  final cleanVersion = tagName
      .trim()
      .replaceFirst(RegExp(r'^[vV]'), '')
      .split('+')
      .first;
  if (cleanVersion.isEmpty) {
    throw const FormatException('the latest release has no version number');
  }

  // The wrapped "Mangayomi changelog" section: upstream's latest release
  // notes, fetched alongside so the dialog can show both.
  String mangayomiBody = '';
  try {
    final mres = await http.get(
      Uri.parse(
        'https://api.github.com/repos/mangayomi-forked/mangayomi-forked-legacy/releases/latest',
      ),
    );
    final mrelease = jsonDecode(mres.body) as Map<String, dynamic>;
    mangayomiBody = mrelease['body'].toString();
  } catch (_) {
    // Upstream unreachable - the wrapped section is simply omitted.
  }

  return (
    cleanVersion,
    (release['body'] as String?) ?? '',
    (release['html_url'] as String?) ?? '',
    ((release['assets'] as List<dynamic>?) ?? [])
        .map(
          (asset) => (asset as Map<String, dynamic>)['browser_download_url']
              ?.toString(),
        )
        .whereType<String>()
        .toList(),
    mangayomiBody,
  );
}
