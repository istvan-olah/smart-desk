# Enclosure: handover

Status as of 2026-12-01. The first complete model exists. A floor-only test plate is exported for a test print. Nothing has been printed or physically verified yet.

## Read this first
- **`DESIGN_BRIEF.md` is the requirements document.** It's the original README from the Fusion work folder. Section 7 is the table of measurements, and its "User's value" column holds what the user actually measured. Below that table is a list of the user's decisions. Update that table whenever new measurements come in.
- **`enclosure.py` is the single source of truth for the geometry.** The model in Fusion isn't edited by hand. Change a value in the `P` dict at the top of the script, then re-run it. The script deletes the components `Base`, `Lid` and `Reference parts` and rebuilds them. It uses Fusion's `TemporaryBRepManager` and puts each result in a base feature, so the timeline has no parametric history apart from the label engravings.
- **How the script is run:** through the Fusion MCP server (`http://127.0.0.1:27182/mcp`, registered in Claude Code as `fusion`, tool `fusion_mcp_execute` with `featureType: "script"`). The loader below runs the file straight from disk:
  ```python
  import adsk.core
  def run(_context: str):
      path = r'<repo>\enclosure\enclosure.py'
      ns = {'__name__': 'enclosure'}
      with open(path, encoding='utf-8') as f:
          exec(compile(f.read(), path, 'exec'), ns)
      ns['run'](_context)
  ```
  Fusion's own Utilities → Scripts and Add-Ins also works. The Fusion document is called **"Smart desk"**. It has **not been saved to the cloud**: the user hasn't asked for that, so ask before saving.
- **Fusion MCP gotchas:**
  - If a script raises an exception, Fusion rolls back everything that script did.
  - Export STL from the **occurrence proxy** (`occ.bRepBodies.item(0)`). With the component's own body, the export silently writes no file.
  - In the Fusion API, lengths are in **cm**. The script takes mm and divides by 10 in its helpers.
- **The user is using PLA only.** They explicitly said not to plan for ABS or any other material.

## What the case is
It's a box that hangs **upside-down under the desktop**: the base floor is screwed to the desk and the lid faces down. Outer size is **119 × 74.5 × 28 mm**. The inner cavity is 114 × 69.5 × 23 mm, with 2.5 mm walls, floor and lid.

Coordinates in the script: X runs along the box, with X=0 at the inner face of the **KEYPAD** end wall and X=L at the inner face of the **DESK BOX** end wall. Y runs across the box. Z=0 is the inner floor.

```
 top view, lid off
 KEYPAD END (X=0)                                              DESK-BOX END (X=114)
 ┌──────────────────────────────────────────────────────────────────────┐
 │[RELAY 42.5×16.5 in frame]terminals→   keep-out   ((antenna)[ ESP32 ]USB╞ USB-C
 │                                                                      │
 ╡[J2 RJ45]   anchor  [level shifter]  anchor                 [J1 RJ45]╞ RJ45
 └──────────────────────────────────────────────────────────────────────┘
   back row = high Y,  front row = low Y
```

**The relay was deliberately moved next to J2 (keypad end), away from J1 where the brief suggests it.** At J1 it would sit beside the ESP32's antenna and break the 15 mm keep-out rule. It now sits 15.9 mm from the antenna, and the J2 terminals are 29.6 mm away. The user approved this layout.

Features in the **Base**:
- **Lid fixing:** four corner bosses, Ø 7.6 mm, with Ø 4.0 × 6 mm holes for M3 heat-set inserts.
- **RJ45 boards (J1, J2):**
  - Each sits on 2 posts, 4 mm tall and Ø 5.5 mm, with Ø 2.5 mm pilot holes for M3 self-tapping screws.
  - Two ribs behind each board's back edge take the force of plugging in.
  - The jack openings are 16.6 × 14.1 mm, through the end walls.
- **ESP32:**
  - It sits on 4 **rectangular** posts, 6 (X) × 7 (Y) mm and 12 mm tall, so the 7 mm pins underneath hang free.
    - The posts were made rectangular on 2026-12-02 because the user's Ender 3 printed the earlier small round Ø 5 mm posts poorly.
    - Prefer square or rectangular shapes for small features on this printer.
    - The test plate removes a Ø 8 mm column around each corner boss, which takes a small notch out of the post nearest the boss at the USB end. On the real base, that post merges into the boss instead.
  - At the USB end, the posts have Ø 2.2 mm pilot holes for M2.5 screws.
  - At the antenna end, the posts end in **round Ø 2.6 mm plastic pegs**, so there's no metal near the antenna. The user asked to keep the pegs round; only the posts are rectangular.
  - The USB-C opening is 12.6 × 7.6 mm with R2.5 corners, sized for a cable plug. Its centre is 15.2 mm above the floor.
- **Relay:**
  - It sits in a frame, 6 mm tall, that is open at the screw-terminal end.
  - Four 4 × 4 mm corner ledges, 2.5 mm tall, hold the relay PCB up so its solder pins hang free.
- **Level shifter:** four L-shaped corner brackets, 3 mm tall. It's meant to be held with hot glue.
- **Wiring:** two zip-tie anchors on the floor, at X=40 and X=72. They keep the wire run between J1 and J2 flat on the floor and away from the antenna.
- **Mounting tabs:** two of them, flush with the floor, staggered on the long sides at X=79 and X=35. Each has a Ø 4.5 mm hole with a Ø 9 mm countersink for wood screws.
- **Labels:** "KEYPAD", "DESK BOX" and "5V USB" are engraved 0.6 mm deep. They're rotated so they read correctly **when installed upside-down**, which means they look upside-down in the model.

The **Lid** is a plate with a 2 mm locating lip, notched around the bosses, and Ø 3.4 mm screw holes.

**Reference parts** are see-through stand-ins for the boards. They're only for visual and interference checks, never for printing. An interference check on the current model shows **0 collisions**.

## Dimensions
Measured by the user, or taken from the product listing:
| Part | Value | Source |
|---|---|---|
| ESP32 (30-pin, USB-C) | PCB 51 × 28 mm. Pins 7 mm below the PCB; PCB plus parts 4 mm high (≈11 mm in total). The USB-C is centred and overhangs the PCB edge by 1–1.5 mm. The antenna is at the end opposite the USB. 4 × Ø 3 mm holes at the corners, with the hole edge ≈1 mm from the PCB edge, so the centres are taken as 2.5 mm in. | user |
| Level shifter | 15 × 12.5 × 3 mm. The no-pin version is used, with soldered wires. No holes. | user |
| Relay module | 42.5 × 16.5 × 18 mm (the width was corrected from 31 mm by the user on 2026-12-02), including the solder pins underneath, which can't be cut. No holes. Screw terminals at one short end; LEDs and a 3-pin header at the other, with the header centred about 2 mm from the edge. | user |
| RJ45 breakout | PCB 24.49 × 33 mm. 2 holes 20.00 mm apart, centred across the width. 8-way 2.54 mm screw terminal at the end opposite the jack. Product: eMAG EMRO-EMA3-I500755474. | dimensioned drawing in the listing |

**Still assumed. Measure these when the RJ45 boards arrive; they're ordered but haven't arrived:**
- RJ45 jack front face: `jack_w` 16 × `jack_h` 13.5 mm, assumed to sit directly on the PCB, with its front flush with the PCB edge.
- RJ45 hole distance from the jack end: `rj_hole_x` 13 mm. This was **scaled from a photo**.
- RJ45 hole diameter: about 3 mm. Total board height and the terminal block's height are unknown.
- RJ45 standoff: 4 mm, assuming the through-hole pins under the board are no more than about 3 mm long.
- ESP32 USB-C height: `usb_above_pcb` 1.6 mm, the typical value.
- Relay pins: assumed to stick out less than 2.5 mm below its PCB and to keep clear of the corners (`rl_ledge`).
- Fasteners: M2.5 for the ESP32, M3 self-tapping screws for the RJ45 boards, M3 heat-set inserts with a 4.0 mm hole. The user hasn't confirmed which screws and inserts they have.
- Desk mounting spot: not yet asked whether there's metal nearby or any size limit there.

## User decisions
- Wiring: soldered everywhere, no dupont jumpers, so the case needs no extra headroom.
- Lid: 4 × M3 screws into heat-set inserts.
- Mounting: 2 tabs on the long sides, for wood screws.
- Extras: engraved labels only. They didn't want an LED window, a BOOT/RST pinhole or strain-relief slots.
- Printer: Ender 3 Pro, PLA.

## Files
| File | What it is |
|---|---|
| `enclosure.py` | The generator script. All dimensions are in `P`. |
| `DESIGN_BRIEF.md` | Requirements, the measurement table (section 7) and the user's decisions |
| `base.stl` | Base, ready to print. Binary, mm, oriented floor-down. |
| `lid.stl` | Lid, ready to print. Binary, mm, 119 × 74.5 × 4.5 mm (2.5 mm plate + 2 mm lip). **Already flipped**: flat outer face on the bed, lip up. |
| `test_plate.stl` | **Test print**: the base cut down to its floor and internal features. No walls, tabs, labels or corner bosses. Size 114 × 69.5 × 18.6 mm. Used to test-fit the boards. |
| `smart_desk_enclosure.f3d` | Fusion archive of the whole design: Base, Lid, Reference parts and Test plate |

`lid.stl` was exported in print orientation. The script did this in four steps:
1. Add a temporary occurrence of the `Lid` component, rotated 180° about X.
2. Translate it up by the lid's top Z (25.5 mm), so the flat face lands on Z=0.
3. Export that occurrence's body proxy.
4. Delete the temporary occurrence.

The lid's geometry doesn't depend on the relay, so `lid.stl` didn't need re-exporting after the relay width change on 2026-12-02.

Since 2026-12-02, `enclosure.py` also builds the **Test plate** component, hidden by default. It's the Base with walls, tabs, labels and corner bosses removed. The script itself doesn't export STLs. After running it, export these occurrence body proxies:
- `Base` → `base.stl`
- `Test plate` → `test_plate.stl`
- `Lid` → `lid.stl`, with the flip described above

Then export the `.f3d` archive.

## Printing
Printer: Ender 3 Pro, PLA. The parts fit its 220 × 220 mm bed easily.
- Base: floor down, no supports; only the openings bridge.
- Lid: `lid.stl` is already oriented flat side down. It needs no supports.
  - The lip sits 0.3 mm inside the walls and is notched around the 4 corner bosses.
  - The screw holes are Ø 3.4 mm clearance holes for M3 screws (about 10 mm long into the 6 mm inserts). They aren't countersunk, so the screw heads stand proud of the lid.
- Suggested settings, which the user hasn't stated: 0.2 mm layers, 3 perimeters (the walls are 2.5 mm), 20–30 % infill.
- Clearances: 0.3 mm per side on openings and 0.2 mm around boards (`clr`, `pcb_clr`). These haven't been tuned on the user's printer. The test print is meant to validate them.

## Open questions and next steps
1. **The user prints `test_plate.stl` and test-fits the ESP32, relay and level shifter.** Then adjust:
   - post and peg positions (`esp_hole`)
   - the relay frame and its ledges (`rl_*`)
   - the brackets' clearance (`pcb_clr`)
2. **When the RJ45 boards arrive, measure them:**
   - the jack face, width × height
   - how far the jack sits above the PCB
   - the hole position and diameter
   - the total height and the terminal block's height

   Update `jack_w`, `jack_h`, `rj_hole_x`, `rj_standoff` and the table in `DESIGN_BRIEF.md`. Check that the jack top plus clearance still fits under the lid (inner height `H` = 23).
3. Optionally, print the two end walls as their own test piece to check the jack and USB-C openings. This was offered to the user but not made yet.
4. Ask about the desk mounting spot: is there metal nearby, and is there a size limit? Also confirm the screw and insert sizes the user has.
5. ~~Export `lid.stl`~~ Done 2026-12-01. Re-export `base.stl`, `lid.stl` and `test_plate.stl` after any change to the geometry.
6. Retention: the relay and level shifter rely on hot glue. If the user wants no glue, add a lid post that presses down on the relay's blue body. Its position on the relay PCB still needs measuring.
