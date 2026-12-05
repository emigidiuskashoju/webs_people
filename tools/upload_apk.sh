#!/usr/bin/env bash
# Run on WINDOWS (Git Bash), from the Webs project folder:
#   cd /D/FlutterCourse/webs_people
#   bash tools/upload_apk.sh
#
# Builds three APKs and uploads them (in 5 MB parts) to the server:
#   app-release.apk              full APK, works on every phone (website download,
#                                and apps up to 1.0.27 which only know this one)
#   app-arm64-v8a-release.apk    for most phones   (about a third of the size)
#   app-armeabi-v7a-release.apk  for older phones  (about a third of the size)
# The app downloads only the small one that fits the phone.
# A checksum per APK lets the server catch a broken upload.
set -euo pipefail

# Server login (user@ip), asked once and kept in .webs_server (not in git)
CONF=".webs_server"
SERVER="${WEBS_SERVER:-$(cat "$CONF" 2>/dev/null || true)}"
if [ -z "$SERVER" ]; then
  read -r -p "Server login (e.g. name@1.2.3.4): " SERVER
  echo "$SERVER" > "$CONF"
fi
REMOTE_DIR="/var/www/downloads"

# Version is read from pubspec.yaml so it can't get out of sync.
VERSION_LINE=$(grep -E '^version:' pubspec.yaml | awk '{print $2}')
echo "Building version $VERSION_LINE"
read -r -p "Is this the new version? (y/n) " ok
[ "$ok" = "y" ] || { echo "Update 'version:' in pubspec.yaml first."; exit 1; }

flutter clean
flutter pub get

OUT="build/upload"
rm -rf "$OUT"; mkdir -p "$OUT"
APK_DIR="build/app/outputs/flutter-apk"

echo "== 1/2 Full APK (every phone)"
flutter build apk --release
cp "$APK_DIR/app-release.apk" "$OUT/"

echo "== 2/2 Small APKs (one per phone type)"
flutter build apk --release --split-per-abi --target-platform android-arm,android-arm64
cp "$APK_DIR/app-arm64-v8a-release.apk" "$APK_DIR/app-armeabi-v7a-release.apk" "$OUT/"

cd "$OUT"
for apk in *.apk; do
  sha256sum "$apk" | awk '{print $1}' > "$apk.sha256"
  split -b 5M "$apk" "$apk.part-"
  echo "  $apk  $(du -h "$apk" | cut -f1)  ($(ls "$apk".part-* | wc -l) parts)"
done

# Clear old parts on the server so they can't mix with the new ones.
ssh "$SERVER" "rm -f $REMOTE_DIR/*.part-* $REMOTE_DIR/*.sha256 $REMOTE_DIR/apk-part-*"

for f in *.part-* *.sha256; do
  for attempt in 1 2 3; do
    if scp -q "$f" "$SERVER:$REMOTE_DIR/"; then
      echo "OK: $f"
      break
    fi
    echo "Retry $attempt for $f..."
    sleep 5
    [ "$attempt" = 3 ] && { echo "FAILED: $f"; exit 1; }
  done
  sleep 1
done

echo
echo "Upload done. Now on the server run:"
echo "  ssh $SERVER"
echo "  bash ~/publish_apk.sh ${VERSION_LINE%%+*} ${VERSION_LINE##*+} \"Your release notes\""
echo "  (add  critical  at the end only for an update everyone MUST install)"
