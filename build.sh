#!/usr/bin/env bash
# Builds the signed Android APK and the macOS .app + .dmg into ./dist
# Usage: ./build.sh [all|android|mac]
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
DIST="$ROOT/dist"
TARGET="${1:-all}"
die() { echo "ERROR: $*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || die "missing '$1'. $2"; }
case "$TARGET" in all|android|mac) ;; *) die "use: all, android or mac";; esac
mkdir -p "$DIST"

build_android() {
  export ANDROID_HOME="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
  [ -d "$ANDROID_HOME" ] || die "Android SDK not found. Install Android Studio."
  if [ -z "${JAVA_HOME:-}" ]; then
    JAVA_HOME="$(/usr/libexec/java_home -v 17 2>/dev/null)" || die "JDK 17 needed: brew install --cask temurin@17"
    export JAVA_HOME
  fi
  need keytool "Install JDK 17."

  # Signing key lives outside the repo. Back it up: updates need the same key.
  local sign="$HOME/.mirroring-signing"
  export MIRROR_KEYSTORE="$sign/release.jks" MIRROR_KEY_ALIAS="mirroring"
  mkdir -p "$sign"; chmod 700 "$sign"
  [ -f "$sign/pass" ] || (umask 077; openssl rand -hex 24 > "$sign/pass")
  MIRROR_KS_PASS="$(cat "$sign/pass")"; export MIRROR_KS_PASS
  [ -f "$MIRROR_KEYSTORE" ] || keytool -genkeypair -keystore "$MIRROR_KEYSTORE" \
    -alias "$MIRROR_KEY_ALIAS" -keyalg RSA -keysize 3072 -validity 10000 \
    -storepass "$MIRROR_KS_PASS" -keypass "$MIRROR_KS_PASS" -dname "CN=Mirroring"

  (cd "$ROOT/apps/android" && ./gradlew clean testReleaseUnitTest assembleRelease)
  cp "$ROOT/apps/android/app/build/outputs/apk/release/app-release.apk" "$DIST/Mirroring.apk"
}

build_mac() {
  [ "$(uname)" = "Darwin" ] || die "Mac build needs macOS."
  need xcodebuild "Install Xcode."
  need xcodegen "brew install xcodegen"
  local dd="$ROOT/.build/mac"
  (cd "$ROOT/apps/macos" && xcodegen generate)
  xcodebuild -project "$ROOT/apps/macos/Mirroring.xcodeproj" -scheme Mirroring \
    -configuration Release -derivedDataPath "$dd" -destination 'platform=macOS,arch=arm64' \
    CODE_SIGNING_ALLOWED=NO clean build
  rm -rf "$DIST/Mirroring.app" "$DIST/Mirroring.dmg"
  cp -R "$dd/Build/Products/Release/Mirroring.app" "$DIST/"
  # Sign with entitlements; ad-hoc when no SIGN_IDENTITY is provided.
  codesign --force --deep --sign "${SIGN_IDENTITY:--}" \
    --entitlements "$ROOT/apps/macos/Mirroring/Mirroring.entitlements" \
    "$DIST/Mirroring.app"
  codesign --verify --deep --strict "$DIST/Mirroring.app"
  local stage; stage="$(mktemp -d)"
  cp -R "$DIST/Mirroring.app" "$stage/"
  ln -s /Applications "$stage/Applications"
  hdiutil create -volname Mirroring -srcfolder "$stage" -ov -format UDZO "$DIST/Mirroring.dmg"
  rm -rf "$stage"
}

[ "$TARGET" = "mac" ] || build_android
[ "$TARGET" = "android" ] || build_mac
echo "Done. Output:"; ls -lh "$DIST"
