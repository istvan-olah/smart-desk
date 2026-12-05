# Desk bridge: ESP32 controller for a QMOBILI MOTION standing desk

An ESP32 sits between the desk's keypad and its control box (SHD03-3). It reads the height, can press any keypad button, can drive the desk to an exact height, and runs a weekly schedule (e.g. "stand up at 10:00 on weekdays"). The original keypad keeps working at all times.

> **Updated 2026-12-01** with the firmware API addendum (`minHeight`/`maxHeight`, limit refusals, new goto statuses, measured mock values). Original addendum: `Documents/Arduino/table_wireless/API_CHANGES.md` in the firmware project.

This document is the **contract for client apps** (mobile app, Home Assistant, scripts). The device's built-in web page (`http://desk.local/`) is only a minimal backup.

---

## 1. How the system works (what a client needs to know)

```
 keypad ──► ESP32 ──► control box ──► motor
   ▲          │  ▲          │
   └──────────┼──┴──────────┘  display packets (height) go to keypad AND ESP32
              │
            WiFi ── HTTP JSON API (port 80) ── your app
```

- **The schedule runs on the ESP32 itself.** Saved schedules fire even when no app is running, the phone is off, or WiFi is down (the clock comes from NTP, Romanian time with DST). The app only *edits* the schedule.
- **The physical keypad always wins.** Touching the keypad cancels any press or go-to move the ESP32 is doing.
- **Height is read from the desk's own display.** Below 100 cm it has 0.1 cm resolution ("72.8"). From 100 cm up the display only shows whole centimetres ("110"). The last known height is kept in flash, so it's still known when the desk display is dark or after a reboot.
- **The desk display sleeps** after ~10 s. The first button press after that only wakes it, and the desk doesn't move. Go-to-height handles this itself. For raw presses, see [5.3](#53-raw-button-presses).
- **Motor duty cycle:** the control box allows about **2 min of motor time per 20 min**. If that's exceeded, the box locks the motor and the desk display shows **`Hot`** for ~20 min. Nothing (keypad, app, schedule) can move the desk until it cools down. The API reports this (`error: "Hot"`).
- **Bypass relay:** when the ESP32 is off, rebooting, updating or crashed, a relay connects the keypad straight to the box. The desk is then just a normal desk, and the API is simply unreachable.

---

## 2. Connecting

| | |
|---|---|
| Hostname | `desk.local` (mDNS). Service `_http._tcp`, instance name `desk`, port 80 |
| IP address | assigned by the router (DHCP). It can change, so don't hard-code it; find it via mDNS or the router |
| Protocol | Plain HTTP/1.1 on the local network only. No TLS |
| Format | Responses: JSON. Requests: `application/x-www-form-urlencoded` body (or the same fields as a query string) |

**Discovery for the app:**
1. Try `http://desk.local/api/state`.
2. If that fails (Android often can't resolve `.local` names through the normal resolver), browse mDNS for `_http._tcp` and pick the instance `desk`, for example with the Flutter package `multicast_dns` or `nsd`.
3. Fall back to an IP address the user enters manually, and remember the last working address.

**Platform notes (Flutter):**
- **Android:** cleartext HTTP must be allowed for this host (`android:usesCleartextTraffic="true"` or a `network_security_config.xml` with a domain-config for the desk's address). It also needs the `INTERNET` permission, and for mDNS `CHANGE_WIFI_MULTICAST_STATE` plus a multicast lock.
- **iOS:** add `NSLocalNetworkUsageDescription` and `NSBonjourServices` = `_http._tcp`. ATS: allow local networking (`NSAllowsLocalNetworking`).

---

## 3. Rules every client must follow

1. **Every POST must carry the header `X-Desk: 1`.** Without it the device answers `403`. This stops random web pages in a browser on the LAN from moving the desk. (Native apps can set any header, so it's not a password, just a guard against browser-based cross-site requests.)
2. **Only one request at a time, small and short.** The ESP32 is tiny, and its WiFi link sometimes drops large packets. Never fire requests in parallel.
3. **Timeouts:** 3 s per request.
4. **Retries:**
   - `GET` requests: retry up to 3 times.
   - `POST /api/goto` and `POST /api/cancel`: safe to retry, because they're idempotent.
   - **`POST /api/press` must NOT be retried automatically.** A retried press could move the desk twice.
   - `POST /api/schedule`: safe to retry (it sends the complete state).
5. **Don't poll while idle.** Fetch the state when the screen opens or comes back to the foreground, then follow a movement as described in [scenario 6.3](#63-follow-a-movement-progress--polling). The device handles one request per second easily, but there's no reason to keep it busy.
6. The server closes the connection after every response (`Connection: close`). Don't rely on keep-alive.

---

## 4. Response conventions

- Success: HTTP `200`, JSON body (for actions: `{"ok":true}`).
- Error: JSON `{"ok":false,"error":"<human readable text>"}` with one of these status codes:

| Status | Meaning |
|---|---|
| `400` | Bad or missing parameter |
| `403` | Missing `X-Desk: 1` header (POST only) |
| `404` | Unknown path |
| `405` | Wrong method, e.g. `GET /api/press`. **Note:** this one comes from the HTTP library and is **not JSON** |
| `409` | Request is valid but can't be done right now (bridge off, desk shows "Hot", no data from the box, height unknown…). Show the `error` text to the user |

The `error` text is meant for humans and may change. Branch on the **status code**, not the text.

---

## 5. Endpoints

### 5.1 `GET /api/state`: everything a client shows

```json
{
  "height": 72.8,
  "display": "72.8",
  "displayOn": true,
  "moving": false,
  "keypadKey": "none",
  "error": "",
  "goto": "reached 72.8",
  "minHeight": 70.0,
  "maxHeight": 115.0,
  "bridge": true,
  "relay": true,
  "boxOk": true,
  "keypadOk": true,
  "scheduleEnabled": true,
  "time": "2026-12-01 18:56:28",
  "next": "Tue 10:00 -> p2",
  "uptime": 3605,
  "rssi": -41,
  "heap": 220652
}
```

| Field | Type | Meaning / how to use it |
|---|---|---|
| `height` | number \| **null** | **The height to show**, in cm (0.1 resolution below 100, whole cm from 100). Last known value, kept while the display is dark and across reboots. `null` only if the device has never seen a height (brand-new install: press any button once) |
| `display` | string | Exactly what the desk display shows right now: `"72.8"`, `"110"`, `""` (dark), or letters like `"Hot"` |
| `displayOn` | bool | Desk display is lit |
| `moving` | bool | Height changed within the last second |
| `keypadKey` | string | Button currently held on the **physical** keypad: `none`, `m`, `p1`…`p4`, `up`, `down` |
| `error` | string | `""` normally. Otherwise the error the desk display last showed, e.g. **`"Hot"`** (overheat lockout). It stays set while the display is dark and clears once a normal height is shown again (after a device reboot it's empty until the display lights up again). **If non-empty: the desk can't move. Show a warning and disable the move controls** |
| `goto` | string | Status of the latest go-to-height move (see [5.4](#54-post-apigoto-drive-to-an-exact-height)). `""` if none since boot |
| `minHeight` | number | null | Desk's **bottom limit** (end stop) in cm, currently 70.0. Learned when the desk is driven into the end stop, or set on the device. `null` = not known yet: fall back to 50–130 |
| `maxHeight` | number | null | Desk's **top limit** in cm, currently 115.0. Same rules. **Use both for the slider/input range and for validating favourites** |
| `bridge` | bool | ESP32 is allowed to control the desk. If `false`, the API is read-only (press/goto return 409) |
| `relay` | bool | Bypass relay energised (ESP32 in control). Diagnostic |
| `boxOk` | bool | Receiving data from the control box. `false` means a cable or hardware problem |
| `keypadOk` | bool | Receiving data from the keypad. Diagnostic |
| `scheduleEnabled` | bool | Schedule master switch |
| `time` | string | Device local time `YYYY-MM-DD HH:MM:SS`, or `"no time yet"` right after boot. Schedules only fire when time is valid |
| `next` | string | Next scheduled action, e.g. `"Tue 10:00 -> p2"`, `""` if none or the schedule is off |
| `uptime` | int | Seconds since boot (a drop means the device rebooted) |
| `rssi` | int | WiFi signal in dBm (diagnostic) |
| `heap` | int | Free memory in bytes (diagnostic) |

A client can treat the desk as **busy** when `moving == true` **or** `goto` starts with `"moving"`.

### 5.2 `POST /api/goto`: drive to an exact height

Body: `height=<cm>`, for example `height=95.3`. A decimal comma is accepted too.

- Valid range **50–130 cm**. Below 100 the target is rounded to 0.1 cm. From 100 up it's rounded to a **whole centimetre** (the display can't show more).
- Returns immediately with `{"ok":true}`. The move then runs on the device, typically 3–25 s. Follow it via `GET /api/state` → `goto`.
- A new `goto` while one is running **retargets** it. `POST /api/press`, `POST /api/cancel` or touching the keypad **stops** it.
- The device keeps correcting with small taps until the display shows **exactly** the target (or gives up after 20 corrections). Typical duration: 3–5 s for small steps (≤ 2.5 cm); long moves take the travel time (≈ 2.4 cm/s) + 2–5 s.

Errors (`409`): `bridge mode is off`, `no data from box`, `height unknown - press any button once`, `desk shows 'Hot' - overheat protection, wait about 20 min`, `desk's top limit is 115.0` / `desk's bottom limit is 70.0` (target beyond a **known** limit), and `400`: `height must be 50-130`, `height missing`. The 400 range check runs first.

**`goto` status strings** (in `/api/state`):

| Value | Meaning | Final? |
|---|---|---|
| `moving to 95.3` | In progress | no |
| `reached 95.3` | Display shows exactly the target | yes ✔ |
| `gave up at 95.4` | Couldn't hit it exactly after 20 corrections (very rare). Value = where it stopped | yes |
| `stopped at 88.1` | Cancelled by `/api/cancel` or a `/api/press` | yes |
| `stopped at top limit 115.0` / `stopped at bottom limit 70.0` | Drove into the end stop (limit was unknown). The limit is now learned and saved | yes |
| `stopped (keypad) at 88.1` | Someone touched the physical keypad | yes |
| `aborted: desk shows 'Hot'` | Overheat lockout appeared during the move | yes |
| `aborted: desk not moving at 72.8` | The desk didn't move at all while held (blocked or locked) | yes |
| `aborted: no data from box (…)`, `aborted: timeout at …`, `aborted: display did not wake (…)` | Hardware / communication problems | yes |

Rule for clients: **final = does not start with `"moving"`**. Branch on the prefix, not the exact text. Parse the number at the end if you want the stop position, but prefer `height`.

### 5.3 Raw button presses

`POST /api/press`, body: `key=<key>&ms=<duration>`

| key | Button |
|---|---|
| `p1` `p2` `p3` `p4` | Memory presets 1–4 (the desk drives to the stored height by itself) |
| `up` / `down` | Arrow buttons. The desk moves while "held" |
| `m` | Memory button. **Don't expose this in an app:** `M` followed by `1`–`4` **overwrites** a preset |

- `ms` = how long the button is held, 50–3000, default 300. A preset needs only a tap (300). For up/down it's the movement time.
- **Display asleep:** the first press only wakes the display, and the desk doesn't move. For presets, send the same preset again ~0.8 s later if `displayOn` was `false` before the first press. Hold-to-move (below) handles this naturally.
- Returns `{"ok":true}` immediately. `409` if bridge is off.

`POST /api/cancel` (no body): releases any press and stops any go-to move immediately. Always safe to call.

### 5.4 Schedule

`GET /api/schedule`

```json
{"enabled":true,"entries":[
  {"en":1,"t":"10:00","days":31,"key":"p2"},
  {"en":1,"t":"10:45","days":31,"key":"p1"}
]}
```

| Field | Meaning |
|---|---|
| `enabled` | Master switch for the whole schedule |
| `en` | `1` = this entry is active, `0` = kept but inactive |
| `t` | `"HH:MM"`, 24 h, device local time (Romania, DST handled) |
| `days` | Bitmask: Mon=1, Tue=2, Wed=4, Thu=8, Fri=16, Sat=32, Sun=64. Mon–Fri = 31, every day = 127 |
| `key` | Action: `p1`…`p4` (drive to that memory preset) |

Limits: max **16 entries**. If two entries share the same minute, only the first fires.

`POST /api/schedule` with any combination of:
- `enabled=0|1`: change only the master switch (entries are kept).
- `entries=<list>`: **replace the whole list**. Format: entries separated by `;`, fields by `,` → `en,HH:MM,days,key`.
  Example: `entries=1,10:00,31,p2;1,10:45,31,p1`. Send `entries=` (empty) to delete all. URL-encode the value.

At least one of the two fields must be present (`400 nothing to change`). Bad entries → `400` with the offending entry in the error text, and nothing is changed.

**Client pattern:** `GET` the schedule → edit locally → `POST` with **both** `enabled` and the full `entries` list. There's no per-entry endpoint and no IDs; the list order is the identity.

Behaviour on the device:
- An entry fires once in its minute, as a press of the preset key.
- It never fires in the minute the device booted.
- If **M** was pressed within the last 10 s (risk of overwriting a preset), it waits up to 2 min.

### 5.5 `POST /api/limits`: set / reset the end stops

`minHeight`/`maxHeight` (see 5.1) are learned when a go-to drives into an end stop, or set here. **Resolution follows the display:** from 100 cm up a limit is always a whole centimetre (115.0, never 114.6), below 100 it has 0.1 cm resolution. Manually set limits are rounded the same way.

Only the fields that are sent are changed:

| Body | Effect |
|---|---|
| `reset=1` | Forget both limits (`null`). They are learned again the next time a go-to drives into an end stop |
| `min=<cm>` / `max=<cm>` | Set a limit by hand (50–130, rounded as above) |
| `min=-` / `max=-` | Forget only that limit |

Response: `{"ok":true,"minHeight":70.0,"maxHeight":115.0}`.
Errors (`400`): `nothing to change`, `min must be 50-130 or -`, `max must be 50-130 or -`, `min must be below max`. Safe to retry (absolute values).

Typical use: a "Reset desk limits" button in the app settings (after the desk was re-calibrated or its end stops changed), or entering the limits by hand.

---

## 6. Client scenarios (recommended flows)

### 6.1 App start / screen opened / app back in foreground
1. Resolve the address (section 2).
2. `GET /api/state` (with retries).
3. Show `height` (big), and an error banner if `error != ""`. Disable controls if `bridge == false` or `error != ""` or `boxOk == false`.
4. If the desk is busy (`moving` or `goto` starts with `moving`) → start following it ([6.3](#63-follow-a-movement-progress--polling)).
5. Optionally `GET /api/schedule` for the schedule screen and `next` for a "next: Tue 10:00 → Stand" hint.

**Offline** (timeout after retries): show "Desk not reachable" with a retry button. The physical keypad still works. No other action needed.

### 6.2 Go to a height (main feature)
1. The user picks a height: a slider/number input 50–130, or a saved favourite such as "Sit 72.0" or "Stand 110".
   - Limit the range to `minHeight`–`maxHeight` (50–130 for an unknown limit). Above 100, only offer whole numbers.
2. `POST /api/goto height=110`
   - `200` → start following ([6.3](#63-follow-a-movement-progress--polling)) and show "Moving to 110…".
   - `409` → show `error` text (e.g. the Hot message).
3. When `goto` is final: show the result. `reached …` = success. Anything else = show it as a warning with the stop height.
4. Offer a big **Stop** button while moving → `POST /api/cancel`.

App-side favourites ("Sit", "Stand", "Focus") are just named target heights stored in the app. They're independent of the desk's 4 memory presets.

### 6.3 Follow a movement (progress / polling)
After any action that moves the desk (goto, preset, up/down release):
```
wait 0.8 s
loop:
  GET /api/state
  update height + status
  if not busy (moving == false AND goto not "moving…"): still++ else still = 0
  stop when still == 3 (≈3 s of no movement) or after 120 s
  wait 1 s
```
Never run two follow-loops at once. Restart the loop on each new action.

### 6.4 Presets 1–4
`POST /api/press key=p2` → follow ([6.3](#63-follow-a-movement-progress--polling)). If `displayOn` was `false` just before, send the press a second time after ~0.8 s (the first one only woke the display). Presets move to heights stored in the desk itself, which the API can't read. The app can learn them by recording `height` after a preset move finishes.

### 6.5 Hold-to-move (up/down buttons)
```
on button down:
  every 300 ms while held: POST /api/press key=up&ms=450
    (skip a tick if the previous request hasn't returned yet)
on button up / finger leaves / app paused:
  POST /api/cancel        <- important: stops the desk immediately
  follow (6.3)
```
Each press holds for 450 ms and is renewed every 300 ms, so the desk moves smoothly. If the app dies or the network drops, the desk stops by itself within 0.45 s.

### 6.6 Schedule screen
- List entries: time, weekday chips (from the bitmask), action (preset name), an enable toggle per entry, and a master toggle (`enabled`).
- Show `next` from `/api/state` as "Next: Tue 10:00 → Preset 2".
- Save: `POST /api/schedule` with `enabled` **and** the complete `entries` list. Then `GET` again to refresh.
- Master switch only: `POST enabled=0|1` (entries untouched).
- Validation: max 16 entries, time `HH:MM`, at least one weekday, action p1–p4.
- **Note:** schedule entries can currently only trigger **presets**, not exact heights. If the app needs "stand at 110 cm on schedule", store the height in preset (e.g.) 2 on the desk, or the firmware needs an extension (planned option: `key` = `h:110`).

### 6.7 Error / edge states to design for
| State (from `/api/state`) | Show |
|---|---|
| `error` text | Only counts once shown on the desk display for ≥ 0.5 s (a single odd frame while moving is ignored) |
| `error == "Hot"` | "Desk motor is cooling down (overheat protection). Try again in ~20 minutes." Disable movement |
| other `error` text | "Desk shows '<error>'" + disable movement |
| `boxOk == false` | "No connection between controller and desk (check cable)" |
| `bridge == false` | "Remote control disabled on the device", read-only |
| `height == null` | "Height unknown, press any button on the desk once" |
| `time == "no time yet"` | Schedule paused until the device has internet time (usually seconds after boot) |
| `uptime` decreased | Device rebooted (informational). The device also reboots itself after 5 min without WiFi (only while idle): the app sees a few minutes offline, then a small `uptime` |
| request timeouts | "Desk not reachable". The keypad still works (bypass relay) |

### 6.8 Optional ideas for the app
- Home-screen widget / quick-settings tile: "Sit" / "Stand" buttons → `POST /api/goto`.
- Android notification at a scheduled time is **not needed**: the device moves on its own. The app may show the next scheduled action.
- Sit/stand time statistics can be derived app-side by sampling `height` when the app is opened. The device doesn't log history.

---

## 7. Mock backend (for app development without the desk)

The app must be fully usable against a **simulated desk**. Build it into the app, selectable in a debug/settings screen ("Demo mode"), and use it for automated tests.

### 7.1 Architecture

```
            ┌──────────────── DeskApi (abstract) ────────────────┐
            │ getState() goTo(h) press(key, ms) cancel()          │
            │ getSchedule() setSchedule(enabled?, entries?)       │
            └──────────────┬───────────────────────┬──────────────┘
                 HttpDeskApi (real)        MockDeskApi (simulated desk)
```

- The UI only talks to `DeskApi`. `HttpDeskApi` maps 1:1 to section 5. `MockDeskApi` implements the same interface in-process.
- **Errors are part of the interface.** Both implementations must surface the same error types:
  - `Offline` / timeout.
  - `Forbidden` (403).
  - `BadRequest(message)` (400).
  - `Conflict(message)` (409).
  
  The mock must therefore throw exactly what the real API would.
- **Optional:** also expose the mock over HTTP (e.g. a small Dart `shelf` server on `localhost:8080` that serves the exact JSON of section 5). Point `HttpDeskApi` at it to test the HTTP/JSON layer and the polling code end to end.

### 7.2 Simulated desk model

Run a simulation tick every 100 ms (a `Timer.periodic`). The state matches `/api/state`.

| Property | Value to simulate |
|---|---|
| Height range | 70.0 – 115.0 cm (hard end stops) |
| `minHeight` / `maxHeight` | 70.0 / 115.0. Fault switch "limits unknown" → `null`; learned again when the desk hits an end stop |
| Start height | 70.0 |
| Speed | 2.4 cm/s when moving (both directions, measured) |
| Acceleration | Reaches full speed after 0.4 s of holding |
| Run-on | After release, keeps moving ~0.44 s × current speed (≈1.0–1.1 cm at full speed, measured) |
| Smallest movement | Any press that moves the desk moves it **0.2–0.3 cm** at least (makes exact-hit logic realistic) |
| Display resolution | `display` = `"%.1f"` below 100, `"%d"` (truncated to whole cm) from 100 up |
| Display sleep | Dark (`display=""`, `displayOn=false`) 10 s after the last movement or press |
| Wake rule | While dark, the **first** press only wakes the display (no movement). Height stays known (`height` keeps the last value) |
| Memory presets | p1 = 70.0, p2 = 110.0, p3 = 90.0, p4 = 100.0 (inside the limits; the desk drives there by itself after a tap, then stops exactly) |
| `moving` | true while the height changed within the last 1 s |
| Overheat | Count motor-running seconds in a rolling 20 min window. Above **120 s** → `error="Hot"`, `display="Hot"` (when lit), all movement refused for 20 min (simulation-time) |
| Keypad | Not simulated (`keypadKey="none"`, `keypadOk=true`) |
| Clock | `time` = phone local time formatted `YYYY-MM-DD HH:MM:SS` |
| `next` | Computed from the mock schedule exactly as in 5.4 (`"Tue 10:00 -> p2"`) |
| Diagnostics | `bridge=true`, `relay=true`, `boxOk=true`, `uptime` counts up, `rssi=-41`, `heap=220000` |

### 7.3 Simulated behaviour per call

- **`getState()`:** returns a snapshot of the model.
- **`press(key, ms)`:**
  - Validate as the real API (`key` in m/p1–p4/up/down, `ms` clamped to 50–3000).
  - Refuse with `Conflict("desk shows 'Hot' …")` while overheated.
  - `up`/`down` move while held for `ms` (then run-on).
  - `p1`–`p4` start a preset drive.
  - `m` does nothing visible.
  - Any press cancels a running go-to (`goto="stopped at …"`).
  - Apply the wake rule.
- **`cancel()`:** stops holding immediately (run-on still applies). A running go-to → `"stopped at <h>"`.
- **`goTo(h)`:**
  - Validate 50–130 (`BadRequest("height must be 50-130")`). Round as in 5.2.
  - Refuse when overheated.
  - Then simulate the real controller: wake if dark → hold toward the target → release early → 1–3 correction taps → `goto="reached <h>"`.
  - Refuse a target beyond a **known** limit with `Conflict("desk's top limit is 115.0")` / `"desk's bottom limit is 70.0"`.
  - The mock may simply animate to the exact target with realistic timing: `|Δ| / 2.4 s` + 2–5 s for corrections. It must pass through the status `"moving to <h>"` and end with `"reached <h>"`. With an **unknown** limit and a target beyond the end stop (70/115) it drives into the stop, ends with `"stopped at top limit <h>"` (or bottom) and learns the limit.
  - A new `goTo` retargets.
- **`getSchedule()` / `setSchedule()`:** in-memory (optionally persisted with `shared_preferences`). Apply the same validation as 5.4: max 16, `HH:MM`, days 0–127, key p1–p4, partial update rules.
  - **The mock should also *execute* the schedule** (check every second; an entry fires as a preset press), so the app shows the desk moving at the scheduled time in demo mode.

### 7.4 Fault injection (debug panel)

The mock needs switches to force every state of [6.7](#67-error--edge-states-to-design-for), so all UI paths can be built and tested:

| Switch | Effect |
|---|---|
| Latency | Add 0–2000 ms delay to every call (default 80 ms) |
| Drop rate | Fail X % of calls with a timeout (default 0 %). Use ~20 % to test retries |
| Offline | Every call times out |
| Overheat now | Set `error="Hot"` immediately |
| Bridge off | `bridge=false`. press/goTo → `Conflict("bridge mode is off")` |
| Box disconnected | `boxOk=false`. goTo → `Conflict("no data from box")` |
| Height unknown | `height=null`. goTo → `Conflict("height unknown - press any button once")` |
| No time | `time="no time yet"`, schedule doesn't fire, `next=""` |
| Reboot | `uptime` resets to 0, the go-to status clears, `display` dark |
| Keypad override | During a go-to: end it with `"stopped (keypad) at <h>"` |
| Give up | Next go-to ends with `"gave up at <target±0.1>"` |
| Limits unknown | `minHeight`/`maxHeight` = `null` until an end stop is hit |

The mock also implements `POST /api/limits` (5.5) with the same validation.
| Time warp | Run the simulation ×10 (fast-forward the cooldown and schedules) |

### 7.5 Fixtures (exact JSON the real device returns)

Use these in unit tests of the JSON parsing:

```json
{"height":72.8,"display":"","displayOn":false,"moving":false,"keypadKey":"none","error":"","goto":"","bridge":true,"relay":true,"boxOk":true,"keypadOk":true,"scheduleEnabled":false,"time":"2026-12-01 18:56:28","next":"","uptime":12,"rssi":-37,"heap":220652}
```
```json
{"height":95.3,"display":"95.3","displayOn":true,"moving":true,"keypadKey":"none","error":"","goto":"moving to 110.0","bridge":true,"relay":true,"boxOk":true,"keypadOk":true,"scheduleEnabled":true,"time":"2026-12-01 10:00:04","next":"Mon 10:45 -> p1","uptime":3605,"rssi":-41,"heap":219884}
```
```json
{"height":110.0,"display":"110","displayOn":true,"moving":false,"keypadKey":"none","error":"","goto":"reached 110.0","bridge":true,"relay":true,"boxOk":true,"keypadOk":true,"scheduleEnabled":true,"time":"2026-12-01 10:00:31","next":"Mon 10:45 -> p1","uptime":3632,"rssi":-40,"heap":220104}
```
```json
{"height":72.8,"display":"Hot","displayOn":true,"moving":false,"keypadKey":"none","error":"Hot","goto":"aborted: desk shows 'Hot'","bridge":true,"relay":true,"boxOk":true,"keypadOk":true,"scheduleEnabled":false,"time":"2026-12-01 18:54:54","next":"","uptime":40,"rssi":-41,"heap":220512}
```
```json
{"enabled":true,"entries":[{"en":1,"t":"10:00","days":31,"key":"p2"},{"en":0,"t":"10:45","days":31,"key":"p1"}]}
```
```json
{"height":115.0,"display":"115","displayOn":true,"moving":false,"keypadKey":"none","error":"","goto":"stopped at top limit 115.0","minHeight":null,"maxHeight":115.0,"bridge":true,"relay":true,"boxOk":true,"keypadOk":true,"scheduleEnabled":false,"time":"2026-12-01 20:57:40","next":"","uptime":95,"rssi":-40,"heap":220020}
```
```json
{"ok":true}
```
```json
{"ok":false,"error":"desk's top limit is 115.0"}
```
```json
{"ok":false,"error":"desk shows 'Hot' - overheat protection, wait about 20 min"}
```
```json
{"ok":false,"error":"missing X-Desk header"}
```

---

## 8. Quick reference (curl)

```bash
H="X-Desk: 1"; D=http://desk.local

curl $D/api/state
curl -X POST -H "$H" -d "height=110"  $D/api/goto
curl -X POST -H "$H"                  $D/api/cancel
curl -X POST -H "$H" -d "key=p1"      $D/api/press
curl -X POST -H "$H" -d "key=up&ms=450" $D/api/press
curl $D/api/schedule
curl -X POST -H "$H" --data-urlencode "enabled=1" \
     --data-urlencode "entries=1,10:00,31,p2;1,10:45,31,p1" $D/api/schedule
curl -X POST -H "$H" -d "enabled=0"   $D/api/schedule
curl -X POST -H "$H" -d "reset=1"     $D/api/limits
curl -X POST -H "$H" -d "min=70&max=115" $D/api/limits
```

---

## 9. Firmware / hardware notes (for maintainers)

- **Bus:** 9600 8N1 over the RJ45 cable.
  - Keypad → box: `A5 00 KEY (FF-KEY) FF`. KEY: M `01`, P1 `02`, P2 `04`, P3 `08`, P4 `10`, Up `20`, Down `40`.
  - Box → keypad: `5A D1 D2 D3 01 CS`. D = 7-segment digits, bit 7 = decimal point. CS = sum of D1..01.
- **Wiring:** a 4-channel BSS138 level shifter (HV = desk 5V).
  - HV2/LV2: keypad-side orange → GPIO 26.
  - HV3/LV3: orange-white (box → keypad) → GPIO 27.
  - HV1/LV1: GPIO 17 → relay NO.
  - HV4/LV4: GPIO 4 → relay IN.
  - Relay COM = box-side orange, NC = keypad-side orange.
  - The ESP32 is powered by its own USB supply. The desk's 5V line can't supply it.
- **Files:**
  - `desk.cpp`: bus bridge, display decoding, go-to-height controller (learns run-on and tap size and stores them in flash).
  - `schedule.cpp`: schedule storage and runner.
  - `web.cpp`: the API.
  - `relay.cpp`: bypass relay.
  - `web/index.html`: page source → run `tools/gen_web_page.ps1` to regenerate `web_page.h` (gzipped).
  - `secrets.h`: WiFi and OTA passwords, private.
  - `tools/desk_sniffer`: the protocol sniffer used to reverse-engineer the bus.
- **Build:** `arduino-cli compile --fqbn esp32:esp32:esp32:PartitionScheme=min_spiffs`. Upload by USB, or wirelessly with `espota.exe -i <ip> -p 3232 -a <ota password> -t 30 -f table_wireless.ino.bin`. OTA takes ~2.5 min on this WiFi; the keypad keeps working during it.
- **USB serial commands (115200):** `state`, `press <key> [ms]`, `goto <cm>`, `stop`, `bridge on|off`, `relay on|off|auto|low|high`, `debug on|off`, `sched`, `heap`, `wifi`.
