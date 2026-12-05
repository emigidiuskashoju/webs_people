#!/usr/bin/env bash
# Run on the SERVER after tools/upload_apk.sh finished:
#   bash ~/publish_apk.sh 1.0.28 30 "Release notes"            <- users can update later
#   bash ~/publish_apk.sh 1.0.28 30 "Release notes" critical   <- everyone must update now
#
#   $1 = version name  (1.0.28)
#   $2 = version code  (30)   <- the number after + in pubspec.yaml
#   $3 = release notes
#   $4 = "critical" only for important fixes (forces the update)
set -euo pipefail

VERSION_NAME="${1:?usage: publish_apk.sh VERSION_NAME VERSION_CODE \"NOTES\" [critical]}"
VERSION_CODE="${2:?missing version code}"
NOTES="${3:?missing release notes}"
CRITICAL=$([ "${4:-}" = "critical" ] && echo true || echo false)

REPO="emigidiuskashoju/webs_people"
DOWNLOADS="/var/www/downloads"
WEB_DIR="/var/www/html/downloads"
BACKEND="/var/www/html/webs_people_backend"
TAG="v$VERSION_NAME"
BASE="https://github.com/$REPO/releases/download/$TAG"
APKS=(app-release.apk app-arm64-v8a-release.apk app-armeabi-v7a-release.apk)

cd "$DOWNLOADS"

# 1. Reassemble every APK and check it arrived complete
declare -A SIZE
for apk in "${APKS[@]}"; do
  ls "$apk".part-* >/dev/null 2>&1 || { echo "Missing parts of $apk in $DOWNLOADS. Run tools/upload_apk.sh again."; exit 1; }
  rm -f "$apk"
  cat "$apk".part-* > "$apk"
  if [ "$(cat "$apk.sha256")" != "$(sha256sum "$apk" | awk '{print $1}')" ]; then
    echo "CHECKSUM MISMATCH for $apk - a part is missing or broken. Run tools/upload_apk.sh again."
    exit 1
  fi
  SIZE[$apk]=$(awk "BEGIN{printf \"%.1f\", $(stat -c%s "$apk")/1048576}")
  echo "OK  $apk  ${SIZE[$apk]} MB"
done
rm -f ./*.part-* ./*.sha256

# 2. GitHub release with the three APKs
gh release create "$TAG" "${APKS[@]}" \
  --repo "$REPO" \
  --title "Webz $VERSION_NAME" \
  --notes "$NOTES"

# 3. Website download (the full APK works on every phone)
sudo cp app-release.apk "$WEB_DIR/webz.apk"
# Only touches the "📦 vX.Y.Z" badge, not other version numbers.
sudo sed -i -E "s/(📦 )v[0-9]+\.[0-9]+\.[0-9]+/\1v$VERSION_NAME/" "$WEB_DIR/index.html"
sudo chown -R www-data:www-data "$WEB_DIR"

# 4. Database row: installed apps see it and offer the small APK that fits the phone
cd "$BACKEND"
NOTES_ESC=${NOTES//\'/\\\'}
php artisan tinker --execute="App\Models\AppRelease::create([
  'version_code' => $VERSION_CODE,
  'version_name' => '$VERSION_NAME',
  'download_url' => '$BASE/app-release.apk',
  'downloads' => ['arm64-v8a' => '$BASE/app-arm64-v8a-release.apk', 'armeabi-v7a' => '$BASE/app-armeabi-v7a-release.apk'],
  'sizes_mb' => ['universal' => ${SIZE[app-release.apk]}, 'arm64-v8a' => ${SIZE[app-arm64-v8a-release.apk]}, 'armeabi-v7a' => ${SIZE[app-armeabi-v7a-release.apk]}],
  'release_notes' => '$NOTES_ESC',
  'critical' => $CRITICAL,
]); echo 'DB row created';"

echo
echo "Released $TAG (critical: $CRITICAL)"
echo "  Small APKs: ${SIZE[app-arm64-v8a-release.apk]} MB / ${SIZE[app-armeabi-v7a-release.apk]} MB   Full APK: ${SIZE[app-release.apk]} MB"
echo "  GitHub:  https://github.com/$REPO/releases/tag/$TAG"
echo "  Website: https://webzapp.org/downloads/"
