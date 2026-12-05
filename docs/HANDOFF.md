# Handover: Smart Desk mobile app

Status as of **2026-12-01**. The Flutter Android app that controls the ESP32 desk bridge, plus a Node.js mock of the desk for development.

## Read this first

1. **Android only (for now).** The user dropped web and has no plans for iOS or desktop. Don't spend effort on web/iOS compatibility. The template `web/` folder is still there; don't delete it unless asked.
2. **`docs/README.md` is the API contract.** It is the firmware's API doc with the firmware addendum merged in (2026-12-01: `minHeight`/`maxHeight`, limit refusals, new `goto` statuses, `POST /api/limits`, measured mock values). The firmware session's original addendum is `API_CHANGES.md` in the firmware sketch folder (was `Documents/Arduino/table_wireless/`; after the repo merge it should be under `firmware/`). If the firmware API changes, update `docs/README.md`, the mock and the app together.
3. **This Flutter (3.50, Dart 3.14) uses the separate `material_ui` package.** Import `package:material_ui/material_ui.dart`, **not** `package:flutter/material.dart`. Its API is the usual Material one.
4. **The app has barely been tested on the real desk.** Everything was verified against the mock on the Android emulator (API 37). The one real-desk check was read-only: the release APK on the emulator found the desk on the home network and showed its state. The desk was never moved from the app. A full run on a real phone is the most important open item (see "Not done / not verified").
5. **Use the adb-reverse path to the mock**, not `10.0.2.2`. The emulator's `10.0.2.2` NAT adds ~500 ms to every response, which makes hold-to-move stutter. The mock sets up `adb reverse tcp:8080 tcp:8080` itself when it starts, and debug builds try `127.0.0.1:8080` first.
6. Client rules from README §3 matter on the real ESP32 and are enforced in `HttpDeskApi`: one request at a time, 3 s timeout, `X-Desk: 1` on every POST, **never retry `/api/press`**, no polling while idle.

## What the app does

- Shows the desk height live. It reads `GET /api/state` on open, on resume and while following a movement.
- **Go to height:** favourites (Sit/Stand…, stored in the app) and a slider with ± buttons. The slider range comes from the desk's learned limits (`minHeight`/`maxHeight`, fallback 50–130); from 100 cm up it offers only whole cm.
- **Hold-to-move** Up/Down (README §6.5). It sends `press up/down ms=450` every 300 ms while held, and `cancel` on release, pause or pointer-cancel.
- **Desk memory presets 1–4** (README §6.4). The app wakes the display if needed, then remembers the height the preset drove to ("learned presets").
- **Stop** button (floating) while the desk moves.
- **Banners for every error state** of README §6.7 (Hot, offline, bridge off, box disconnected, height unknown, no time). Move controls are disabled.
- **Schedule screen:** master switch, entries (time, weekdays, preset) with an add/edit sheet and a per-entry toggle. Every change POSTs the full schedule (`enabled` + `entries`), then GETs it again.
- **Settings:**
  - Desk address with Find (discovery) and Connect, plus "Use mock server" in debug builds.
  - Favourites editor (add, edit, delete, reorder).
  - Desk height limits card: shows top/bottom, Reset (`reset=1`) and Edit (`POST /api/limits`).
  - Diagnostics.

## Architecture

```
lib/
  main.dart                  app root + theme; creates AppSettings + DeskController
  api/
    desk_api.dart            abstract DeskApi + sealed DeskException
                             (DeskOffline / DeskForbidden / DeskBadRequest / DeskConflict / DeskProtocolError)
    models.dart              DeskState, DeskSchedule, ScheduleEntry, DeskKey, Weekdays, HeightRange,
                             roundTargetHeight/formatHeight, describeGotoResult (prefix-based goto texts)
    http_desk_api.dart       HttpDeskApi: serial request queue, timeout, retry policy, X-Desk header,
                             HTTP status → exception mapping (405 is plain text, not JSON)
    discovery.dart           saved address → desk.local → built-in last known IP (knownDeskIp)
                             → (debug only) 127.0.0.1:8080 / 10.0.2.2:8080
                             → mDNS _http._tcp "desk" (multicast_dns + Android multicast lock)
  state/
    settings.dart            AppSettings (SharedPreferences): address, favourites, learned preset heights
    desk_controller.dart     DeskController (ChangeNotifier): connection state, follow loop (§6.3),
                             hold-to-move (§6.5), presets (§6.4), goTo with range check, setLimits,
                             lifecycle, 30 s recheck only while a blocking state is shown,
                             transient messages stream (snackbars)
  ui/
    home_screen.dart         height card + gauge, hold buttons, favourites, go-to slider, presets, next schedule
    schedule_screen.dart     schedule list + entry editor bottom sheet
    settings_screen.dart     address/discovery, favourites, limits card, diagnostics
    limits_card.dart         desk limits display + reset/edit dialog
    favourite_dialog.dart    add/edit/delete favourite (validated against the desk range)
    widgets.dart             status banner, HeightGauge, HoldButton, SectionTitle, describeNext
android/app/src/main/java/com/olahistvan/smart_desk/MainActivity.java
                             MethodChannel "smart_desk/multicast" (acquire/release WifiManager.MulticastLock)
mock_server/                 Node.js mock of the ESP32 (no npm dependencies)
test/widget_test.dart        unit tests (fixtures, parsing, ranges, HttpDeskApi with MockClient)
docs/README.md               API contract · docs/PLAN.md original plan + milestones · docs/HANDOFF.md this file
```

The UI talks only to `DeskController`, and the controller talks only to `DeskApi`. `HttpDeskApi` is the only implementation right now. The design (README §7.1) also wants an in-process `MockDeskApi`; that isn't written yet.

Where data lives:
- **Phone** (SharedPreferences, lost on uninstall or clear data): desk address, favourites, learned preset heights.
- **Desk:** schedule, limits, memory presets.

### Mock server (`mock_server/`)

- `sim.js`: the desk simulation, ticking every 100 ms. Values are measured on the real desk:
  - Physical range 70–115 cm, start at 70.
  - 2.4 cm/s, full speed after 0.4 s, 0.44 s run-on, 0.2–0.3 cm minimum move.
  - Presets p1 70 / p2 110 / p3 90 / p4 100.
  - Display sleep and wake rule; overheat after 120 motor-seconds in 20 min.
  - Go-to with a 2–4.5 s correction phase.
  - Limits: 409 beyond a known limit; drives into the end stop and learns it when unknown.
  - Executes the schedule.
- `server.js`: HTTP layer with exact status codes and JSON. Listens dual-stack on `::` port 8080. On start it runs `adb reverse`.
- `debug.html`, served at `http://localhost:8080/debug`: live state plus fault injection:
  - latency, drop rate, offline
  - bridge off, box disconnected, height unknown, no time
  - keypad override, give up, limits unknown
  - time warp ×10, Overheat now, Reboot
- The same faults can be scripted via `POST /debug/faults` (form fields) and `POST /debug/action action=overheat|reboot`.
- "Reboot" also clears a simulated overheat (an escape hatch; the real box would stay hot).

## Build, run, test

Prerequisites: Flutter 3.50 / Dart 3.14, Android SDK (adb at `%LOCALAPPDATA%\Android\Sdk\platform-tools\adb.exe`, not on PATH), Node 22.

```bash
# 1. mock desk (terminal 1). Debug panel: http://localhost:8080/debug
node mock_server/server.js
#    expect: "adb reverse set: the device reaches the mock at http://127.0.0.1:8080"
#    (start the emulator first; otherwise run: adb reverse tcp:8080 tcp:8080)

# 2. app (terminal 2)
flutter run -d emulator-5554           # debug build finds the mock automatically

# 3. checks
flutter analyze                        # clean
flutter test                           # 16 unit tests, all pass
node mock_server/smoke_test.js         # API contract of the mock (server must be running); all pass
```

Real desk: `http://desk.local` (mDNS) or its IP (assigned by DHCP; the last known one is built in as a fallback, `knownDeskIp` in `lib/api/discovery.dart`). Resolving `desk.local` took ~2.8 s on the dev PC, so the discovery probe waits 3 s. The phone must be on the same WiFi. Enter the address in Settings, or use Find.

Installable APK (sideload): `flutter build apk --release` (debug-key signed) → `build/app/outputs/flutter-apk/app-release.apk`. The user's copy lives outside the repo, on their Desktop (`smart_desk.apk`). Never commit APKs (`build/` is ignored).

Launcher icon: `node tool/gen_icon.js` regenerates the Android adaptive icon (vector + monochrome) and the legacy PNGs from the shapes in the script. Edit the script, not the generated files.

Gotchas:
- `smoke_test.js` sets latency to 0 and leaves the mock rebooted, with a changed schedule. Restart the mock for a clean state.
- When you restart the mock, the old node process may still hold port 8080 for a moment (`EADDRINUSE`). Wait and retry.
- No hot reload when `flutter run` is in the background. Restart it after code changes.
- UI automation with `adb shell input` is flaky. Text sometimes lands in the wrong field, and taps hit the dialog barrier once the keyboard shifts the layout. What works:
  - `input motionevent DOWN/UP` for hold buttons.
  - Autofocus plus `keyevent ENTER` (Next/Done) for dialogs.
  - `exec-out screencap -p` for screenshots.
- `pm clear com.olahistvan.smart_desk` resets the app (address, favourites, learned presets).

## Status

### Done and verified on the emulator against the mock
- Discovery (falls back to the mock in debug builds), offline/Retry, pull-to-refresh.
- Go-to via favourite and slider. The follow loop shows "Moving to …" then "Reached …". Stop.
- Hold-to-move: ~11 presses in 3 s, smooth with adb reverse; cancel on release.
- Preset from a dark display: wake press plus a second press. The learned height is recorded only if the desk actually moved.
- Hot banner and disabled controls. The banner clears via the 30 s recheck or on return from a sub-screen.
- Limits:
  - The slider and gauge use 70–115.
  - With limits unknown, a go-to to 130 ends with "stopped at top limit 115.0" and the app picks up the learned limit.
  - Reset and Edit in Settings work (`114.6` → sent as `115.0`).
- Schedule screen loads and displays entries; the master switch saves.

### Not done / not verified
- **Real desk:** only a read-only check so far. The app's client parsed the real `/api/state` and `/api/schedule`, and the release APK on the emulator found the desk by itself. Nothing has moved the desk from the app yet. Not tested: a real phone, desk.local resolution and mDNS discovery on Android (the emulator can't do multicast), and real request latency for hold-to-move. The user has the APK to install on their phone.
- **Schedule editor:** add/edit/delete were not exercised by UI automation. The code paths are simple, but give them a manual pass.
- **In-app `MockDeskApi` / demo mode** (README §7.1) isn't written. There are also no controller tests (follow loop, hold, preset learning) and no widget tests. The current tests cover models and `HttpDeskApi` only.
- **Error states:** offline, bridge off, box disconnected, height unknown and no time are implemented but were only exercised via the code paths and the mock panel, not screenshot-verified one by one.
- **Release build:** signed with the debug key (`android/app/build.gradle.kts`, Flutter template TODO). The app ID is `com.olahistvan.smart_desk`; the label is "Smart Desk".

### Known issues / limitations
- Learned preset heights and favourites live only on the phone. A second phone learns them again. Presets can only be learned by using them from the app; the API can't read them.
- The schedule can only trigger presets (`p1`–`p4`), not exact heights (README §6.6). Firmware option discussed: `key = h:110`.
- While Hot, the app can't show the remaining cooldown; the API doesn't report it.
- `HeightRange.snap` still floors a non-integer limit above 100. Since the firmware now guarantees whole cm there, that branch is dead but harmless.
- `FavouriteDialogResult.deleted` is a sentinel `Favourite` used for "deleted". It works, but it's a bit hacky.
- The debug-only discovery candidates (`127.0.0.1:8080`, `10.0.2.2:8080`) exist only in debug builds; release builds never probe them.

## Open decisions (ask the user)
- Should favourites (and learned presets) move onto the ESP32, so they're shared between phones and survive a reinstall? That needs a firmware endpoint, e.g. `/api/favourites`.
- Should the in-app demo mode (no server needed) be built now or later?
- Wanted next: a home-screen widget or quick-settings tile for Sit/Stand? Sit/stand statistics?
- Release signing / distribution (sideload APK vs Play Store).

## Next steps (suggested order)
1. Test on the real desk with a real phone. Checklist:
   - Discovery (desk.local, then mDNS, then manual IP).
   - Go-to: small and large moves, correction timing 3–5 s.
   - Hold-to-move smoothness on real WiFi latency.
   - Presets from a dark display; Stop; keypad override message.
   - Hot banner (only if it happens naturally; don't overheat the motor on purpose).
   - Schedule add/edit/delete round trip; limits card.
2. Write `MockDeskApi` (a Dart port of `mock_server/sim.js`) plus controller tests for the follow loop, hold-to-move and preset learning.
3. A manual pass over the schedule editor and every error banner, using the mock's fault switches.
4. Release signing config.

## Coordination
- This folder is the git repo for all three parts (local only, branch `main`, no remote). The app is at the root, with `firmware/` (ESP32) and `enclosure/` (Fusion) next to it; the root `PROJECT.md` indexes them. Commit app changes as normal commits. Don't edit `firmware/` or `enclosure/` without coordinating with their owners.
- API questions or changes go through the firmware session/owner. Keep `docs/README.md`, `mock_server/` and `lib/api/` in sync with it.
