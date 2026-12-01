# Smart Desk app: implementation plan

Target platform: **Android only** (for now).

Source of truth for the API: [README.md](README.md). This file describes how the app and the mock are built.

## 1. Mock backend (`mock_server/`, Node.js, no dependencies)

- `node mock_server/server.js` → listens on port 8080 on all interfaces, IPv4 + IPv6 (env `PORT`).
- Serves the exact JSON of README §5 (`/api/state`, `/api/goto`, `/api/press`, `/api/cancel`, `/api/schedule`), including the `X-Desk: 1` guard (403), 400/404/409 JSON errors, a non-JSON 405 and `Connection: close`.
- Simulates the desk as in README §7.2/7.3. It ticks every 100 ms and models acceleration, run-on, minimum move, display sleep/wake, presets, the overheat window, go-to with corrections, and end stops. It also executes the schedule.
- Fault injection (README §7.4) through `http://localhost:8080/debug` (HTML panel) and `GET/POST /debug/faults` (JSON, used by the panel and by scripts).
- Android emulator: on startup the server runs `adb reverse tcp:8080 tcp:8080`, so the app reaches it at `http://127.0.0.1:8080` (~5 ms). Fallback `http://10.0.2.2:8080` works too, but the emulator NAT adds ~500 ms per request, which makes hold-to-move stutter.
- Debug builds discover the mock on their own (Settings → "Use mock server" forces it).
- `node mock_server/smoke_test.js` checks the API contract against a running server. It sets latency to 0. **Note:** it leaves the desk overheated + rebooted.

## 2. Flutter app (`lib/`)

```
lib/
  main.dart                 app root, theme, wiring
  api/
    desk_api.dart           abstract DeskApi + DeskException types (Offline, Forbidden, BadRequest, Conflict)
    models.dart             DeskState, Schedule, ScheduleEntry, weekday bitmask helpers, height rules
    http_desk_api.dart      HTTP impl: serial request queue, 3 s timeout, retry policy, X-Desk header
    discovery.dart          desk.local → mDNS _http._tcp "desk" → manual address
  state/
    settings.dart           shared_preferences: base URL, favourites, learned preset heights
    desk_controller.dart    ChangeNotifier: state, follow loop (§6.3), hold-to-move (§6.5), goto/preset/cancel, lifecycle
  ui/
    home_screen.dart        big height, status/error banner, favourites, goto slider, presets, hold up/down, Stop
    schedule_screen.dart    master switch, entry list, edit dialog (time, weekday chips, preset), save full list
    settings_screen.dart    address + discovery, favourites editor, diagnostics
```

Key rules from README §3 enforced in `HttpDeskApi`:
- One request at a time (internal queue).
- 3 s timeout.
- GET, goto, cancel and schedule retry up to 3×. Press is never retried.

## 3. Milestones

1. ✔ Mock server + debug panel + smoke test.
2. ✔ API layer + models + unit tests on the README §7.5 fixtures (`flutter test`).
3. ✔ Controller (follow loop, hold-to-move, presets with wake/repeat + learned heights) + home screen. Verified on the emulator.
4. ✔ Schedule screen (auto-saves the full state on every change).
5. ✔ Settings: address, discovery (desk.local → mDNS → manual), favourites editor, diagnostics. Error banners for §6.7. Slow 30 s recheck only while blocked.
6. Next:
   - In-app Dart `MockDeskApi` (demo mode without a server) + controller tests.
   - Home-screen widget / quick tile.
   - Sit/stand stats.

## 4. Running

```
node mock_server/server.js          # terminal 1 (debug panel: http://localhost:8080/debug)
flutter run -d emulator-5554        # terminal 2
```
