#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Build Daily Updater for Android: cd android && nix-shell sdk.nix --run ./build.sh
set -euo pipefail
cd "$(dirname "$0")"
BT=$ANDROID_HOME/build-tools/35.0.0
JAR=$ANDROID_HOME/platforms/android-35/android.jar
VERSION_CODE=${VERSION_CODE:-1}
VERSION_NAME=${VERSION_NAME:-1.0.0}

rm -rf build && mkdir -p build/gen build/classes build/dex build/assets

"$BT/aapt2" compile --dir res -o build/res.zip
"$BT/aapt2" link -I "$JAR" --manifest AndroidManifest.xml --java build/gen \
  --min-sdk-version 26 --target-sdk-version 34 \
  --version-code "$VERSION_CODE" --version-name "$VERSION_NAME" \
  -o build/unsigned.apk build/res.zip
javac -nowarn --release 8 -encoding UTF-8 -classpath "$JAR" \
  -d build/classes $(find src build/gen -name '*.java')
"$BT/d8" --release --min-api 26 --lib "$JAR" --output build/dex $(find build/classes -name '*.class')
(cd build/dex && zip -q ../unsigned.apk classes.dex)
"$BT/zipalign" -f -p 4 build/unsigned.apk build/aligned.apk

if [ ! -f release.keystore ]; then
  PASS=$(head -c 24 /dev/urandom | base64 | tr -dc 'A-Za-z0-9')
  echo "$PASS" > release.keystore.password
  chmod 600 release.keystore.password
  keytool -genkeypair -keystore release.keystore -storepass "$PASS" -keypass "$PASS" \
    -alias dailyupdater -keyalg RSA -keysize 3072 -validity 10000 \
    -dname "CN=Daily Updater" >/dev/null 2>&1
fi

"$BT/apksigner" sign --ks release.keystore --ks-key-alias dailyupdater \
  --ks-pass file:release.keystore.password --out build/DailyUpdater.apk build/aligned.apk
"$BT/apksigner" verify build/DailyUpdater.apk
echo "Built build/DailyUpdater.apk"
