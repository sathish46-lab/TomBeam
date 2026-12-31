# Mirroring — design

Status: Phase 0 design. Written before any UI code. `AGENTS.md` wins on conflict.

## Principles

- Dark first, light supported. Both apps use the same semantic token names and the same dark values.
- Calm, plain language. Every state tells the person what is happening and what to do next.
- View only. Nothing on screen suggests remote control, audio, clipboard or file transfer.
- One direction at a time. The UI never implies two sessions are active together.
- No fake data. Runtime starts in honest Empty states until Phase 1+ connects real discovery, pairing and video. The other states are implemented and shown in previews; they are not simulated in the running app.

## Color tokens

Semantic names are shared by Android (`Tokens.kt`) and macOS (`Tokens.swift`).

| Token | Dark | Light |
|---|---|---|
| `background` | `#0B0D12` | `#F4F6FA` |
| `surface` | `#151922` | `#FFFFFF` |
| `surfaceRaised` | `#1C2230` | `#E9EEF7` |
| `outline` | `#252B38` | `#DCE2ED` |
| `text` | `#E8EBF2` | `#10141C` |
| `textSecondary` | `#9AA3B2` | `#566070` |
| `accent` | `#5B8CFF` | `#5B8CFF` |
| `accentText` | `#5B8CFF` | `#2F55C7` |
| `onAccent` | `#0B0D12` | `#0B0D12` |
| `success` | `#35C48B` | `#35C48B` |
| `successText` | `#35C48B` | `#0B7A55` |
| `error` | `#FF5D6C` | `#FF5D6C` |
| `errorText` | `#FF5D6C` | `#C92A3E` |
| `onError` | `#0B0D12` | `#0B0D12` |

Rules:

- The dark values are the exact brand tokens from `AGENTS.md`. Light mode keeps the brand `accent`, `success` and `error` for fills, icons and badges, and switches small text to the darker `*Text` variants so text meets 4.5:1 on light surfaces.
- Primary buttons use `accent` fill with `onAccent` text in both modes. Error fills use `onError`.
- Status is never color alone: every badge and callout has an icon and text.
- Dark is the default when the system is dark; light follows the system when it is light. Settings offers System / Dark / Light and persists the choice locally.

## Typography

System fonts only: Roboto on Android, SF Pro on macOS. Sizes are sp on Android and pt on macOS.

| Style | Size / line height | Weight | Use |
|---|---|---|---|
| Display | 28 / 34 | Semibold | Screen hero titles |
| Title | 22 / 28 | Semibold | Screen titles, empty-state titles |
| Headline | 17 / 22 | Semibold | Card titles, section headers |
| Body | 15 / 20 | Regular | Explanations, messages |
| Label | 15 / 20 | Medium | Buttons, tabs, badges |
| Caption | 12 / 16 | Regular | Hints, timestamps, debug overlay labels |

## Spacing and shape

- 8 pt grid: 8, 16, 24, 32, 40, 48. Screen margins: 16 on Android, 24 on macOS content. Card padding: 16.
- Corner radius: 12 everywhere (cards, buttons, fields, video surface). Pills for status badges use 12 as well.
- Minimum touch/click target: 48 dp Android, 44 pt macOS. Primary buttons are at least 52 dp / 44 pt tall. On Android a screen has at most one primary button, and it is full content width.
- Elevation is expressed with `surface` on `background`, a 1 pt `outline` border where needed, and no heavy shadows.

## Components

- **Primary button**: accent fill, `onAccent` label, radius 12, Label type. One per Android screen.
- **Secondary button**: transparent fill, `outline` border, `text` label, radius 12.
- **Text action**: `accentText`, Label type, used for low-emphasis navigation.
- **Device card**: `surface`, radius 12, 16 padding. Leading device icon in a `surfaceRaised` circle, device name in Headline, status badge with icon + label, optional action.
- **Status badge**: tinted `success`/`error`/`surfaceRaised` background at 16% opacity, icon + Label text in `successText`/`errorText`/`textSecondary`.
- **State message**: centered vertical stack: icon in a `surfaceRaised` circle, Title, Body explanation in `textSecondary`, optional primary and secondary actions. Used for Empty, Loading, Error states.
- **Loading**: circular progress indicator in `accent` plus "Loading" text; never a bare spinner.
- **Callout**: `surface`, radius 12, 1 pt `error` border when it needs attention, icon + Body text. Used for permission problems.
- **Debug overlay**: `#0B0D12` at 72% opacity, radius 12, Caption labels, values in `text`; shows FPS, bitrate (Mbps) and RTT (ms). Only real session values are ever displayed.
- **Video surface**: `#0B0D12`/black container that preserves the source aspect ratio. In Phase 0 previews it is an empty dark surface with the overlay and a device label; no synthetic image is drawn.

## Information architecture

### Android

Top-level destinations: Home and Settings, reached from a Material 3 bottom navigation bar. Home keeps a Mirroring status action in the top bar. Pair and Mirroring are full screens pushed with a back arrow; the bottom bar is hidden on them. Navigation is real in Phase 0; actions that need Phase 1+ networking are visually present but inert until their phase.

### macOS

A single main window with a sidebar (`NavigationSplitView`) and a detail area. It opens centered at 760×520 content, resizes down to 720×480 content, and restores its size on relaunch.

- Sidebar: **Devices**, **Pair**, **Mirroring**, **Settings**. Selection drives the detail view.
- Devices is the default destination and shows device cards.
- The Mirroring destination shows session status and permission state.
- Phone video from Android → Mac opens in its own single window titled "Mirroring". The window keeps the phone's aspect ratio and can be reopened from the mirroring status or a device card. It is a separate `Window` scene so it can stay visible next to the main window.
- Settings has the same appearance control as Android and an About section.

**Dock and menu bar.** Mirroring appears in the Dock with an active dot while running, and keeps a menu bar icon active too. Closing any window leaves the app running; clicking the Dock icon reopens the main window when no windows are visible. Menu: status rows (paired/connected/connecting/receiving/lost, transports, real FPS/bitrate/RTT while receiving, optional clipboard line), Open Mirroring, Pair New Device, Show Mirroring Window, Stop Mirroring (enabled only while connecting/receiving), and Quit Mirroring. Only Quit terminates the app cleanly.

## Screens and states

Every screen implements Empty, Loading, Error and Connected as stateless views driven by a UI state. Previews show all four. Running apps start in Empty. Plain-language copy is shown below as final English copy.

### Home (Android)

- **Empty** — title "No Macs paired yet". Body: "Pair your Mac to mirror screens over your Wi‑Fi. Both devices need to be on the same Wi‑Fi network." Primary: "Pair a Mac" → opens Pair.
- **Loading** — "Looking for your Mac…" Body: "Checking your Wi‑Fi network for a paired Mac." No action.
- **Error** — "Couldn't look for your Mac". Body: "Check that Wi‑Fi is on and both devices are on the same network, then try again." Primary: "Try again".
- **Connected** — list of paired Mac device cards: Mac name, status badge (Online / Connected / Offline) and "Start sharing" action. Header "Devices" with a short "Paired Macs on this Wi‑Fi network." subtitle.

### Home / Devices (macOS detail)

- **Empty** — title "No devices yet". Body: "Pair your Android phone to start mirroring. Both devices need to be on the same Wi‑Fi network." Primary: "Pair a device" → selects Pair.
- **Loading** — "Looking for devices…" Body: "Checking your local network for paired phones." No action.
- **Error** — "Couldn't look for devices". Body: "Local network access may be off. Allow Mirroring in System Settings › Privacy & Security › Local Network, then try again." Primary: "Try again".
- **Connected** — grid of device cards: phone name, platform line "Android phone", status badge, and "Open mirroring window" action when connected. Header "Devices" with subtitle "Paired phones on this network."

### Pair (shared screen, role-specific content)

Pairing has two equivalent paths. The Mac is the host that shows the QR code and the 9-digit check code; the Android phone can either scan the QR or type the check code on an on-screen number pad. Manual check-code entry skips certificate pinning (the matching code verifies the pair).

**macOS host**

- **Empty** — title "Pair a phone". Body: "Show a QR code on this Mac, then scan it with the Mirroring app on your Android phone. The code works once and expires after 60 seconds." Primary: "Generate pairing code" (wired in Phase 1). Note under the action: "The code contains this Mac's certificate fingerprint and a one-time token."
- **Loading** — "Creating a secure pairing code…" Body: "Preparing this Mac's certificate and a one-time token."
- **Error** — "Couldn't create a pairing code". Body: "Pairing isn't available right now. Try again." Primary: "Try again". A separate lockout state uses title "Too many failed attempts", body "Pairing is paused. Generate a new code to try again.", primary "Generate a new code" (Phase 1).
- **Connected** — success icon, title "Phone paired", body "You can now mirror with this phone over your local network." Primary: "Done" → Devices.
- **Active** — QR code, "Expires in N s" countdown, and a 9-digit "Check code" grouped 3-3-3 (e.g. 547-816-008) derived from the QR contents, shown under the QR. Caption: "Scan the QR code with Mirroring on your Android phone. Your phone shows the same check code." Primary: "New code"; secondary: "Cancel". The certificate fingerprint is shown only inside a collapsed "Details" disclosure, in short grouped form (hex grouped 4-4-…). The raw pairing token is never displayed or logged. It renders only from real pairing data.

**Android scanner**

- **Empty** — title "Pair your Mac". Body: "On your Mac, open Mirroring › Pair. Then scan the QR code, or type the check code shown there." Viewfinder area: a `surface` card with a `surfaceRaised` scan frame and the caption "The QR code is single-use and expires after 60 seconds." Primary: "Scan QR code" (opens camera in Phase 1); secondary: "Enter code manually". No fake camera feed or fake QR.
- **Manual check-code entry** — title "Enter check code". Body: "Type the 9-digit check code shown under the QR code on your Mac." A 9-slot display grouped 3-3-3 shows the digits as they are entered, with the example "(e.g: 189-332-574)" underneath. On-screen number pad (1–9, 0, backspace) fills the slots; the "Pair" button enables only when all 9 digits are present. Secondary: "Scan QR code" returns to the camera. No text field or fake data.
- **Loading** — "Checking camera access…" Body: "Mirroring needs the camera only to scan the pairing QR code."
- **Error** — semantic variants:
  - Camera denied: "Camera access is off". Body: "Allow camera access for Mirroring in system settings, then try again." Primary: "Open settings" (Phase 1).
  - Code expired: "That code expired". Body: "Ask your Mac to show a new QR code, then scan it." Primary: "Scan again".
  - Code not valid: "That code didn't work". Body: "Make sure you are scanning the QR code shown in Mirroring on your Mac, then try again." Primary: "Try again".
  - Too many attempts / locked: "Pairing is locked". Body: "Ask your Mac to show a new QR code, then scan it." Primary: "Scan again".
  - Generic failure: "Couldn't pair with that Mac". Body: "Make sure both devices are on the same Wi‑Fi network and try again." Primary: "Try again".
- **Connected** — success icon, title "Paired with `<Mac name>`", body "This Mac is now listed on your Home screen.", and the 9-digit "Check code" grouped 3-3-3 so the user can confirm it matches the Mac. Primary: "Done" → Home.

### Mirroring (direction-specific)

The Mirroring screen means different things per direction, so it is designed separately.

**Android → Mac (Phase 2): phone shows sharing status, Mac shows video**

- **Android Mirroring (sharing mode)**:
  - Empty (no paired Mac selected) — title "Not sharing". Body: "Choose a paired Mac on Home, then start sharing your screen." Primary: "Go to Home".
  - Ready (a paired Mac is selected, not sharing yet) — status card with neutral badge "Not sharing", title "Share your screen with `<Mac name>`", body "Tap Start sharing, then approve the system screen-capture prompt to show your screen on this Mac." Privacy note: "Screen and audio from supported apps are shared. Touch, clipboard and files stay on your phone." Primary: "Start sharing". Tapping "Start sharing" on the Home device card opens this screen and immediately requests MediaProjection consent.
  - Loading — "Starting screen sharing…" Body: "Approve the system screen-capture prompt to continue." (MediaProjection consent is requested every session.)
  - Error — "Couldn't share your screen". Body: "Screen sharing didn't start. Check that this Mac is online and try again." Primary: "Try again". A denied-consent variant uses "Screen sharing wasn't allowed" with body "Your screen is still private. Start again if you want to share."
  - Connected — status card with success badge "Sharing", title "Sharing your screen with `<Mac name>`", body "Your screen is visible on this Mac. A notification with Stop stays visible while you share." Privacy note: "Screen and audio from supported apps are shared. Touch, clipboard and files stay on your phone." Primary: "Stop sharing". No video is shown on the phone in this direction. The persistent notification has a Stop action.
- **macOS viewing (Android → Mac): Mac shows the video**
  - Main-window Mirroring destination: Connected shows "Receiving from `<phone name>`" with "The phone's screen opens in its own window." and primary "Show mirroring window".
  - Separate video window: Empty "No phone is mirroring"; Loading "Connecting to `<phone name>`…"; Error "Couldn't start mirroring" + plain cause + "Try again"; Connected shows the video surface preserving the phone's aspect ratio, a small device label and the debug overlay (FPS, bitrate, RTT). The window locks its aspect ratio to the real video dimensions once known.

**Mac → Android (Phase 3): Mac shows sharing status and Screen Recording permission, phone shows video**

- **macOS Mirroring (sharing mode)**:
  - Empty — title "Not sharing". Body: "Choose a paired phone to share this Mac's screen. You'll see the Screen Recording permission state here." Primary: "Open video window" (opens the separate window).
  - Loading — "Starting screen sharing…" Body: "Checking Screen Recording permission and connecting to your phone."
  - Error — "Couldn't share this Mac's screen". Body: "Screen sharing didn't start. Check that your phone is online and try again." Primary: "Try again".
  - Connected — status card with success badge "Sharing", title "Sharing this Mac's screen", body "Your screen is visible on `<phone name>`." and a permission row "Screen Recording: Allowed" with a success icon. Primary: "Stop sharing".
  - Permission denied (shown instead of Connected when Screen Recording is off) — callout with error icon, title "Screen Recording access is off", body "macOS needs Screen Recording permission to share this Mac's screen. Open System Settings › Privacy & Security › Screen Recording, turn on Mirroring, then come back." Primary: "Open System Settings" (deep-links to the Screen Recording pane).
- **Android viewing (Mac → Android): phone shows the video**:
  - Mirroring Empty "Not mirroring"; Loading "Connecting to `<Mac name>`…"; Error "Couldn't start mirroring" + cause + "Try again"; Connected shows full-width video surface preserving the Mac's aspect ratio, a device label, the debug overlay (FPS, bitrate, RTT) and primary "Stop". Debug values come only from a live session.

### Settings

- **Appearance** — System / Dark / Light segmented control. Works and persists in Phase 0. macOS uses `@AppStorage`; Android uses SharedPreferences.
- **About** — app name "Mirroring", version/build read from the app bundle/package info, and one line: "LAN only. No accounts, no cloud, no internet relay." The only internet request is a check for updates at GitHub Releases, with the frequency chosen in Settings (At launch, Once a day, Once a week, Once a month, Silent, or Never; default Once a day). Silent checks quietly once a day and only shows the result in Settings. Never turns off automatic checks while manual "Check for updates" still works. It fails silently when offline. "Download" opens the GitHub release page in the browser; there is no self-install.
- Phase 0 has no other settings, no placeholder toggles. Later phases add permission shortcuts and a debug overlay toggle if needed.
- Settings does not have an Empty/Loading/Error/Connected state because it has no network data; it is fully available in every state.

## Direction summary (for reviewers)

| Direction | Phone screen | Mac screen |
|---|---|---|
| Android → Mac | Share status, privacy note, Stop, persistent notification with Stop | Video in its own window at phone aspect ratio, with debug overlay |
| Mac → Android | Video with debug overlay, Stop | Share status + Screen Recording permission state, Stop |

## Accessibility

- All tappable/clickable controls meet the minimum target size and have descriptive labels.
- Icons that carry meaning (status icons, back, settings) have accessible names; decorative icons are hidden from accessibility.
- Error and success are conveyed with icon + text, not color alone.
- Body and label text meet contrast on `background` and `surface` in both modes; the dark/light token table above is the source for checks.
- Loading states are announced as busy; visible focus rings use the accent color.

## App icon

One motif across both apps: a dark rounded-square tile, an accent-blue monitor outline with a stand, and a text-colored phone overlapping the lower right with an accent screen. Android uses an adaptive vector icon (108 dp canvas, safe-zone-safe content). macOS uses an `AppIcon.appiconset` with the full 16–1024 px set generated from the same geometry. The generated PNGs are committed; the generator lives in `tools/generate_app_icons.swift`.

## Phase 0 scope and untested items

- Phase 0 ships the design system, navigation shell, all four states per screen in previews, appearance persistence and icons.
- Not implemented yet: discovery, QR pairing, TLS, WebRTC sessions, MediaProjection, ScreenCaptureKit, foreground service, notification, debug overlay values. Actions for those are inert in Phase 0 and are not claimed to work.
