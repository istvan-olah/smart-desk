# API changes: addendum to the app's API README

These changes were made to the desk firmware **after** the mobile app received its copy of the API documentation. Apply them on top of that README. Everything not mentioned here is unchanged.

---

## 1. New fields in `GET /api/state`

| Field | Type | Meaning |
|---|---|---|
| `minHeight` | number \| null | Desk's **bottom limit** in cm. Currently **70.0** |
| `maxHeight` | number \| null | Desk's **top limit** in cm. Currently **115.0** |
| `lastSchedule` | string | *(added 2026-12-06)* What the last scheduled entry did since boot, e.g. `"Fri 04 10:30 -> p3: woke display, then pressed"`, `"... : pressed"`, `"... : skipped, bridge off"`, `"... : waiting, M mode active"`. `""` if none has fired since boot. The app can show it under the schedule as "last run" |

**Schedule fix (2026-12-06):**
- **Before:** scheduled presets didn't move an unattended desk. With the display dark, the box treats the first press as "wake up" only.
- **Now:** a scheduled entry wakes the display first (a short down tap), then presses the preset.
- **Verified on the desk:** an entry at 01:20 with the display dark drove from 70.0 to preset 3 (104 cm).
- `POST /api/press` is unchanged (raw single press). Clients pressing a preset on a dark display still need to press twice, as described in the README.

- The limits are learned when the desk is driven into an end stop, or set on the device. `null` = not known yet: fall back to the general 50–130 validation.
- **Use them for the height slider/input range** and for validating favourites ("Stand 118" is impossible on this desk).

Full example:
```json
{"height":70.0,"display":"","displayOn":false,"moving":false,"keypadKey":"none","error":"","goto":"reached 70.0","minHeight":70.0,"maxHeight":115.0,"bridge":true,"relay":true,"boxOk":true,"keypadOk":true,"scheduleEnabled":false,"time":"2026-12-01 21:02:11","next":"","uptime":420,"rssi":-38,"heap":219904}
```

**Resolution:** limits follow the display. A limit from 100 cm up is always a **whole centimetre** (115.0, never 114.6); below 100 it has 0.1 cm resolution. Learned limits come from the display, and manually set ones are rounded the same way.

### New endpoint: `POST /api/limits` (set / reset the end stops)

Requires `X-Desk: 1`. Only the fields that are sent are changed:

| Body | Effect |
|---|---|
| `reset=1` | Forget both limits (`null`). The device learns them again the next time a go-to drives into an end stop |
| `min=<cm>` / `max=<cm>` | Set a limit by hand (50–130, rounded as above) |
| `min=-` / `max=-` | Forget only that limit |

Response: `{"ok":true,"minHeight":70.0,"maxHeight":115.0}`.
Errors (`400`): `nothing to change`, `min must be 50-130 or -`, `max must be 50-130 or -`, `min must be below max`.

Typical use: a "Reset desk limits" button in the app's settings (after the desk was re-calibrated or its end stops changed), or entering the limits by hand.

```bash
curl -X POST -H "X-Desk: 1" -d "reset=1"          http://desk.local/api/limits
curl -X POST -H "X-Desk: 1" -d "min=70&max=115"   http://desk.local/api/limits
```

Mock: implement the same endpoint and validation.

## 2. `POST /api/goto`: new refusals

In addition to the existing errors, a target beyond a known limit is refused immediately with **`409`**:

```json
{"ok":false,"error":"desk's top limit is 115.0"}
{"ok":false,"error":"desk's bottom limit is 70.0"}
```

The general `400 height must be 50-130` check still runs first.

## 3. `goto` status strings: changed / new

| Value | Meaning | Final? |
|---|---|---|
| `stopped at top limit 115.0` | **new.** Drove into the top end stop (limit is learned and saved) | yes |
| `stopped at bottom limit 70.0` | **new.** Same for the bottom end stop | yes |
| `aborted: desk not moving at 72.8` | **changed** (was `aborted: desk not moving (end of travel?) at …`). The desk didn't move at all while held (blocked or locked) | yes |

All other values are unchanged: `moving to …`, `reached …`, `gave up at …`, `stopped at …`, `stopped (keypad) at …`, `aborted: desk shows '…'`, `aborted: no data from box (…)`, `aborted: timeout at …`, `aborted: display did not wake (…)`.

Rule unchanged: **final = does not start with `"moving"`**. Branch on the prefix, not on exact text.

## 4. Behaviour notes (no API shape change)

- **Exact positioning:** `goto` now corrects until the display shows **exactly** the target, up to 20 corrections (was 15). Typical duration:
  - small steps (≤ 2.5 cm): 3–5 s
  - long moves: travel time (≈ 2.4 cm/s) + 2–5 s
  
  `gave up at …` should be very rare.
- **Above 100 cm** targets are whole centimetres (the desk display has no decimals there). `height` is then a whole number, e.g. `110.0`. Only offer whole numbers ≥ 100 in the UI.
- **`error` field:** text now has to be shown on the desk display for at least 0.5 s before it counts as an error. A single odd display frame while moving is ignored. The `"Hot"` overheat lockout is unchanged.
- **Device self-recovery:** if the device loses WiFi for 5 minutes it reboots itself (only while the desk is idle). For the app this looks like a few minutes offline, then `uptime` resets to a small number. Nothing else changes.

## 5. Mock backend: update the simulated desk

| Property | Old value in README | New value |
|---|---|---|
| Height range (end stops) | 62.0 – 127.0 | **70.0 – 115.0** |
| `minHeight` / `maxHeight` in mock state | (not present) | `70.0` / `115.0` (add a fault-injection switch "limits unknown" → `null`, `null`) |
| goTo beyond limits | aborted at end stop | **`Conflict("desk's top limit is 115.0")`** / `"desk's bottom limit is 70.0"` when limits are known. When unknown: drive to the end stop and finish with `stopped at top limit <h>` / `stopped at bottom limit <h>`, then set the limit |
| Speed | 3.0 cm/s | **2.4 cm/s** (measured) |
| Run-on after release | ≈ 0.35 s × speed | **≈ 0.44 s × speed** (≈ 1.0–1.1 cm, measured) |
| Smallest movement | 0.2 cm | **0.2–0.3 cm** (measured) |
| Memory presets | p1 72.0, p2 110.0, p3 90.0, p4 100.0 | **p1 70.0**, p2 110.0, p3 90.0, p4 100.0 (all must be inside the limits) |
| Start height | 72.0 | 70.0 |

New fixtures:
```json
{"ok":false,"error":"desk's top limit is 115.0"}
```
```json
{"height":115.0,"display":"115","displayOn":true,"moving":false,"keypadKey":"none","error":"","goto":"stopped at top limit 115.0","minHeight":null,"maxHeight":115.0,"bridge":true,"relay":true,"boxOk":true,"keypadOk":true,"scheduleEnabled":false,"time":"2026-12-01 20:57:40","next":"","uptime":95,"rssi":-40,"heap":220020}
```
