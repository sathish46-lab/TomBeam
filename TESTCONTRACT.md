# Test contract (so ./matrix.sh can test the real apps)

Read AGENTS.md and MODES.md first. Implement this exactly.
## Mac app (all builds, it only logs status, never secrets)

Every second while the app runs, log with os_log, subsystem
`com.mirroring.macos`, category `TestState`, privacy `%{public}`:

    TESTSTATE state=<idle|connecting|receiving|lost> mode=<wifi|usb|none> media=<tcp|udp|none> fps=<int> size=<W>x<H> session=<first 8 chars or none> transport=<wifi|usb>

fps and size come from decoded frames, not from packets. Use 0 and 0x0 when idle.

## Android app (DEBUG build type only)
- A receiver `com.mirroring.android.debug.TestControlReceiver` in src/debug only
  (manifest and code). It must not exist in the release build. Debug build uses
  the same applicationId and the same signing key as release, so it installs over
  release without losing the pairing.
- Commands, sent as `adb shell am broadcast -n com.mirroring.android/.debug.TestControlReceiver --es cmd <name> ...`
  Set the result code to 1 if accepted, 0 if the feature is not built or the value is invalid.
  - `set_mode --es mode auto|wifi|usb`  (usb returns 0 until the USB media path exists)
  - `set_media --es media tcp|udp|auto`  (media sub-transport inside Wi-Fi; debug only, returns 1 for tcp/udp/auto)
  - `set_quality --es res 480|720|1080|native --ei fps 15|30|60`
  - `query` logs one line, tag `MirroringTest`, level I:
    `TESTSTATE mode=<auto|wifi|usb> media=<tcp|udp|auto> status=<connected|paired_offline|mac_not_running|usb_not_detected|usb_debugging_off|wifi_not_connected> share_enabled=<true|false> sharing=<true|false|reconnecting>`
- Add tools/build-debug.sh that builds the debug APK to dist/Mirroring-debug.apk.
  Do not change build.sh.
- No command may bypass pairing, TLS, or the screen-capture consent.
