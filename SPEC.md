# Mirroring: design, function and test spec
AGENTS.md still applies. Where design details differ, this file wins.

## Part A: fix first (seen in a real Mac screenshot)
1. Window cannot be made small and runs under the Dock. Find the cause (likely a fixed or large minHeight, or `.windowResizability(.contentSize)`). Required: default 900x600, minimum 720x480, freely resizable, content scrolls, size is restored on relaunch.
2. Devices page is blank below the subtitle. It must show the empty state with a "Pair a device" button.
3. "Mirroring" appears as window title, sidebar header and menu item. Remove the sidebar header; the window title is the current page name, shown once.
4. It looks flat and unfinished. Apply Part B.

## Part B: design
- Mac: native `NavigationSplitView` with `List(selection:)` in sidebar style. No custom selection pills. Sidebar 200 pt (180–240), collapsible. System materials; brand colors for content and primary buttons.
- Page layout: 24 pt padding, content max width 640, centered.
- Empty state: 48 pt icon, title, one sentence, one primary button, centered in the free space.
- Device card: icon, name, status (icon + text), one action.
- Pair: centered card, 240 pt QR, countdown, "New code" button.
- Mirroring window: video only, aspect locked, controls appear on hover (stop, fit, stats).
- Settings: grouped `Form`: Appearance, Permissions, Paired devices, About. Also opens with Cmd+,.
- Android: Material 3, same colors, bottom navigation (Home, Settings), Pair and Mirroring as full screens, one primary button, edge-to-edge with safe insets.

## Part C: functions and how to test each
| # | Function | Phase | Pass when |
|---|---|---|---|
| 1 | Resize, navigate, theme | now | No clipping at 720x480; theme survives relaunch |
| 2 | Empty, loading, error, connected states | now | A preview exists for each and was opened |
| 3 | Discovery | 1 | Phone lists the Mac within 10 s; shows help if not |
| 4 | QR pairing | 1 | Works once; expired or reused code is rejected |
| 5 | Unpair | 1 | Removed device cannot reconnect |
| 6 | Android to Mac video | 2 | Runs 10 min; Stop works on both sides |
| 7 | Capture denied or ended | 2 | Clear message, no crash |
| 8 | Mac to Android video | 3 | Permission denied and allowed both handled |
| 9 | Rotation | 4 | Picture keeps correct shape |
| 10 | Wi-Fi drop | 4 | Reconnects or explains why |

For each function: unit tests for logic, UI tests where they can run, and a numbered manual test in `docs/testing/testing.md` with result PASS, FAIL or NOT RUN. Never mark PASS for something you did not run.
