# Mirroring — test results (2026-12-21)

Scope: Phase 0 UI plus SPEC Part A/B and Part C functions **1** and **2** only. No discovery, QR pairing logic, TLS, capture, or WebRTC session logic exists yet.

## Environment and build

- macOS 26.6 (arm64), Xcode 26.6, system appearance Dark.
- JDK 17 and Android SDK configured; `adb` is not installed and no Android device/emulator is available.
- Build command: `export JAVA_HOME="$(/usr/libexec/java_home -v 17)"; export ANDROID_HOME="$HOME/Library/Android/sdk"; ./build.sh`
- `./build.sh`: **PASS** — Android release APK and macOS app/DMG built into `dist/` (`Mirroring.apk`, `Mirroring.app`, `Mirroring.dmg`).
- Android unit/test task: completed with zero tests; protocol/pairing unit tests are Phase 1.

## Android runtime checks

All Android runtime checks are **NOT RUN** because `adb` is not installed and no device/emulator is available: install `dist/Mirroring.apk`, launch, check every screen, theme after relaunch/rotation, and logcat for crashes.

## Mac runtime checks (actually run)

| # | Test | Result | Evidence |
|---|------|--------|----------|
| 1 | Fresh launch opens small and centered | PASS | Frame `{{355, 226}, {760, 532}}`; content layout `{{0, 0}, {760, 480}}`; title `Devices`. This is the user-requested smaller default, not SPEC's original 900×600. |
| 2 | Sidebar pages switch | PASS | Programmatically selected all sidebar rows; titles became `Devices`, `Pair`, `Mirroring`, `Settings`; window stayed 760×532 / content 760×480. |
| 3 | Minimum size | PASS | Programmatic 100×100 request clamped to frame `{720, 532}` / content `{720, 480}`; `minSize` is `{720, 532}`. |
| 4 | Pages at minimum size | PASS | At clamped minimum, sidebar selection still changes titles to all four pages; window stays `{720, 532}` / content `{720, 480}`. |
| 5 | Relaunch restores size | PASS | Quit and relaunch reopened at `{{355, 226}, {760, 532}}` / content `{720, 480}`. |
| 6 | Theme control and persistence | PASS | Default: `DarkAqua`. Selected `Light` in Settings segmented control: defaults `light`, main and Settings windows `Aqua`, and choice survived relaunch. Selected `System`: defaults `system`, windows returned to `DarkAqua`. |

Visual layout/no-clipping at 720×480 was **not** visually inspected; see "Checks you must do" below.

## Function results

- **Function 1 (resize, navigate, theme): NOT RUN overall.** Programmatic resize/minimum/navigation/restore/theme checks passed, but the visual no-clipping check at 720×480 was not performed, so Function 1 cannot be marked PASS.
- **Function 2 (Empty/Loading/Error/Connected states): NOT RUN.** Preview declarations exist and compile, but no preview was opened in Xcode/Android Studio, and runtime intentionally starts in honest Empty states only.

No real app bugs were found during these checks. Unbuilt features are disabled with “Available in Phase 1 / Phase 2/3” notices.

## Checks you must do yourself

1. Launch `dist/Mirroring.app`; confirm the main window opens small and centered (about 760×532 including title bar), not under the Dock, with sidebar title `Devices`.
2. Switch through `Devices`, `Pair`, `Mirroring`, `Settings`; confirm the window title matches the page and nothing is clipped at the default size or at the 720×480 content minimum.
3. Open `Settings` (menu `Settings…` / Cmd+,); confirm the Permissions row reads `Screen Recording` followed by `Allowed`/`Off`, and the appearance picker switches System/Dark/Light and survives relaunch.
4. Confirm unbuilt primary actions are disabled and labeled “Available in Phase 1” or “Available in Phase 2/3” (pairing code, open mirroring window, Stop sharing, mirroring-window controls).
5. Open the separate Mirroring video window; confirm hover controls appear, video surface is black/aspect-placeholder only, and Fit/Stop/Stats are disabled with phase notices.
6. Rotate/resize the window manually; confirm it cannot be resized below 720×480 content and returns to the last size on relaunch.
