import 'package:flutter_test/flutter_test.dart';
import 'package:webs_people/features/update/models/app_release_info.dart';
import 'package:webs_people/features/update/services/app_update_service.dart';

void main() {
  test('per-phone APKs (1029 / 2029) count as version 29', () {
    expect(normalizeVersionCode(29), 29);
    expect(normalizeVersionCode(1029), 29);
    expect(normalizeVersionCode(2029), 29);
    expect(normalizeVersionCode(4031), 31);
  });

  final json = {
    'version_code': 30,
    'version_name': '1.0.28',
    'download_url': 'https://github.com/x/releases/download/v1.0.28/app-release.apk',
    'release_notes': 'Smaller updates',
    'critical': false,
    'downloads': {
      'arm64-v8a': 'https://github.com/x/releases/download/v1.0.28/app-arm64-v8a-release.apk',
      'armeabi-v7a': 'https://github.com/x/releases/download/v1.0.28/app-armeabi-v7a-release.apk',
      'bad': 'http://not-https.example',
    },
    'sizes_mb': {'universal': 58.4, 'arm64-v8a': 21.3, 'armeabi-v7a': 18.9},
  };

  test('each phone gets the smallest APK made for it', () {
    final r = AppReleaseInfo.fromJson(json);
    expect(r.critical, isFalse);
    expect(r.urlFor('arm64-v8a'), endsWith('app-arm64-v8a-release.apk'));
    expect(r.urlFor('armeabi-v7a'), endsWith('app-armeabi-v7a-release.apk'));
    expect(r.urlFor('x86_64'), endsWith('app-release.apk'));     // no small APK: the full one
    expect(r.urlFor(null), endsWith('app-release.apk'));
    expect(r.downloads.containsKey('bad'), isFalse);              // only https links
    expect(r.sizeFor('arm64-v8a'), 21.3);
    expect(r.sizeFor('x86_64'), 58.4);
  });

  test('an older server answer (no per-phone APKs) still works', () {
    final r = AppReleaseInfo.fromJson({'version_code': 29, 'version_name': '1.0.27', 'download_url': 'https://a/app-release.apk', 'critical': true});
    expect(r.critical, isTrue);
    expect(r.urlFor('arm64-v8a'), 'https://a/app-release.apk');
    expect(r.sizeFor('arm64-v8a'), isNull);
  });
}
