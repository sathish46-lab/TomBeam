# Mirroring — test results (2026-12-21)

Scope: Phase 0 UI plus SPEC Part A/B and Part C functions **1** and **2** only. No discovery, QR pairing logic, TLS, capture, or WebRTC session logic exists yet and none is claimed here.

Environment:
- macOS 26.6 (arm64), Xcode 26.6, system appearance Dark.
- JDK 17, Android SDK installed; no Android emulator or physical device was available.
- Build command: `export JAVA_HOME="$(/usr/libexec/java_home -v 17)"; export ANDROID_HOME="$HOME/Library/Android/sdk"; ./build.sh`

## Build and automated checks

| # | Check | Result | Notes |
|---|---|---|---|
| A1 | Full `./build.sh` | PASS | Android `testReleaseUnitTest assembleRelease` and macOS Release build completed. Produced `dist/Mirroring.apk` (68M), `dist/Mirroring.app`, `dist/Mirroring.dmg` (13M). |
| A2 | Unit tests for functions 1 and 2 | NOT RUN | The repository has no Phase 0 unit test sources; the Gradle test task completed with zero tests. Protocol parsing and pairing unit tests belong to Phase 1. |
| A3 | Android UI/instrumentation tests | NOT RUN | No emulator/device; no Android UI tests exist yet. |

## Manual and functional checklist

| # | Function | Test | Result | Evidence / notes |
|---|---|---|---|---|
| 1 | 1 | Mac fresh launch opens at the small centered default | PASS | Latest user-requested default is 760×520 content, not SPEC's 900×600. Fresh launch measured frame `{{355, 226}, {760, 532}}`, content layout `{{0, 0}, {760, 480}}`, title `Devices`. A dedicated stable `MainWindowView` identity prevents the old Phase 0 restored frame from overriding it. |
| 2 | 1 | Mac minimum size can be reached and cannot be exceeded downward | PASS | Requesting a 100×100 frame clamped to window frame `{720, 532}` and content layout `{720, 480}`. |
| 3 | 1 | Mac sidebar navigation keeps minimum size across every page | PASS | Programmatically selected all four sidebar rows at both default size and minimum size. Titles changed to `Devices`, `Pair`, `Mirroring`, `Settings`; window stayed 760×532 at default and 720×532 (content 720×480) at minimum. |
| 4 | 1 | Mac window size is restored on relaunch | PASS | Resized to 880×600, quit, relaunched, and measured 880×600 again. Reset to centered 760×532 and confirmed that it survives relaunch. |
| 5 | 1 | Mac theme control persists across relaunch | PASS | Selected `Light` in the Settings segmented control: `appearance` stored `light`, both main and Settings windows became `NSAppearanceNameAqua`, and the choice survived relaunch. Selected `System` in the control: stored `system`, windows returned to `NSAppearanceNameDarkAqua` on the Dark system appearance. |
| 6 | 1 | Mac Settings opens from the Cmd+, menu command | PASS | The Mirroring menu contains `Settings…` with key equivalent `,` and Command modifier; activating it opened a centered 560×520 `Mirroring Settings` window. A literal hardware/synthetic key press was not injected; menu shortcut wiring and its action were verified. |
| 7 | 1 | Mac no visual clipping at 720×480 across all pages | NOT RUN | The pages use ScrollViews and minimum/general layout geometry was measured programmatically, but visual clipping was not inspected. Self-captured PNGs are not accepted as visual confirmation; requires user visual confirmation. |
| 8 | 1 | Android appearance persistence across relaunch | NOT RUN | `SharedPreferences` wiring exists and compiles; no emulator/device to launch and relaunch the app. |
| 9 | 1 | Android navigation and edge-to-edge safe insets | NOT RUN | Material 3 bottom navigation (Home, Settings), full-screen Pair/Mirroring routes, and Scaffold/NavigationBar inset handling exist and compile; not exercised on a device. |
| 10 | 2 | Preview declarations exist for Empty, Loading, Error and Connected states | PASS (declarations only) | Previews exist and compile for Mac Home, Pair, Mirroring, Mirroring window, and Settings; previews exist for Android Home, Pair, Mirroring, and Settings states. |
| 11 | 2 | Every preview was opened in the Xcode/Android Studio preview canvas | NOT RUN | Preview canvases cannot be driven from the CLI in this environment. This is required for Function 2 to pass. |
| 12 | 2 | Runtime Empty, Loading, Error and Connected states | NOT RUN | Running apps intentionally start in honest Empty states. Loading/Error/Connected states are implemented as preview-only views and are not simulated at runtime. |
| 13 | B | Mac Devices empty state and `Pair a device` primary action are visible and correctly styled | NOT RUN | Source and build verified; visual confirmation was not performed. |
| 14 | B | Mac Pair active QR card, Mirroring hover controls, fit action, and aspect lock | NOT RUN | Implemented and compiles; active QA states are preview-only and no live mirroring session exists yet. |
| 15 | B | Mac Screen Recording settings deep link | NOT RUN | Implemented; not invoked because it would open System Settings. |
| 16 | B | Android screen layouts, colors, bottom bar, and previews visually verified | NOT RUN | No emulator/device and preview canvases were not opened. |
| 17 | B | Unbuilt features are disabled with phase notices | NOT RUN (build verified) | Pairing, discovery, screen sharing, video window, and Stop buttons are disabled with “Available in Phase 1” or “Available in Phase 2/3”. Source and `./build.sh` verified; runtime visual confirmation was not performed. |

## Function results

- **Function 1 (resize, navigate, theme): NOT RUN overall (partially verified).** Mac resize bounds, sidebar navigation titles, size restoration, Settings shortcut wiring, and theme persistence passed. The visual no-clipping check and all Android runtime checks remain NOT RUN.
- **Function 2 (Empty, Loading, Error, Connected states): NOT RUN.** Preview declarations exist and compile, but no preview was opened and the states were not exercised at runtime.

No test above was marked PASS without running it. Visual appearance and preview opening require manual confirmation on this Mac and an Android emulator/device.
