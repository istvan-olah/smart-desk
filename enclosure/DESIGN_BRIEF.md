# Desk bridge enclosure: design brief for the 3D model

This document describes everything the **3D-printed enclosure** must contain and expose. It's written for the person designing the case in Fusion 360. No electronics knowledge is needed.

> **For the designer (agent): ask the user before modelling.** All component dimensions below are **approximations** (typical sizes of these parts). Clones vary by a few millimetres, and details like mounting holes and connector positions differ between sellers. The user has the physical parts and calipers. **Before building geometry, go through the questions in [section 8](#8-questions-to-ask-the-user-before-modelling) with the user**, a few at a time. Use the approximations only as placeholders and as sanity checks ("about 50 mm, does that match?"). Every value marked **⚠ verify** must come from the user.

---

## 1. What the device is

A small box that sits **under a standing desk**, inline on the cable between the desk's **keypad** (the hand control with the buttons and display) and the desk's **control box** (the motor controller). An ESP32 inside reads and sends the keypad signals so the desk can be controlled over WiFi. The original keypad keeps working.

```
  [desk keypad] ──RJ45 cable──► ┌───────────────┐ ──RJ45 cable──► [desk control box]
                                 │  THIS DEVICE  │
                                 └───────────────┘ ◄──USB-C cable── [5 V phone charger]
```

- It's mounted under the desktop, usually near the control box. It's rarely touched.
- **Three external connections:** 2 × RJ45 network-style jacks, 1 × USB-C (power only, also used for firmware updates).
- **No buttons, no display.** A small window or light pipe for status LEDs is optional.
- Power draw is under 1 W. **No ventilation or cooling is needed.**

---

## 2. Required openings (external interfaces)

The user specified the layout: the **two RJ45 jacks on opposite ends**, and the **USB-C on the same end as the control-box jack**.

| Face | Opening | Purpose | Notes |
|---|---|---|---|
| **"Box side" end** | RJ45 jack #1 | Cable to the desk **control box** | Clearance for the plug's latch and the user's finger to press it |
| **"Box side" end** | USB-C of the ESP32 board | Power from a 5 V charger, and firmware upload | Opening sized for a **cable plug overmould** (≈ 12 × 7 mm), not just the connector (≈ 9 × 3.3 mm) |
| **"Keypad side" end** (opposite) | RJ45 jack #2 | The keypad's cable plugs in here | Same as jack #1 |
| Any face (optional) | Ø 1.5–2 mm pinhole | Access to the ESP32 **BOOT/RST** buttons | Only for recovery. Nice to have, not required |
| Top or side (optional) | Light pipe / thin-wall window | ESP32 power LED, relay LED | Lets you see it's powered and whether the relay is switched |

**RJ45 openings:**
- A standard 8P8C jack face is ≈ **16 × 14 mm**. Make the cut-out match the jack housing with **+0.3 mm** clearance per side. **⚠ verify** on the breakout boards you ordered.
- **Mechanical load:** plugging in an RJ45 plug pushes on the jack with roughly 20–30 N, and pulling the cable pulls on it. **The breakout boards must be held firmly**, with a back-stop or rib behind the PCB and screws or clips, so the jack can't be pushed into the case or ripped out.
- The jack's latch side (the side with the plastic clip of the plug) needs ≈ **8 mm** of free space outside the case, so a finger can press the clip.

**USB-C opening:**
- The ESP32 board must be positioned so its USB-C connector sits **flush with or ≤ 1 mm behind** the outside wall. Otherwise the plug won't seat fully.
- Support the ESP32 board behind the USB connector as well. Plugging in USB-C pushes the board backwards.

---

## 3. Components inside

| # | Part | Typical size (L × W × H) | Mounting | Notes |
|---|---|---|---|---|
| 1 | **ESP32 dev board** (ESP32-WROOM-32D, USB-C) | 30-pin version: **51.5 × 28.5 mm** PCB, 38-pin version: **55 × 28 mm**. Height ≈ 13 mm including pin headers (pins point down ≈ 8.5 mm) **⚠ verify** | Many have **no mounting holes**, so use a cradle or slot (rails on both long edges plus a clip), or 4 × Ø 2.5–3 mm holes if present **⚠ verify** | **Antenna end** (the end of the metal-shielded module opposite the USB connector, see [5.1](#51-wifi-antenna-keep-out-important)) |
| 2 | **Level shifter** (4-channel "BSS138 / MH" module) | ≈ **15.5 × 13.5 mm**, ≈ 3 mm thick + pin headers **⚠ verify** | No holes: a small pocket or slot, or held by its wires | Tiny. 2 × 6 pins |
| 3 | **Relay module**, 1-channel 5 V (blue relay, "low level trigger") | ≈ **50 × 26 × 19 mm** (relay body ≈ 19 × 15.5 × 15 mm) **⚠ verify** | Usually **2–4 × Ø 3 mm holes** **⚠ verify positions** | The **largest part**. 3 screw terminals (COM/NO/NC) on one end and a 3-pin header (VCC/GND/IN) on the other. It **clicks** audibly when switching. Has a red/green LED |
| 4 | **RJ45 breakout board** ×2 (ordered, model unknown) | Common types: ≈ **36 × 36 × 18 mm** (with screw terminals) or ≈ **20 × 18 × 16 mm** (pin-header type) **⚠ verify, critical** | Usually 2 × Ø 3 mm holes **⚠ verify** | The jack faces outward through the case wall. 8 wires leave each board inside |
| 5 | **Wiring** | Dupont jumpers and/or soldered wires | n/a | Allow space, see [4](#4-internal-wiring-and-space-for-wires) |

**Rough envelope estimate**, to be refined after measuring: inner space ≈ **110 × 65 × 30 mm**, outer ≈ **115 × 70 × 35 mm** with 2–2.5 mm walls. The relay module and the two RJ45 boards dominate the size.

---

## 4. Internal wiring and space for wires

There are ~20 short wires inside. The designer doesn't need to route them exactly, but must leave room:

```
 keypad-side RJ45 board                                   box-side RJ45 board
 ┌───────┐  4 wires pass straight through to the other board  ┌───────┐
 │  J2   │══════════════════════════════════════════════│  J1   │
 │       │── orange (keypad) ──┬──► relay NC             │       │
 │       │                     └──► level shifter HV2    │       │◄── orange (box) ── relay COM
 │       │── orange-white ─────────► level shifter HV3 ──►│       │
 │       │── green +5V ────────────► level shifter HV ───►│       │
 │       │── blue GND ─────────────► level shifter GND ──►│       │
 └───────┘                                                └───────┘
          level shifter LV side ──► ESP32 (5 wires)
          relay VCC/GND/IN ◄─────── ESP32 / level shifter (3 wires)
          relay NO ◄─────────────── level shifter HV1
```

- **Between the two RJ45 boards:** all 8 wires connect through: 7 directly, and the orange one through the relay. Plan a **wire channel** between them.
- **Dupont connectors** stick up **≈ 14 mm** above the pins they plug onto. If the boards are connected with dupont jumpers, leave **≥ 15 mm** of headroom above every header (ESP32, level shifter, relay input header).
- **Screw terminals** (relay, maybe the RJ45 boards) need a **screwdriver path** from above during assembly. Assembly is done with the lid open.
- Add **2–4 zip-tie anchor slots or wire clips** on the floor to keep the wires away from the antenna and the lid.

---

## 5. Design requirements

### 5.1 WiFi antenna keep-out (important)
- The ESP32's antenna is the **flat end of the metal-shielded module** (a squiggly copper trace, no metal shield over it), at the **opposite end from the USB connector**. That puts it on the **keypad-side** half of the box.
- **Keep ≥ 15 mm** around the antenna free of: the relay, screws, metal inserts and wire bundles. Plastic walls are fine.
- Don't put the antenna end against the desk's metal frame side. If the mounting orientation allows it, it should point **away from metal** (towards the room or downwards), not against the frame.
- **Don't use metal-filled or carbon-fibre filament** for the case. PLA, PETG and ASA are all fine.

### 5.2 Mounting under the desk
- **2 mounting tabs** with Ø 4.5 mm holes (countersunk for 4 mm wood screws), on the outside of the case, preferably on the long sides. The case hangs **upside-down under the desktop**, so the lid faces down or sideways and must not be the load-bearing part.
- Alternative or addition: a flat area of ≥ 40 × 40 mm on the back for double-sided VHB tape.
- The cables hang down from the RJ45 plugs. Optional **cable strain-relief hooks** next to each jack (a zip-tie slot) are a plus.

### 5.3 Enclosure
- Two-part: **base + lid**, closed with **4 × M3 screws** (heat-set inserts or self-tapping into Ø 2.5 mm bosses), or a snap-fit lid.
- Wall ≥ **2 mm**, floor ≥ **2 mm**.
- **Tolerances for FDM printing:** +0.3 mm per side on openings, +0.2 mm on board pockets.
- **No ventilation needed.** Total heat < 1 W, relay coil ≈ 0.35 W.
- Board standoffs ≈ **4–5 mm** high, so the pins under the boards don't touch the floor (ESP32 pins point down ≈ 8.5 mm if it's mounted pins-down. Then use a cradle on its PCB edges instead of standoffs).
- Optional: small engraved labels **"KEYPAD"** and **"DESK BOX"** next to the two RJ45 jacks, and **"5V USB"** next to the USB-C. Plugging the cables in the wrong way round doesn't damage anything, but the desk won't work.

### 5.4 Things that must stay accessible / visible
| What | Why | Required? |
|---|---|---|
| USB-C | Power and firmware upload | **Required**, from outside |
| Both RJ45 jacks including the plug latches | Cables | **Required**, from outside |
| ESP32 BOOT / RST buttons | Recovery if a firmware update fails | Optional pinhole; otherwise open the lid |
| ESP32 power LED, relay LED | Status at a glance | Optional light pipe or thin (0.6 mm) translucent spot |
| Relay screw terminals | Wiring during assembly | Lid open is fine |

---

## 6. Suggested layout (top view, lid removed)

```
            KEYPAD SIDE                                          DESK-BOX SIDE
         ┌──────────────────────────────────────────────────────────────────┐
  RJ45 ══╡ [J2 breakout]     antenna end          [ESP32 board]   USB-C ════╞══ USB-C opening
 opening │                   ← ≥15 mm free →      ══════════════            │
         │   (wire channel along this wall ─────────────────────────)       │
         │                 [level shifter]                                  │
         │                                    [ relay module      ]         │
         │                                    [ terminals → J1    ] [J1    ]╞══ RJ45 opening
         └──────────────────────────────────────────────────────────────────┘
```

The USB-C sits on the **desk-box side**, so the ESP32 lies with its USB end at that wall and its antenna end pointing into the middle of the box, towards the keypad side. The relay goes next to J1 (box side), because its COM terminal connects to the box-side orange wire. Keep the relay **away from the antenna**.

This is a suggestion; any layout that meets [section 5](#5-design-requirements) is fine.

---

## 7. Physical data at a glance (fill in the values the user gives you)

| Item | Approximation | User's value |
|---|---|---|
| ESP32 PCB L × W × thickness | 51.5 × 28.5 × 1.6 mm (30-pin) / 55 × 28 × 1.6 (38-pin) | 30-pin, 51 × 28 mm |
| ESP32 total height (top of module to pin tips) | ≈ 13 mm | ≈ 11 mm: pins 7 mm below, PCB + parts 4 mm above. Pins kept, pointing down |
| ESP32 USB-C position (centre from PCB edge, height above PCB) | centred, ≈ 1.6 mm above PCB | centred; overhangs the PCB edge by 1–1.5 mm |
| ESP32 antenna end (length of unshielded area) | ≈ 6 mm | opposite the USB-C |
| ESP32 mounting holes (Ø, positions) | often none | 4 × Ø 3 mm, one at each corner, hole edge ≈ 1 mm from the PCB edges (centre ≈ 2.5 mm) |
| Level shifter L × W | 15.5 × 13.5 mm | 15 × 12.5 mm, 3 mm tall; pins 7 mm below if fitted (available with or without pins). No holes |
| Relay module L × W × H | 50 × 26 × 19 mm | 42.5 × 16.5 × 18 mm (including solder pin ends underneath, which can't be cut; width corrected from 31 by the user on 2026-12-02). Terminals on one short end; LEDs + 3-pin header on the other, header centred, ≈ 2 mm from the end |
| Relay module holes (Ø, positions) | 2–4 × Ø 3 mm | none |
| RJ45 breakout L × W × H | 36 × 36 × 18 or 20 × 18 × 16 mm | 33 × 24.49 mm PCB (eMAG EMRO-EMA3-I500755474, from the listing's drawing). Shielded jack at one short end, front face ≈ flush with the PCB edge; 8-way 2.54 mm screw terminal at the other end, screws facing up, wire entries facing away from the jack. Height to be measured on arrival |
| RJ45 jack face W × H and its height above that PCB | ≈ 16 × 14 mm | placeholder ≈ 16 × 13.5 mm, sitting on the PCB; measure on arrival |
| RJ45 breakout holes (Ø, positions) | 2 × Ø 3 mm | 2 × ≈ Ø 3 mm, 20.00 mm apart centre to centre, centred across the width (≈ 2.25 mm from the long edges), ≈ 13 mm from the jack end (scaled from the drawing) |
| Dupont connector height | ≈ 14 mm | |
| USB-C cable plug overmould W × H | ≈ 12 × 7 mm | |
| Desk underside: free space at the mounting spot | | |

**User decisions (2026-12-01):**
- Wiring: **soldered wires** everywhere (no dupont headroom needed).
- Level shifter: no-pin version, soldered wires, sits in a floor pocket.
- Lid: **4 × M3 screws into heat-set inserts**.
- Mounting: **2 tabs with Ø 4.5 mm countersunk holes** for wood screws, on the long sides.
- Extras: **engraved labels** ("KEYPAD", "DESK BOX", "5V USB"). No LED window, no BOOT/RST pinhole, no strain-relief slots.

---

## 8. Questions to ask the user before modelling

Ask in small groups rather than all at once, record the answers in the table in [section 7](#7-physical-data-at-a-glance-fill-in-the-values-the-user-gives-you), and confirm the final list with the user before modelling. Offer the approximations as defaults ("typical is 50 × 26 mm, what do you measure?"). Photos from the user (top and side view of each board, and of the mounting spot) help a lot, so ask for them.

**ESP32 board**
1. Is it the 30-pin or 38-pin version? Outer PCB length × width?
2. Total height, from the top of the metal module to the tips of the pins underneath? Are the pins soldered pointing down?
3. Does it have mounting holes? If yes: diameter and position from one corner.
4. Confirm the USB-C is on one short end. How high is the connector above the PCB, and is it centred?
5. Which end is the antenna (the end of the module *without* the metal shield)? Is it the end opposite the USB-C?

**Level shifter**
6. Length × width of the small board? (≈ 15.5 × 13.5 mm)

**Relay module**
7. Length × width × height? (≈ 50 × 26 × 19 mm)
8. Mounting holes: how many, diameter, positions?
9. Which end has the screw terminals, and which end the 3-pin header? Where's the LED?

**RJ45 breakout boards** (most important for the openings)
10. Which model or type: one with screw terminals, or with pin headers? A photo or a link is best.
11. PCB length × width, total height?
12. Size of the jack's front face (width × height), and its height above the PCB?
13. Does the jack stick out over the PCB edge? By how much?
14. Mounting holes: diameter and positions?

**Wiring and assembly**
15. Will the boards be connected with **dupont jumper wires** (needs ~15 mm headroom above every header) or **soldered** wires?
16. How will the case close: screws with heat-set inserts (does the user have M3 inserts?), self-tapping screws, or a snap-fit lid?

**Installation**
17. Where will it be mounted: under the desktop, on the frame, near the control box? Is there metal right next to that spot?
18. Mounting method: wood screws through tabs, double-sided tape, zip ties to the frame?
19. Any maximum size for that spot? Which way should the cables leave (sideways, downwards)?
20. Optional features wanted: LED light pipe or window, BOOT/RST pinhole, engraved labels, cable strain-relief hooks?

**Printing**
21. Which printer and filament (PLA, PETG…)? Any bed-size limits? Preferred wall thickness and tolerance?

---

## 9. Not part of this brief

The firmware, the WiFi API and the mobile app are documented separately (the mobile app has its own copy of the API documentation). Nothing in the enclosure design depends on them.
