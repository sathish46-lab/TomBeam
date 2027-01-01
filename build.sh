#!/usr/bin/env bash
# Builds the signed Android APK and the macOS .app + .dmg into ./dist
# Usage: ./build.sh [all|android|mac|dev]
# `dev` builds the side-by-side dev variants (Mirroring Dev.app and
# MirroringDev.apk) into ./dist-dev without touching ./dist.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")" && pwd)"
DIST="$ROOT/dist"
DEV_DIST="$ROOT/dist-dev"
TARGET="${1:-all}"
die() { echo "ERROR: $*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || die "missing '$1'. $2"; }

guard_build_number() {
  local project_yml="$ROOT/apps/macos/project.yml"
  [ -f "$project_yml" ] || die "project.yml not found at $project_yml"
  local new_build
  new_build="$(grep -E 'CURRENT_PROJECT_VERSION:' "$project_yml" | head -1 | grep -oE '[0-9]+')"
  [ -n "$new_build" ] || die "Could not read CURRENT_PROJECT_VERSION from project.yml"

  local latest_tag latest_build=""
  latest_tag="$(gh api repos/sathish46-lab/TomBeam/releases/latest -q '.tag_name' 2>/dev/null)" || latest_tag=""
  if [ -n "$latest_tag" ]; then
    local appcast_url="https://github.com/sathish46-lab/TomBeam/releases/download/$latest_tag/appcast.xml"
    local tmp_ac; tmp_ac="$(mktemp)"
    if curl -fsSL "$appcast_url" -o "$tmp_ac" 2>/dev/null; then
      latest_build="$(grep -oE 'sparkle:version="[0-9]+"' "$tmp_ac" | head -1 | grep -oE '[0-9]+')"
    fi
    rm -f "$tmp_ac"
  fi

  if [ -n "$latest_build" ] && [ "$new_build" -le "$latest_build" ]; then
    die "Build number $new_build is not higher than latest published $latest_build. Bump CURRENT_PROJECT_VERSION in project.yml."
  fi
}

guard_appcast_matches_app() {
  local appcast="$DIST/appcast.xml"
  [ -f "$appcast" ] || die "appcast.xml not generated"
  local ac_build
  ac_build="$(grep -oE 'sparkle:version="[0-9]+"' "$appcast" | head -1 | grep -oE '[0-9]+')"
  [ -n "$ac_build" ] || die "appcast.xml missing sparkle:version"

  local app_build
  app_build="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$DIST/Mirroring.app/Contents/Info.plist" 2>/dev/null)"
  [ -n "$app_build" ] || die "Could not read CFBundleVersion from Mirroring.app"

  if [ "$ac_build" != "$app_build" ]; then
    die "appcast sparkle:version=$ac_build does not match Mirroring.app CFBundleVersion=$app_build. Regenerate appcast from the final DMG."
  fi
}

guard_versions_match_tag() {
  # macOS: read CFBundleShortVersionString and CFBundleVersion from the built .app
  local app="$DIST/Mirroring.app"
  local app_ver app_build
  if [ -d "$app" ]; then
    app_ver="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist" 2>/dev/null)"
    app_build="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$app/Contents/Info.plist" 2>/dev/null)"
    [ -n "$app_ver" ] || die "Could not read CFBundleShortVersionString from Mirroring.app"
    [ -n "$app_build" ] || die "Could not read CFBundleVersion from Mirroring.app"
  fi

  # appcast: read sparkle:shortVersionString and sparkle:version
  local appcast="$DIST/appcast.xml"
  local ac_ver ac_build
  if [ -f "$appcast" ]; then
    ac_ver="$(grep -oE 'sparkle:shortVersionString="[0-9.]+"' "$appcast" | head -1 | grep -oE '[0-9.]+')"
    ac_build="$(grep -oE 'sparkle:version="[0-9]+"' "$appcast" | head -1 | grep -oE '[0-9]+')"
    [ -n "$ac_ver" ] || die "appcast.xml missing sparkle:shortVersionString"
    [ -n "$ac_build" ] || die "appcast.xml missing sparkle:version"
  fi

  # Android: read versionName and versionCode from the built APK via aapt
  local apk="$DIST/Mirroring.apk"
  local apk_ver apk_code
  if [ -f "$apk" ] && [ -n "${ANDROID_HOME:-}" ]; then
    local aapt="${ANDROID_HOME}/build-tools/$(ls "$ANDROID_HOME/build-tools" | sort -V | tail -1)/aapt"
    [ -x "$aapt" ] || die "aapt not found at $aapt"
    apk_ver="$("$aapt" dump badging "$apk" 2>/dev/null | grep -oE "versionName=['\"][0-9.]+['\"]" | head -1 | grep -oE '[0-9.]+')"
    apk_code="$("$aapt" dump badging "$apk" 2>/dev/null | grep -oE "versionCode=['\"][0-9]+['\"]" | head -1 | grep -oE '[0-9]+')"
    [ -n "$apk_ver" ] || die "Could not read versionName from $apk"
    [ -n "$apk_code" ] || die "Could not read versionCode from $apk"
  fi

  # Cross-artifact consistency: all marketing versions must match
  local versions=()
  [ -n "$app_ver" ] && versions+=("$app_ver")
  [ -n "$ac_ver" ] && versions+=("$ac_ver")
  [ -n "$apk_ver" ] && versions+=("$apk_ver")
  if [ "${#versions[@]}" -ge 2 ]; then
    local first="${versions[0]}"
    for v in "${versions[@]:1}"; do
      [ "$v" = "$first" ] || die "Marketing version mismatch: ${versions[*]} (all must match the release tag)."
    done
  fi

  # Build numbers must match across macOS and appcast
  local builds=()
  [ -n "$app_build" ] && builds+=("$app_build")
  [ -n "$ac_build" ] && builds+=("$ac_build")
  if [ "${#builds[@]}" -ge 2 ]; then
    local first="${builds[0]}"
    for b in "${builds[@]:1}"; do
      [ "$b" = "$first" ] || die "Build number mismatch: ${builds[*]} (all must match the release tag)."
    done
  fi

  # Android versionCode should equal macOS build number when both are present
  if [ -n "$apk_code" ] && [ -n "$app_build" ] && [ "$apk_code" != "$app_build" ]; then
    die "Android versionCode=$apk_code does not match macOS CFBundleVersion=$app_build (both must match the release tag)."
  fi
}
case "$TARGET" in all|android|mac|dev) ;; *) die "use: all, android, mac or dev";; esac

prepare_android_signing() {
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
}

build_android() {
  prepare_android_signing
  (cd "$ROOT/apps/android" && ./gradlew clean testReleaseUnitTest assembleRelease)
  cp "$ROOT/apps/android/app/build/outputs/apk/release/app-release.apk" "$DIST/Mirroring.apk"
}

build_android_dev() {
  prepare_android_signing
  (cd "$ROOT/apps/android" && ./gradlew clean testReleaseUnitTest testDevUnitTest assembleDev)
  cp "$ROOT/apps/android/app/build/outputs/apk/dev/app-dev.apk" "$DEV_DIST/MirroringDev.apk"
}

prepare_mac_signing() {
  local sign="$HOME/.mirroring-signing"
  mkdir -p "$sign"; chmod 700 "$sign"
  if [ -n "${SIGN_IDENTITY:-}" ]; then
    MAC_SIGN_ID="$SIGN_IDENTITY"
    MAC_SIGN_KEYCHAIN=""
    return
  fi
  need openssl "Install OpenSSL."
  local kc="$sign/codesign.keychain-db"
  [ -f "$sign/codesign.pass" ] || (umask 077; openssl rand -hex 24 > "$sign/codesign.pass")
  local pass; pass="$(cat "$sign/codesign.pass")"
  [ -f "$kc" ] || security create-keychain -p "$pass" "$kc"
  security unlock-keychain -p "$pass" "$kc"
  local cn="TomBeam Dev"
  local hash
  hash="$(security find-identity -v -p codesigning "$kc" | awk -v cn="$cn" 'index($0, cn) { print $2; exit }')"
  if [ -z "$hash" ]; then
    local tmp; tmp="$(mktemp -d)"
    cat > "$tmp/cert.cnf" <<'EOF'
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = TomBeam Dev
[ext]
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
basicConstraints = critical,CA:FALSE
EOF
    openssl req -x509 -newkey rsa:2048 -nodes -keyout "$tmp/key.pem" -out "$tmp/cert.pem" \
      -days 3650 -config "$tmp/cert.cnf" >/dev/null 2>&1
    openssl pkcs12 -export -legacy -inkey "$tmp/key.pem" -in "$tmp/cert.pem" \
      -out "$tmp/id.p12" -passout pass:"$pass" -name "$cn" >/dev/null 2>&1
    security import "$tmp/id.p12" -k "$kc" -P "$pass" -T /usr/bin/codesign >/dev/null
    security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$pass" "$kc" >/dev/null 2>&1 || true
    security add-trusted-cert -r trustRoot -k "$kc" "$tmp/cert.pem" >/dev/null 2>&1 || true
    rm -rf "$tmp"
    hash="$(security find-identity -v -p codesigning "$kc" | awk -v cn="$cn" 'index($0, cn) { print $2; exit }')"
  fi
  [ -n "$hash" ] || die "Could not create a stable macOS signing identity in $kc"
  MAC_SIGN_ID="$hash"
  MAC_SIGN_KEYCHAIN="$kc"
  local -a old_list=()
  local line
  while IFS= read -r line; do
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line#\"}"
    line="${line%\"}"
    [ -n "$line" ] && old_list+=("$line")
  done <<< "$(security list-keychains -d user)"
  MAC_SIGN_OLD_LIST=()
  if [ "${#old_list[@]}" -gt 0 ]; then
    MAC_SIGN_OLD_LIST=("${old_list[@]}")
    security list-keychains -d user -s "$kc" "${old_list[@]}"
  else
    security list-keychains -d user -s "$kc"
  fi
}

restore_mac_signing_keychains() {
  if [ -n "${MAC_SIGN_KEYCHAIN:-}" ]; then
    if [ "${#MAC_SIGN_OLD_LIST[@]}" -gt 0 ]; then
      security list-keychains -d user -s "${MAC_SIGN_OLD_LIST[@]}" >/dev/null 2>&1 || true
    else
      security list-keychains -d user -s "$HOME/Library/Keychains/login.keychain-db" >/dev/null 2>&1 || true
    fi
  fi
}

build_mac() {
  guard_build_number
  [ "$(uname)" = "Darwin" ] || die "Mac build needs macOS."
  need xcodebuild "Install Xcode."
  need xcodegen "brew install xcodegen"
  local dd="$ROOT/.build/mac"
  (cd "$ROOT/apps/macos" && xcodegen generate)
  GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null \
    xcodebuild -project "$ROOT/apps/macos/Mirroring.xcodeproj" -scheme Mirroring \
    -configuration Release -derivedDataPath "$dd" -destination 'platform=macOS,arch=arm64' \
    CODE_SIGNING_ALLOWED=NO clean build
  rm -rf "$DIST/Mirroring.app" "$DIST/Mirroring.dmg" "$DIST/appcast.xml"
  cp -R "$dd/Build/Products/Release/Mirroring.app" "$DIST/"
  prepare_mac_signing
  trap restore_mac_signing_keychains EXIT
  local sign_args=(--sign "$MAC_SIGN_ID")
  [ -n "$MAC_SIGN_KEYCHAIN" ] && sign_args+=(--keychain "$MAC_SIGN_KEYCHAIN")
  codesign --force --deep "${sign_args[@]}" \
    --entitlements "$ROOT/apps/macos/Mirroring/Mirroring.entitlements" \
    "$DIST/Mirroring.app"
  restore_mac_signing_keychains
  trap - EXIT
  codesign --verify --deep --strict "$DIST/Mirroring.app"
  local stage; stage="$(mktemp -d)"
  cp -R "$DIST/Mirroring.app" "$stage/"
  ln -s /Applications "$stage/Applications"
  hdiutil create -volname Mirroring -srcfolder "$stage" -ov -format UDZO "$DIST/Mirroring.dmg"
  rm -rf "$stage"

  local sparkle_bin="${SPARKLE_BIN:-$HOME/.mirroring-signing/sparkle/bin}"
  [ -x "$sparkle_bin/sign_update" ] || die "Sparkle sign_update not found at $sparkle_bin. Set SPARKLE_BIN."
  local -a sparkle_key_args=()
  [ -n "${SPARKLE_ED_KEY_FILE:-}" ] && sparkle_key_args=(--ed-key-file "$SPARKLE_ED_KEY_FILE")
  local repo="sathish46-lab/TomBeam"
  local version build dmg_size dmg_sig pubdate
  version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$DIST/Mirroring.app/Contents/Info.plist")"
  build="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$DIST/Mirroring.app/Contents/Info.plist")"
  dmg_size="$(stat -f%z "$DIST/Mirroring.dmg")"
  dmg_sig="$("$sparkle_bin/sign_update" "${sparkle_key_args[@]}" -p "$DIST/Mirroring.dmg" | tr -d '\n')"
  [ -n "$dmg_sig" ] || die "Sparkle failed to sign Mirroring.dmg"
  pubdate="$(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S +0000')"
  cat > "$DIST/appcast.xml" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle" xmlns:dc="http://purl.org/dc/elements/1.1/">
  <channel>
    <title>Mirroring</title>
    <link>https://github.com/${repo}/releases/latest</link>
    <description>Mirroring updates</description>
    <language>en</language>
    <item>
      <title>Mirroring ${version}</title>
      <link>https://github.com/${repo}/releases/tag/v${version}</link>
      <pubDate>${pubdate}</pubDate>
      <sparkle:version>${build}</sparkle:version>
      <sparkle:shortVersionString>${version}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0</sparkle:minimumSystemVersion>
      <enclosure url="https://github.com/${repo}/releases/download/v${version}/Mirroring.dmg" length="${dmg_size}" type="application/octet-stream" sparkle:version="${build}" sparkle:shortVersionString="${version}" sparkle:edSignature="${dmg_sig}" />
    </item>
  </channel>
</rss>
EOF
  "$sparkle_bin/sign_update" "${sparkle_key_args[@]}" --disable-signing-warning "$DIST/appcast.xml"
  guard_appcast_matches_app
}

build_mac_dev() {
  [ "$(uname)" = "Darwin" ] || die "Mac build needs macOS."
  need xcodebuild "Install Xcode."
  need xcodegen "brew install xcodegen"
  local dd="$ROOT/.build/mac-dev"
  (cd "$ROOT/apps/macos" && xcodegen generate)
  GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null \
    xcodebuild -project "$ROOT/apps/macos/Mirroring.xcodeproj" -scheme MirroringDev \
    -configuration Release -derivedDataPath "$dd" -destination 'platform=macOS,arch=arm64' \
    CODE_SIGNING_ALLOWED=NO clean build
  rm -rf "$DEV_DIST/Mirroring Dev.app"
  cp -R "$dd/Build/Products/Release/Mirroring Dev.app" "$DEV_DIST/"
  prepare_mac_signing
  trap restore_mac_signing_keychains EXIT
  local sign_args=(--sign "$MAC_SIGN_ID")
  [ -n "$MAC_SIGN_KEYCHAIN" ] && sign_args+=(--keychain "$MAC_SIGN_KEYCHAIN")
  codesign --force --deep "${sign_args[@]}" \
    --entitlements "$ROOT/apps/macos/Mirroring/Mirroring.entitlements" \
    "$DEV_DIST/Mirroring Dev.app"
  restore_mac_signing_keychains
  trap - EXIT
  codesign --verify --deep --strict "$DEV_DIST/Mirroring Dev.app"
}

case "$TARGET" in
  all|android|mac)
    mkdir -p "$DIST"
    [ "$TARGET" = "mac" ] || build_android
    [ "$TARGET" = "android" ] || build_mac
    guard_versions_match_tag
    echo "Done. Output:"; ls -lh "$DIST"
    ;;
  dev)
    mkdir -p "$DEV_DIST"
    build_android_dev
    build_mac_dev
    echo "Done. Output:"; ls -lh "$DEV_DIST"
    ;;
esac
