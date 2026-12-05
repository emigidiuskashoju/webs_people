import 'dart:io';

import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/network/api_client.dart';
import '../../../core/network/api_endpoints.dart';
import '../models/app_release_info.dart';

class AppUpdateService {
  final ApiClient _apiClient;

  AppUpdateService({ApiClient? apiClient})
    : _apiClient = apiClient ?? ApiClient();

  /// Returns the latest release info, or null if the server
  /// could not be reached or returned invalid data.
  ///
  /// Never throws — the caller should treat a null as
  /// "can't determine, let the user in".
  Future<AppReleaseInfo?> fetchLatestRelease() async {
    try {
      final response = await _apiClient
          .get(ApiEndpoints.appVersion)
          .timeout(const Duration(seconds: 8));

      if (response is! Map<String, dynamic>) return null;

      return AppReleaseInfo.fromJson(response);
    } catch (_) {
      return null;
    }
  }

  /// Returns the app's own version code (e.g. 29 for "1.0.27+29").
  Future<int> getCurrentVersionCode() async {
    final info = await PackageInfo.fromPlatform();
    return normalizeVersionCode(int.tryParse(info.buildNumber) ?? 0);
  }

  /// true if [release] is newer than what is installed. false on a network
  /// failure — we never lock a user out because the server was unreachable.
  Future<bool> isUpdateAvailable(AppReleaseInfo? release) async {
    if (release == null) return false;
    return release.versionCode > await getCurrentVersionCode();
  }

  // ----------------------------------------------------- optional updates

  static const _laterKey = 'update_later';

  /// The user tapped "Later" for this version: don't ask again for 3 days.
  Future<void> remindLater(int versionCode) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _laterKey,
        '$versionCode|${DateTime.now().millisecondsSinceEpoch}',
      );
    } catch (_) {}
  }

  Future<bool> shouldOfferNow(int versionCode) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(_laterKey);
      if (saved == null) return true;
      final parts = saved.split('|');
      if (parts.length != 2 || int.tryParse(parts[0]) != versionCode) {
        return true;
      }
      final at = DateTime.fromMillisecondsSinceEpoch(
        int.tryParse(parts[1]) ?? 0,
      );
      return DateTime.now().difference(at) > const Duration(days: 3);
    } catch (_) {
      return true;
    }
  }
}

/// APKs built for one type of phone processor get 1000 or 2000 added to their
/// version code by Flutter (29 becomes 1029 / 2029). Take that back off so
/// versions compare correctly.
int normalizeVersionCode(int code) => code >= 1000 ? code % 1000 : code;

/// Which processor type this copy of the app runs on: "arm64-v8a",
/// "armeabi-v7a" or "x86_64" (null if unknown — the full APK is used then).
String? currentAbi() {
  final v = Platform.version.toLowerCase();
  if (v.contains('android_arm64')) return 'arm64-v8a';
  if (v.contains('android_arm')) return 'armeabi-v7a';
  if (v.contains('android_x64')) return 'x86_64';
  return null;
}
