# Mirroring — test results (2026-12-21)

Scope: Phase 0 UI plus SPEC Part A/B and Part C functions **1** and **2** only. Phase 1 implements Bonjour discovery and QR-only pairing; Phase 2+ (video, WebRTC, capture) not implemented.

## Environment and build

- macOS 26.6 (arm64), Xcode 26.6, system appearance Dark.
- Android device attached: `0008634A8000305` (Nothing phone), `adb` available after `export PATH="$HOME/Library/Android/sdk/platform-tools:$PATH"`.
- Build command: `export JAVA_HOME="$(/usr/libexec/java_home -v 17)"; export ANDROID_HOME="$HOME/Library/Android/sdk"; ./build.sh`
- `./build.sh`: **PASS** — Android release APK and macOS app/DMG built into `dist/` (`Mirroring.apk`, `Mirroring.app`, `Mirroring.dmg`).
- Android unit/test task: completed with zero tests initially; Phase 1 unit tests added.
- macOS Swift unit tests: test target added to `apps/macos/project.yml` with three test files (`CertificateFingerprintTest`, `PairingStoreTest`, `SignalingParserTest`). Tests compile against the app target but cannot be executed headless (no XCTest module for standalone `swiftc`, and `xcodebuild test` crashes on headless macOS). Marked NOT RUN.

## Android runtime checks (device `0008634A8000305`)

Installed `dist/Mirroring.apk` and launched `com.mirroring.android/.MainActivity`.

| # | Test | Result | Evidence |
|---|------|--------|----------|
| A1 | Install and launch | PASS | `adb install -r -d` succeeded; `MainActivity` resumed. |
| A2 | Home screen | PASS | Title `Devices`, subtitle `Paired Macs on this Wi-Fi network.`, Empty state `No Macs paired yet`, disabled Pair button labeled `Available in Phase 1`, bottom navigation Home/Settings. |
| A3 | Settings screen | PASS | Bottom nav opens Settings; title `Settings`; Appearance radio buttons System/Dark/Light; About `Version 0.1.0 (1)` and `LAN only...`. |
| A4 | Mirroring screen | PASS | Home top-bar `Mirroring status` opens Mirroring; Empty state `Not sharing`, body, `Go to Home`, Back. |
| A5 | Pair screen reachable at runtime | NOT RUN | Pair button is intentionally disabled (`Available in Phase 1`) because pairing is Phase 1; the Pair screen exists in navigation but is not opened from the running Phase 0 app. |
| A6 | Theme persistence across relaunch | PASS | Selected `Light` in Settings, force-stopped and relaunched; Settings radio `Light` remained checked. Restored `System` afterward. |
| A7 | Rotation | NOT RUN | Could not force device rotation via `settings put system user_rotation`/`accelerometer_rotation` on this device; requires physical rotation/manual check. Settings restored to portrait/auto-rotate after the attempt. |
| A8 | Logcat crashes | PASS | No `FATAL EXCEPTION` or package crash entries for `com.mirroring.android` during install/launch/screens/theme/rotation tests. |

## Android unit test results

| # | Test | Result | Evidence |
|---|------|--------|----------|
| AT1 | `testReleaseUnitTest` (26 tests: 9 PairingStoreTest + 17 ProtocolParserTest) | PASS | 26 tests run, 0 failures, 0 errors. Covers token lifecycle, lockout at 5 failures, reused/expired tokens, protocol envelope/QR parsing, certificate fingerprint validation. |

## Mac runtime checks

| # | Test | Result | Evidence |
|---|------|--------|----------|
| M1 | Fresh launch opens small and centered | PASS | Frame `{{355, 226}, {760, 532}}`; content layout `{{0, 0}, {760, 480}}`; title `Devices`. This is the user-requested smaller default, not SPEC's original 900×600. |
| M2 | Sidebar pages switch | PASS | Programmatically selected all four sidebar rows; titles became `Devices`, `Pair`, `Mirroring`, `Settings`; window stayed 760×532 / content 760×480 at default size. |
| M3 | Minimum size | PASS | Programmatic 100×100 request clamped to frame `{720, 532}` / content `{720, 480}`; `minSize` is `{720, 532}`. |
| M4 | Pages at minimum size | PASS | At clamped minimum, sidebar selection still changes titles to all four pages; window stays `{720, 532}` / content `{720, 480}`. |
| M5 | Relaunch restores size | PASS | After resizing and quitting, relaunch restored the last size. Default centered size applies when no saved size exists. |
| M6 | Theme control and persistence | PASS | Default `DarkAqua`. `Light` stored `light`, windows `Aqua`, survived relaunch. `System` restored `DarkAqua` on Dark system appearance. |
| M7 | Settings via Cmd+, | PASS | Mirroring menu item `Settings…` has key equivalent `,` with Command modifier; activating it opened a centered 560×520 `Mirroring Settings` window. |
| M8 | Bonjour discovery (`_mirroring._tcp`) | NOT RUN | App launches but Bonjour advertisement not verified. `dns-sd -B _mirroring._tcp` returned no services during manual test — likely because `CertificateStore.secIdentity` returns nil on first launch (no certificate generated yet), so `startServer()` returns early. Requires investigation: Mac app needs to generate its self-signed cert on first launch before the signaling server can start advertising. |

## Mac unit tests

| # | Test | Result | Evidence |
|---|------|--------|----------|
| MT1 | `CertificateFingerprintTest`, `PairingStoreTest`, `SignalingParserTest` | NOT RUN | Swift test files written and compile against the app target, but cannot be executed in this headless environment (no XCTest module available for standalone `swiftc`, and `xcodebuild test` crashes on headless macOS). |

## Function results

- **Function 1 (resize, navigate, theme): NOT RUN overall (partially verified).** Mac resize bounds, sidebar navigation titles, minimum size, size restoration, Settings shortcut, and theme persistence passed. The visual no-clipping check at 720×480 and all Android visual/rotation checks remain NOT RUN.
- **Function 2 (Empty/Loading/Error/Connected states): NOT RUN.** Preview declarations exist and compile, but no preview was opened in Xcode/Android Studio, and runtime intentionally starts in honest Empty states only.

## Checks you must do yourself

1. Launch `dist/Mirroring.app`; confirm the main window opens small and centered (about 760×532 including title bar), not under the Dock, with sidebar title `Devices`.
2. Switch through `Devices`, `Pair`, `Mirroring`, `Settings`; confirm the window title matches the page and nothing is clipped at the default size or at the 720×480 content minimum.
3. Open `Settings` (menu `Settings…` / Cmd+,); confirm the Permissions row reads `Screen Recording` followed by `Allowed`/`Off`, and the appearance picker switches System/Dark/Light and survives relaunch.
4. Confirm unbuilt primary actions are disabled and labeled “Available in Phase 1” / “Available in Phase 2/3” (pairing code, open mirroring window, Stop sharing, mirroring-window controls).
5. Open the separate Mirroring video window; confirm hover controls appear, video surface is black/aspect-placeholder only, and Fit/Stop/Stats are disabled with phase notices.
6. Rotate/resize the window manually; confirm it cannot be resized below 720×480 content and returns to the last size on relaunch.
7. On the Android device, physically rotate the screen and confirm the app layout remains usable with safe insets; return to portrait/auto-rotate afterward.
8. Investigate why Mac Bonjour advertisement does not appear: `CertificateStore.secIdentity` likely returns nil on first launch because no certificate has been generated yet, so `startServer()` returns early. The Mac app needs to generate its self-signed cert on first launch before the signaling server can start advertising `_mirroring._tcp`.
