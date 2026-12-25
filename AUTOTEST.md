# Autotest: test everything, then write one script that repeats it

Read AGENTS.md, MODES.md, TESTCONTRACT.md first. You have access to this Mac and to the
phone over adb. This is a TEST job. You may add files under tools/ and docs/ only.
You must NOT change app code, build.sh, or fix bugs you find. Report them.

## Rules (follow exactly)
1. Run one small step at a time. Read the full output before the next step.
2. Never write a long script before you have run each of its parts by hand once.
3. Quote real output in your report. Never write PASS unless you saw the evidence.
4. If a step fails, retry it at most 2 times, then record FAIL or NOT RUN and go on.
5. Never leave the phone in a changed state. Wi-Fi must be ON, adb reverse restored,
   screen timeout restored, Mac app running, when you finish, even after a crash
   (use a bash trap).
6. No sudo. Never print passwords, tokens or keys. Don't touch ~/.mirroring-signing.
7. Features marked NOT BUILT in matrix.sh stay NOT BUILT. Do not fake them.

## Step 0: environment check (stop and report if one fails)
- `adb devices` shows the phone as `device`.
- Phone awake and unlocked: run `adb shell input keyevent KEYCODE_WAKEUP`,
  `adb shell svc power stayon usb`, `adb shell input swipe 500 1800 500 600`.
  If a PIN or pattern is needed, stop: ask the person to unlock.
- Mac screenshots: `screencapture -x /tmp/mac.png`. If it fails, Terminal needs
  Screen Recording permission. Continue without screenshots, mark them NOT RUN.
- Debug APK installed (`adb shell am broadcast -n com.mirroring.android/.debug.TestControlReceiver --es cmd set_mode --es mode wifi` says result=1).
- Mac app running and printing TESTSTATE lines (see TESTCONTRACT.md).
- The phone is already paired. If not, stop: pairing needs a person to scan the QR.

## Step 1: tap helper (already written and tested)
`python3 tools/uitap.py "<text>" [--contains] < ui.xml` prints "x y" of a button.
Use it like this:
    adb shell uiautomator dump /sdcard/ui.xml >/dev/null
    xy=$(adb exec-out cat /sdcard/ui.xml | python3 tools/uitap.py "Start sharing") && adb shell input tap $xy
Wrap that in a bash function `tap_text "<text>" [seconds]` that retries every 2 s.
Start sharing = tap "Start sharing", then in the system dialog try "Share screen",
then "Start now", then "Allow". Stop sharing = tap "Stop sharing".
Then replace every "ask a person" step in matrix.sh with these taps. Keep matrix.sh
working. If a tap cannot be automated, report NOT RUN for that test.

## Step 2: run every test and record evidence
Run, in this order, after `./build.sh` and `tools/build-debug.sh` and installing both:
1. `./matrix.sh release`
2. `./matrix.sh wifi 3`  (then 10 if 3 pass)
3. `./matrix.sh usb`, `both`, `quality`, `preflight`, `kill`
4. A 3 minute soak: `./matrix.sh soak 3`
5. Unit tests: Android testReleaseUnitTest, Mac xcodebuild test
6. Screenshots of Mac and phone at start, during sharing, and at the end,
   saved to docs/shots/ (adb exec-out screencap -p, screencapture -x).
For each test save the relevant log lines (Mac TESTSTATE lines, phone
`adb logcat -d | tail -60`, crash buffer, Mac crash reports newer than the start).

## Step 3: write tools/autotest.sh
One script that repeats all of Step 0 to Step 2 with no person involved:
- Options: `--quick` (about 5 minutes: release, wifi 3, quality, preflight),
  `--full` (everything, soak 10 minutes), `--group <name>`.
- It builds, installs, launches the Mac app, wakes the phone, runs the tests,
  and restores the phone state in a trap (Wi-Fi on, reverse restored, stayon off).
- It writes docs/autotest-report.md and exits non-zero if any test is FAIL.
- Test the script by running `tools/autotest.sh --quick` twice. Both runs must give
  the same results. If they differ, report the flaky test and why.
- `bash -n` and a dry read must pass. No hard-coded paths except $HOME and the repo.

## Step 4: report (docs/autotest-report.md, and the same text to me)
1. Environment: git hash, APK and Mac app build times, phone model, Android version,
   macOS version.
2. Table: test, result (PASS / FAIL / NOT BUILT / NOT RUN), evidence line.
3. Every FAIL with the exact log lines and your guess at the cause. No fixes.
4. List of what you could not automate and why.
5. Commit tools/ and docs/ only (no build output). Then stop.
