#!/usr/bin/env bash
# Builds the debug Android APK into dist/Mirroring-debug.apk.
# Uses the same signing key as release (MIRROR_KEYSTORE/MIRROR_KS_PASS/MIRROR_KEY_ALIAS)
# so the debug APK installs over release (and vice versa) without losing pairing.
# Usage: ./tools/build-debug.sh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DIST="$ROOT/dist"
mkdir -p "$DIST"

export ANDROID_HOME="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
[ -d "$ANDROID_HOME" ] || { echo "ERROR: Android SDK not found at $ANDROID_HOME" >&2; exit 1; }

if [ -z "${JAVA_HOME:-}" ]; then
  JAVA_HOME="$(/usr/libexec/java_home -v 17 2>/dev/null)" || { echo "ERROR: JDK 17 needed" >&2; exit 1; }
  export JAVA_HOME
fi

# Same signing key as release so debug installs over release without losing pairing.
sign_dir="$HOME/.mirroring-signing"
export MIRROR_KEYSTORE="$sign_dir/release.jks"
export MIRROR_KEY_ALIAS="mirroring"
mkdir -p "$sign_dir"; chmod 700 "$sign_dir"
[ -f "$sign_dir/pass" ] || (umask 077; openssl rand -hex 24 > "$sign_dir/pass")
export MIRROR_KS_PASS="$(cat "$sign_dir/pass")"

(cd "$ROOT/apps/android" && ./gradlew assembleDebug)
cp "$ROOT/apps/android/app/build/outputs/apk/debug/app-debug.apk" "$DIST/Mirroring-debug.apk"
echo "Done. Output: $DIST/Mirroring-debug.apk"
ls -lh "$DIST/Mirroring-debug.apk"
