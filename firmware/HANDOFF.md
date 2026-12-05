# Firmware handover: ESP32 desk bridge

The state as of **2026-12-01**. Written for an agent (or person) continuing this work with no prior context.

## 1. What this is

ESP32 firmware that turns a **QMOBILI MOTION** standing desk (control box **SHD03-3**, made by Shengzhou Shenghua, keypad with M/1/2/3/4/▲/▼ and a 3-digit display, RJ45 cable between them) into a WiFi-controllable desk. The original keypad keeps working.

Features, all **working and tested on the real desk**:
- Pass-through of the keypad ↔ box serial bus. The ESP32 can **press any button** and **read the height** from the display.
- **Go to an exact height** (`goto 85.3`). It holds, releases early by the learned run-on, then corrects with taps until the display shows exactly the target. Results: every move that stayed within the desk's range ended exactly on target.
- **Weekly schedule** (time + weekdays → preset 1–4) that runs on the ESP32 itself (NTP, Romanian time zone).
- **Web page** (minimal backup UI) + **JSON API** used by the mobile app.
- **Bypass relay:** when the ESP32 is off, rebooting, updating or crashed, the keypad is wired straight to the box. Verified.
- **Wireless updates** (OTA), with the keypad bypassed during the update.
- Safety:
  - The physical keypad always overrides.
  - Holds renew every 250 ms (a hang stops the desk).
  - "Hot" overheat lockout is detected; moves are refused or aborted.
  - Learned end stops (70.0 / 115.0 cm).
  - "M" save-preset guard.
  - WiFi self-recovery.

## 2. Hardware (as built and verified in the printed case, 2026-12-03)

```
keypad ─RJ45─► [J2 breakout] ── level shifter (BSS138 4ch) ── ESP32-WROOM-32D dev board (USB-C power)
                    │                 │
                    └── relay (5V, low-trigger) ──► [J1 breakout] ─RJ45─► control box
```

The full wiring diagram is **`firmware/wiring/desk_bridge_wiring.pdf` (rev B)**. Source: `wiring.html`, which prints to PDF with headless Edge.

**RJ45 terminals: use the numbers PRINTED on the breakout boards.** These were verified on the desk: with only the box on J1 and the black probe on 4, terminal 3 ≈ 5 V, 6 ≈ 0 V, 1 ≈ 5 V, and 8 ≈ 4.5 V (data). An earlier version of this table used a mirrored T568B numbering (1↔8, 2↔7, …); that was wrong and caused the first assembly to fail.

The desk's own cable colours don't follow any standard, so wire by number only.

| Terminal | Keypad cable wire | Function | Wiring |
|---|---|---|---|
| 1 | yellow | +5 V supply for the keypad | J2·1 ↔ J1·1 |
| 2 | — | box input with weak pull-up, unused | not connected |
| 3 | — | +5 V from the box (can't power the ESP32: it sags to 4.2 V) | **J1·3 → level shifter HV only** |
| 4 | red | GND | J2·4 ↔ J1·4, + level shifter GND |
| 5 | white | GND | J2·5 ↔ J1·5 |
| 6 | — | 0 V, unused | not connected |
| 7 | brown | button data keypad → box (**split by the relay**) | J2·7 → HV2 + relay NC · J1·7 → relay COM |
| 8 | green | display data box → keypad | J2·8 ↔ J1·8, + HV3 |

The keypad cable only has wires on 1, 4, 5, 7 and 8. In the case, J2 is turned 180° relative to J1, so its terminal numbers run the other way.

Level shifter:

| Shifter channel | HV side | LV side |
|---|---|---|
| power | HV = J1·3 (desk 5 V) | LV = ESP32 3V3 |
| GND | J1/J2·4 | ESP32 GND |
| 1 | relay NO | GPIO 17 (TX to box) |
| 2 | J2·7 (keypad side) | GPIO 26 (RX from keypad) |
| 3 | terminal 8 | GPIO 27 (RX from box) |
| 4 | relay IN | GPIO 4 |

Channel 4 is needed because a 3.3 V pin can't switch the 5 V relay module off.

- **Relay COM = J1·7 (box side), NC = J2·7 (keypad side), NO = HV1.** A mix-up here (terminal 7 on NC with COM elsewhere) makes the box go silent once the relay switches on, and the keypad blinks "888".
- Relay VCC = ESP32 VIN (USB 5 V).
- The ESP32 is powered **only from USB**.

## 3. Bus protocol (reverse-engineered)

9600 baud, 8N1, both directions stream about 100 packets/s continuously.

**Keypad → box:** `A5 00 KEY (FF-KEY) FF`.
- KEY: none `00`, M `01`, P1 `02`, P2 `04`, P3 `08`, P4 `10`, Up `20`, Down `40` (one bit per key).
- The packet reports the current state, not events.

**Box → keypad:** `5A D1 D2 D3 ST CS`.
- D1–D3 are raw **7-segment bitmaps** (bit0 = a … bit6 = g, bit7 = decimal point). ST is always `01`. CS = (D1+D2+D3+ST) & FF.
- Sleep = blank digits (`00 00 00`). Blinking (e.g. M-mode) is done by the box.
- Letters: "Hot" = `76 5C 78`.
- The box does all the logic (the keypad is a dumb terminal). The first press after the display sleeps only wakes it. M followed by 1–4 **saves** a preset.

## 4. Desk facts learned by measurement (important for any change)

| Fact | Value |
|---|---|
| Limits | **70.0 – 115.0 cm** (stored on the device) |
| Display resolution | 0.1 cm below 100, **whole cm from 100 up** |
| Speed | ≈ 2.4 cm/s |
| Run-on after releasing a held key | ≈ 0.44 s × speed (≈ 1.0–1.1 cm) |
| Smallest possible movement | **0.2–0.3 cm** (a 0.1 cm move is impossible: step away, then come back) |
| Tap movement | ≈ (tap ms − 150) / 700 cm |
| Duty cycle | label: **2 min on / 18 min off**. When exceeded the box shows **`Hot`** and locks the motor for ~20 min. **Pace any test runs** |

## 5. Code map (`table_wireless/`)

| File | Contents |
|---|---|
| `table_wireless.ino` | setup/loop, WiFi (+ watchdog: all-channel scan, reboot after 5 min down), OTA, USB serial commands |
| `desk.cpp/.h` | bus parsers (with resync), 7-segment decoding, key injection (spinlock: the web task writes), height persisted in NVS, **go-to-height controller** (states IDLE/WAKE/MOVE/SETTLE, learned model `roUp/roDn/tapGain2/tapMin` in NVS, limits `limMin/limMax`), error ("Hot") detection with 0.5 s debounce |
| `schedule.cpp/.h` | schedule entries in NVS, runs once a second, never fires in the boot minute, M-mode postpone |
| `relay.cpp/.h` | bypass relay (auto = follows bridge mode), active-low |
| `web.cpp/.h` | ESP-IDF `httpd` (not the Arduino WebServer, which got blocked by browser keep-alive), JSON API, `X-Desk: 1` required on POST, `Connection: close` |
| `web/index.html` | **source** of the web page → run `tools/gen_web_page.ps1` to regenerate the gzipped `web_page.h` |
| `secrets.h` | WiFi + OTA password. **Not in git**: copy `secrets.example.h` to `secrets.h` and fill it in |
| `tools/desk_sniffer/` | standalone sketch used to reverse-engineer the bus (activity/baud detection, hex dump with frame sync) |
| `tools/*.ps1` | serial helper, go-to trial runner, network monitor (see §7) |

NVS keys (namespace `desk`):
- `bridge`, `height`, `relayLow`
- `roUp`, `roDn`, `tapGain2`, `tapMin` (the learned motion model)
- `limMin`, `limMax`

Namespace `sched`: `on`, `e`.

## 6. API

The **full API reference is in the mobile app's docs** (`docs/README.md` at the repo root, kept up to date by the app session), plus `firmware/API_CHANGES.md`. Endpoints:
- `GET /api/state`
- `POST /api/press` (key, ms)
- `POST /api/goto` (height)
- `POST /api/cancel`
- `GET/POST /api/schedule`
- `POST /api/limits` (reset / min / max)

Every POST needs the header `X-Desk: 1`. Errors are JSON `{"ok":false,"error":"…"}` with 400/403/404/409.

## 7. Build, flash, test (Windows)

- **CLI:** the one bundled with the Arduino IDE, `%LOCALAPPDATA%\Programs\Arduino IDE\resources\app\lib\backend\resources\arduino-cli.exe`. Core `esp32:esp32` 3.0.7. **Quit the Arduino IDE entirely** first (its `serial-monitor` process locks the COM port).
- **Board:** `esp32:esp32:esp32:PartitionScheme=min_spiffs` (needed for OTA headroom).
- **Port:** the USB port shows up as **COM5 or COM6** depending on the socket. Check with `[System.IO.Ports.SerialPort]::GetPortNames()`.

```powershell
$cli = "$env:LOCALAPPDATA\Programs\Arduino IDE\resources\app\lib\backend\resources\arduino-cli.exe"
$fqbn = "esp32:esp32:esp32:PartitionScheme=min_spiffs"
powershell -File tools\gen_web_page.ps1            # only after editing web/index.html
& $cli compile --fqbn $fqbn --output-dir build .
& $cli upload  --fqbn $fqbn -p COM6 --input-dir build
# wireless (firewall rule "ESP32 OTA (espota)" already exists on the dev PC):
& "$env:LOCALAPPDATA\Arduino15\packages\esp32\hardware\esp32\3.0.7\tools\espota.exe" -i <ip> -p 3232 -a <OTA_PASSWORD> -t 30 -f build\table_wireless.ino.bin
```

**OTA notes:**
- It takes ~2.5 min on this WiFi. The final "OK" often times out although the update did apply: check `uptime` in `/api/state`.
- A failed attempt leaves the old firmware running.

**USB serial (115200) commands:**
- `state`, `press <key> [ms]`, `goto <cm>`, `stop`
- `limits [min max | clear]`
- `bridge on|off`, `relay on|off|auto|low|high`
- `debug on|off` (logs display changes and the go-to controller's decisions)
- `sched`, `heap`, `wifi`

**Helper scripts (`tools/`):**
- `serial.ps1 -Port COM6 -Seconds 2 -Send "state","wifi"`: send commands and read the replies. It doesn't reset the board.
- `trials.ps1 -Port COM6 -Targets "110","85.5","70" -Log trials.log`: runs go-to moves and prints a summary.
  - **Mind the duty cycle**: keep each round to about 1 min of motor time per 20 min.
- `monitor.ps1`: periodic ping/page/heap/RSSI logging over WiFi.

**The device:** `http://desk.local/` or by its IP on the home network (DHCP; the USB `wifi` command prints it).

## 8. Known issues / quirks

- **WiFi large-packet loss** at the desk's location: small requests are fine, large transfers (page, OTA) sometimes stall. Mitigated by:
  - a gzipped 2.5 KB page
  - `Connection: close`
  - client retries
  - OTA with `-t 30`
  
  Cause not proven. It's not memory, power, the relay or TX power (all tested), so probably RF or the router. Changing the router's 2.4 GHz channel from 2 to 1/6/11 is untested.
- **Display digit shapes:** a "95.?" (unknown 7-segment pattern) appeared once while moving. Variant shapes for 7 and 9 were added, and unknown patterns are logged with their raw bytes (`debug on`). Not seen again yet.
- After a reboot the ESP32 doesn't know about an existing "Hot" lockout until the display lights up.
- **Not in git:** `secrets.h`. The OTA password and WiFi credentials live only on the dev PC.

## 9. Open items / next steps (by priority)

1. **Schedule by exact height** (currently presets only). Suggested: entry key `h:110.0`, firing `deskGoTo`. The app would need a matching UI.
2. **Motor-time guard:** track motor seconds in a rolling 20 min window and refuse or postpone moves before the box reaches "Hot".
3. **Final assembly** in the printed case (see `enclosure/`). After moving off the breadboard, re-verify:
   - keypad pass-through
   - the relay bypass with the ESP32 unplugged
   - one go-to
   - one OTA
4. **Home Assistant via MQTT** (needs a Mosquitto broker; not started).
5. Optional: router channel change to improve the WiFi link.

## 10. Rules the user cares about

- Positioning must be **exact** ("no discrepancies"): the display has to show exactly the target.
- The web page is **only a backup**: minimal, no constant polling (fetch on open / after an action). The mobile app is the primary client.
- The keypad must always keep working, including when the ESP32 is off (relay bypass).
- Don't drive the desk into "Hot": pace testing.
