import 'package:webs_people/core/i18n/tr.dart';

class AppReleaseInfo {
  final int versionCode;
  final String versionName;

  /// Full APK that works on every phone (used when no smaller one fits).
  final String downloadUrl;
  final String? releaseNotes;

  /// true = everyone must update now (security fixes). false = the user can
  /// update later, so nobody is forced to spend data on every release.
  final bool critical;

  /// Smaller APKs made for one type of phone processor,
  /// e.g. {"arm64-v8a": url, "armeabi-v7a": url}.
  final Map<String, String> downloads;

  /// Download sizes in MB, same keys as [downloads] plus "universal".
  final Map<String, double> sizesMb;

  const AppReleaseInfo({
    required this.versionCode,
    required this.versionName,
    required this.downloadUrl,
    required this.releaseNotes,
    required this.critical,
    this.downloads = const {},
    this.sizesMb = const {},
  });

  factory AppReleaseInfo.fromJson(Map<String, dynamic> json) {
    final versionCode = json['version_code'];
    final versionName = json['version_name']?.toString() ?? '';
    final downloadUrl = json['download_url']?.toString() ?? '';

    if (versionCode is! int || versionName.isEmpty || downloadUrl.isEmpty) {
      throw FormatException(tr('Invalid app release payload.'));
    }

    final downloads = <String, String>{};
    final rawDownloads = json['downloads'];
    if (rawDownloads is Map) {
      rawDownloads.forEach((k, v) {
        if (v is String && v.startsWith('https://')) {
          downloads[k.toString()] = v;
        }
      });
    }

    final sizes = <String, double>{};
    final rawSizes = json['sizes_mb'];
    if (rawSizes is Map) {
      rawSizes.forEach((k, v) {
        if (v is num) sizes[k.toString()] = v.toDouble();
      });
    }

    return AppReleaseInfo(
      versionCode: versionCode,
      versionName: versionName,
      downloadUrl: downloadUrl,
      releaseNotes: json['release_notes']?.toString(),
      critical: json['critical'] == true,
      downloads: downloads,
      sizesMb: sizes,
    );
  }

  /// The smallest APK that works on a phone with processor type [abi]
  /// (falls back to the full APK).
  String urlFor(String? abi) =>
      (abi != null ? downloads[abi] : null) ?? downloadUrl;

  /// Download size for [abi] in MB, if the server told us.
  double? sizeFor(String? abi) =>
      (abi != null && downloads.containsKey(abi) ? sizesMb[abi] : null) ??
      sizesMb['universal'];
}

