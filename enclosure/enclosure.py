"""Desk bridge enclosure: Fusion 360 build script.

Run it via the Fusion MCP or from Utilities > Scripts and Add-Ins. It deletes and rebuilds
the components "Base", "Lid", "Reference parts" and "Test plate" (hidden) in the active design.
All values are in mm and live in P below: change a value and re-run the script.

Coordinates: X runs along the box (X=0 is the inner face of the KEYPAD end wall,
X=L the inner face of the DESK-BOX end wall), Y across (0..W inner), Z up
(Z=0 is the inner floor, Z=H the top of the base walls). The base mounts with
its floor against the desktop, so the lid faces down when installed.
"""
import adsk.core, adsk.fusion

P = dict(
    # --- shell ---
    L=114.0, W=69.5, H=26.0,          # inner cavity (H raised 23 -> 26 on 2026-12-03)
    wall=2.5, floor=2.5, lid_t=2.5,
    corner_r=3.0,                     # outer vertical edge radius
    clr=0.3,                          # clearance per side on openings
    pcb_clr=0.2,                      # clearance around boards
    edge_gap=5.5,                     # board distance from the long walls (clears the corner bosses)
    # --- lid screws: M4 x 24 mm. Ø4.0 holes in the corner bosses (printed slightly undersize,
    #     the M4 threads itself in; the user tested the fit), running down to 3 mm above the
    #     inner floor (depth = H - 3). Lid holes Ø4.4 = M4 clearance ---
    boss_off=1.5, boss_d=7.6, insert_d=4.0, insert_depth=23.0, lid_screw_d=4.4,
    lip_h=2.0, lip_w=1.5, lip_clr=0.3,
    # --- RJ45 breakout (eMAG EMRO-EMA3-I500755474) ---
    rj_L=33.0, rj_W=24.49, pcb_t=1.6,
    rj_hole_x=13.0, rj_hole_sp=20.0,  # hole distance from jack end, hole spacing
    rj_standoff=4.0, rj_pilot=2.5,    # M3 self-tapping
    rj_post_x=6.0, rj_post_y=6.0,     # rectangular screw posts at the 2 holes
    rj_ledge=4.0,                     # full-width seat ledges under both short ends of the board
    rj_frame_h=7.0,                   # wrap-around frame side walls (PCB top is at 5.6)
    rj_tab_dy=8.1, rj_tab_x=2.6,      # relief pockets in the jack-end ledge for the jack's shield-tab
    rj_tab_w=3.4, rj_tab_depth=2.5,   #   solder joints (offset from board centre, start from jack edge)
    jack_w=16.0, jack_h=13.5, jack_d=21.0,
    rib_t=2.0,                        # back wall of the frame (takes the plug-in force), PCB-top high
    # --- ESP32 30-pin ---
    esp_L=51.0, esp_W=28.0, esp_top=4.0,  # esp_top = PCB + parts above the PCB bottom
    esp_hole=2.5, esp_standoff=12.0, esp_pilot=2.2,  # M2.5 screws in all 4 posts
    esp_post_x=6.0, esp_post_y=7.0,   # rectangular posts (prints better than round on the Ender)
    usb_w=12.6, usb_h=7.6, usb_r=2.5, usb_above_pcb=1.6,
    # --- relay module ---
    rl_L=42.5, rl_W=16.5, rl_H=18.0, rl_x0=3.0,
    rl_ledge=2.5, rl_frame_h=6.0, frame_t=1.2, rl_pad=4.0,
    # --- level shifter (no pins, soldered) ---
    ls_L=15.0, ls_W=12.5, ls_x0=52.0, ls_y0=8.0, ls_clip_h=5.0, ls_clip_len=4.0,
    # --- zip-tie anchors on the floor (x, y); removed at the user's request 2026-12-03 ---
    anchors=(),
    # --- mounting tabs (flush with the floor) ---
    tab_out=16.0, tab_w=16.0, tab_t=4.0, tab_hole=4.5, tab_csk=9.0,
    tab_front_x=79.0, tab_back_x=35.0,
    # --- engraved labels ---
    txt_h=3.5, txt_depth=0.6,
)


def run(_context: str):
    app = adsk.core.Application.get()
    design = adsk.fusion.Design.cast(app.activeProduct)
    root = design.rootComponent
    tb = adsk.fusion.TemporaryBRepManager.get()
    UNION = adsk.fusion.BooleanTypes.UnionBooleanType
    DIFF = adsk.fusion.BooleanTypes.DifferenceBooleanType
    p = P

    # ---------- helpers (mm in, cm to the API) ----------
    def pt(x, y, z):
        return adsk.core.Point3D.create(x / 10, y / 10, z / 10)

    def box(x0, y0, z0, x1, y1, z1):
        x0, x1 = sorted((x0, x1)); y0, y1 = sorted((y0, y1)); z0, z1 = sorted((z0, z1))
        obb = adsk.core.OrientedBoundingBox3D.create(
            pt((x0 + x1) / 2, (y0 + y1) / 2, (z0 + z1) / 2),
            adsk.core.Vector3D.create(1, 0, 0), adsk.core.Vector3D.create(0, 1, 0),
            (x1 - x0) / 10, (y1 - y0) / 10, (z1 - z0) / 10)
        return tb.createBox(obb)

    def cyl(a, b, d0, d1=None):
        return tb.createCylinderOrCone(pt(*a), d0 / 20, pt(*b), (d0 if d1 is None else d1) / 20)

    def zcyl(x, y, z0, z1, d, d1=None):
        return cyl((x, y, z0), (x, y, z1), d, d1)

    def add(a, b):
        tb.booleanOperation(a, b, UNION)
        return a

    def sub(a, b):
        tb.booleanOperation(a, b, DIFF)
        return a

    def rbox(x0, y0, z0, x1, y1, z1, r):
        b = box(x0 + r, y0, z0, x1 - r, y1, z1)
        add(b, box(x0, y0 + r, z0, x1, y1 - r, z1))
        for cx in (x0 + r, x1 - r):
            for cy in (y0 + r, y1 - r):
                add(b, zcyl(cx, cy, z0, z1, 2 * r))
        return b

    def rect_x(x0, x1, yc, zc, w, h, r):
        """Prism along X with a rounded w x h cross-section."""
        b = box(x0, yc - w / 2 + r, zc - h / 2, x1, yc + w / 2 - r, zc + h / 2)
        add(b, box(x0, yc - w / 2, zc - h / 2 + r, x1, yc + w / 2, zc + h / 2 - r))
        for dy in (-1, 1):
            for dz in (-1, 1):
                cy, cz = yc + dy * (w / 2 - r), zc + dz * (h / 2 - r)
                add(b, cyl((x0, cy, cz), (x1, cy, cz), 2 * r))
        return b

    # ---------- remove a previous build ----------
    for name in ("Base", "Lid", "Reference parts", "Test plate"):
        for i in range(root.occurrences.count - 1, -1, -1):
            occ = root.occurrences.item(i)
            if occ.component.name == name:
                occ.deleteMe()

    L, W, H, w, fl = p["L"], p["W"], p["H"], p["wall"], p["floor"]
    c = p["pcb_clr"]

    # ---------- derived layout ----------
    # J2 (keypad side, X=0) and J1 (desk-box side, X=L) share the front row (low Y)
    j2 = dict(x0=c, x1=c + p["rj_L"], y0=p["edge_gap"], y1=p["edge_gap"] + p["rj_W"])
    j1 = dict(x0=L - c - p["rj_L"], x1=L - c, y0=j2["y0"], y1=j2["y1"])
    for j in (j2, j1):
        j["yc"] = (j["y0"] + j["y1"]) / 2
    pcb_top_rj = p["rj_standoff"] + p["pcb_t"]
    # ESP32: back row, USB end at the desk-box wall, antenna end pointing to the middle
    esp = dict(x1=L - c, x0=L - c - p["esp_L"], y1=W - p["edge_gap"], y0=W - p["edge_gap"] - p["esp_W"])
    esp["yc"] = (esp["y0"] + esp["y1"]) / 2
    usb_zc = p["esp_standoff"] + p["pcb_t"] + p["usb_above_pcb"]
    # relay: back row, keypad end; screw terminals face +X (towards J1)
    rl = dict(x0=p["rl_x0"], x1=p["rl_x0"] + p["rl_L"], y1=W - p["edge_gap"], y0=W - p["edge_gap"] - p["rl_W"])
    ls = dict(x0=p["ls_x0"], x1=p["ls_x0"] + p["ls_L"], y0=p["ls_y0"], y1=p["ls_y0"] + p["ls_W"])
    bo = p["boss_off"]
    bosses = [(bo, bo), (L - bo, bo), (bo, W - bo), (L - bo, W - bo)]

    # =====================================================================
    # BASE
    # =====================================================================
    base = rbox(-w, -w, -fl, L + w, W + w, H, p["corner_r"])
    sub(base, box(0, 0, 0, L, W, H + 1))
    cuts = []

    # corner bosses for M3 heat-set inserts
    for (x, y) in bosses:
        add(base, zcyl(x, y, -0.01, H, p["boss_d"]))
        cuts.append(zcyl(x, y, H - p["insert_depth"], H + 1, p["insert_d"]))

    # RJ45 boards: wrap-around frame, seat ledges under both short ends, rectangular screw posts
    ft = p["frame_t"]
    sb = p["rj_standoff"]
    for j, s in ((j2, +1), (j1, -1)):
        # s = +1: jack end at low X (J2); s = -1: jack end at high X (J1)
        jack_edge = j["x0"] if s > 0 else j["x1"]
        back_edge = j["x1"] if s > 0 else j["x0"]
        wall_face = 0.0 if s > 0 else L
        # screw posts
        hx = jack_edge + s * p["rj_hole_x"]
        qx, qy = p["rj_post_x"] / 2, p["rj_post_y"] / 2
        for hy in (j["yc"] - p["rj_hole_sp"] / 2, j["yc"] + p["rj_hole_sp"] / 2):
            add(base, box(hx - qx, hy - qy, -0.01, hx + qx, hy + qy, sb))
            cuts.append(zcyl(hx, hy, -1.0, sb + 1, p["rj_pilot"]))
        # seat ledges, full board width, reaching rj_ledge under each short end
        add(base, box(wall_face, j["y0"], -0.01, jack_edge + s * p["rj_ledge"], j["y1"], sb))
        add(base, box(back_edge - s * p["rj_ledge"], j["y0"], -0.01, back_edge, j["y1"], sb))
        # relief pockets in the jack-end ledge for the shield-tab solder joints
        for ty in (j["yc"] - p["rj_tab_dy"], j["yc"] + p["rj_tab_dy"]):
            cuts.append(box(jack_edge + s * p["rj_tab_x"], ty - p["rj_tab_w"] / 2, sb - p["rj_tab_depth"],
                            jack_edge + s * (p["rj_ledge"] + 0.5), ty + p["rj_tab_w"] / 2, sb + 1))
        # frame: side walls from the end wall to behind the board, back wall only PCB-top high
        # so the screw terminals (wires leave towards the middle) stay reachable
        bx = back_edge + s * (c + p["rib_t"])
        for (ya, yb) in ((j["y0"] - c - ft, j["y0"] - c), (j["y1"] + c, j["y1"] + c + ft)):
            add(base, box(wall_face, ya, -0.01, bx, yb, p["rj_frame_h"]))
        add(base, box(back_edge + s * c, j["y0"] - c - ft, -0.01, bx, j["y1"] + c + ft, pcb_top_rj))
        # jack opening through the end wall
        xa, xb = (-w - 1, 0.5) if s > 0 else (L - 0.5, L + w + 1)
        cuts.append(box(xa, j["yc"] - p["jack_w"] / 2 - p["clr"], pcb_top_rj - p["clr"],
                        xb, j["yc"] + p["jack_w"] / 2 + p["clr"], pcb_top_rj + p["jack_h"] + p["clr"]))

    # ESP32 posts: rectangular, an M2.5 pilot hole in each of the 4
    px, py_ = p["esp_post_x"] / 2, p["esp_post_y"] / 2
    for hy in (esp["y0"] + p["esp_hole"], esp["y1"] - p["esp_hole"]):
        for hx in (esp["x1"] - p["esp_hole"], esp["x0"] + p["esp_hole"]):
            add(base, box(hx - px, hy - py_, -0.01, hx + px, hy + py_, p["esp_standoff"]))
            cuts.append(zcyl(hx, hy, p["esp_standoff"] - 8, p["esp_standoff"] + 1, p["esp_pilot"]))
    # USB-C opening, sized for the cable overmould
    cuts.append(rect_x(L - 0.5, L + w + 1, esp["yc"], usb_zc, p["usb_w"], p["usb_h"], p["usb_r"]))

    # relay cradle: frame open at the terminal end + corner ledges
    ix0, iy0, ix1, iy1 = rl["x0"] - c, rl["y0"] - c, rl["x1"] + c, rl["y1"] + c
    ft = p["frame_t"]
    frame = box(ix0 - ft, iy0 - ft, -0.01, ix1 + ft, iy1 + ft, p["rl_frame_h"])
    sub(frame, box(ix0, iy0, -1, ix1, iy1, p["rl_frame_h"] + 1))
    sub(frame, box(ix1 - 0.01, iy0 + 3, -1, ix1 + ft + 1, iy1 - 3, p["rl_frame_h"] + 1))
    add(base, frame)
    pd = p["rl_pad"]
    for (x, y) in ((ix0, iy0), (ix1 - pd, iy0), (ix0, iy1 - pd), (ix1 - pd, iy1 - pd)):
        add(base, box(x, y, -0.01, x + pd, y + pd, p["rl_ledge"]))

    # level shifter: 4 L-shaped corner clips
    cl, ch = p["ls_clip_len"], p["ls_clip_h"]
    lx0, ly0, lx1, ly1 = ls["x0"] - c, ls["y0"] - c, ls["x1"] + c, ls["y1"] + c
    for (x, sx) in ((lx0, -1), (lx1, 1)):
        for (y, sy) in ((ly0, -1), (ly1, 1)):
            add(base, box(x, y, -0.01, x + sx * ft, y - sy * cl, ch))
            add(base, box(x + sx * ft, y, -0.01, x - sx * cl, y + sy * ft, ch))

    # zip-tie anchors (tunnel along Y at floor level)
    for (ax, ay) in p["anchors"]:
        add(base, box(ax - 3, ay - 2, -0.01, ax + 3, ay + 2, 3.5))
        cuts.append(box(ax - 1.75, ay - 3, 0, ax + 1.75, ay + 3, 1.8))

    # mounting tabs on the long sides, flush with the floor, countersunk from the room side
    zt0, zt1 = -fl, -fl + p["tab_t"]
    r_tab = p["tab_w"] / 2
    for (tx, side) in ((p["tab_front_x"], -1), (p["tab_back_x"], 1)):
        face = -w if side < 0 else W + w
        hole_y = face + side * (p["tab_out"] - r_tab)
        tab = box(tx - r_tab, face - side * 1.0, zt0, tx + r_tab, hole_y, zt1)
        add(tab, zcyl(tx, hole_y, zt0, zt1, p["tab_w"]))
        add(base, tab)
        cuts.append(zcyl(tx, hole_y, zt0 - 1, zt1 + 1, p["tab_hole"]))
        csk_depth = (p["tab_csk"] - p["tab_hole"]) / 2
        cuts.append(zcyl(tx, hole_y, zt1 - csk_depth, zt1 + 0.01, p["tab_hole"], p["tab_csk"]))
        cuts.append(zcyl(tx, hole_y, zt1, zt1 + 30, p["tab_csk"]))  # screwdriver clearance

    for cut in cuts:
        sub(base, cut)

    # =====================================================================
    # LID
    # =====================================================================
    lid = rbox(-w, -w, H, L + w, W + w, H + p["lid_t"], p["corner_r"])
    lc, lw = p["lip_clr"], p["lip_w"]
    lip = box(lc, lc, H - p["lip_h"], L - lc, W - lc, H + 0.01)
    sub(lip, box(lc + lw, lc + lw, H - p["lip_h"] - 1, L - lc - lw, W - lc - lw, H + 1))
    for (x, y) in bosses:
        sub(lip, zcyl(x, y, H - p["lip_h"] - 1, H + 1, p["boss_d"] + 2 * lc))
    add(lid, lip)
    for (x, y) in bosses:
        sub(lid, zcyl(x, y, H - 5, H + p["lid_t"] + 1, p["lid_screw_d"]))

    # =====================================================================
    # REFERENCE PARTS (see-through stand-ins, not for printing)
    # =====================================================================
    refs = {}
    s = p["esp_standoff"]
    e = box(esp["x0"], esp["y0"], s, esp["x1"], esp["y1"], s + p["pcb_t"])
    add(e, box(esp["x0"] + 1, esp["yc"] - 9, s + p["pcb_t"], esp["x0"] + 26.5, esp["yc"] + 9, s + p["esp_top"]))
    add(e, box(esp["x1"] - 7.5, esp["yc"] - 4.5, s + p["pcb_t"], esp["x1"] + 1.3, esp["yc"] + 4.5, s + p["pcb_t"] + 3.2))
    exc = (esp["x0"] + esp["x1"]) / 2
    for py in (esp["y0"] + 1.3, esp["y1"] - 1.3):      # 15 pins x 2.54 mm, centred
        add(e, box(exc - 19.05, py - 0.5, s - 7, exc + 19.05, py + 0.5, s))
    for hy in (esp["y0"] + p["esp_hole"], esp["y1"] - p["esp_hole"]):
        for hx in (esp["x0"] + p["esp_hole"], esp["x1"] - p["esp_hole"]):
            sub(e, zcyl(hx, hy, s - 1, s + p["pcb_t"] + 1, 3.0))
    refs["ESP32"] = e
    for name, j, sgn in (("RJ45 J2 keypad", j2, 1), ("RJ45 J1 desk box", j1, -1)):
        b = box(j["x0"], j["y0"], p["rj_standoff"], j["x1"], j["y1"], pcb_top_rj)
        jx0 = j["x0"] if sgn > 0 else j["x1"] - p["jack_d"]
        add(b, box(jx0, j["yc"] - p["jack_w"] / 2, pcb_top_rj, jx0 + p["jack_d"], j["yc"] + p["jack_w"] / 2, pcb_top_rj + p["jack_h"]))
        tx0 = j["x1"] - 8 if sgn > 0 else j["x0"]
        add(b, box(tx0, j["yc"] - 10.2, pcb_top_rj, tx0 + 8, j["yc"] + 10.2, pcb_top_rj + 10))
        refs[name] = b
    r = box(rl["x0"], rl["y0"], p["rl_ledge"], rl["x1"], rl["y1"], p["rl_ledge"] + p["pcb_t"])
    rly = (rl["y0"] + rl["y1"]) / 2
    rbw = min(15.5, p["rl_W"] - 1.0) / 2                 # blue relay body, ~19 x 15.5 mm
    add(r, box(rl["x0"] + 12, rly - rbw, p["rl_ledge"] + p["pcb_t"], rl["x0"] + 31, rly + rbw, p["rl_ledge"] + p["rl_H"] - 2))
    refs["Relay"] = r
    refs["Level shifter"] = box(ls["x0"], ls["y0"], 0, ls["x1"], ls["y1"], 3)

    # =====================================================================
    # write bodies into components
    # =====================================================================
    def make_comp(name, bodies):
        occ = root.occurrences.addNewComponent(adsk.core.Matrix3D.create())
        comp = occ.component
        comp.name = name
        bf = comp.features.baseFeatures.add()
        bf.startEdit()
        for bname, body in bodies:
            nb = comp.bRepBodies.add(body, bf)
            nb.name = bname
        bf.finishEdit()
        return occ, comp

    # test plate: floor + internal features only (no walls, tabs, labels or corner bosses)
    tp = tb.copy(base)
    tb.booleanOperation(tp, box(0, 0, -fl, L, W, H), adsk.fusion.BooleanTypes.IntersectionBooleanType)
    for (x, y) in bosses:
        sub(tp, zcyl(x, y, 0, H + 1, p["boss_d"] + 0.4))

    base_occ, base_comp = make_comp("Base", [("Base", base)])
    tp_occ, _ = make_comp("Test plate", [("Test plate", tp)])
    tp_occ.isLightBulbOn = False
    make_comp("Lid", [("Lid", lid)])
    ref_occ, ref_comp = make_comp("Reference parts", list(refs.items()))
    for i in range(ref_comp.bRepBodies.count):
        ref_comp.bRepBodies.item(i).opacity = 0.45

    # =====================================================================
    # engraved labels (read correctly when installed: base up, lid down)
    # =====================================================================
    base_body = base_comp.bRepBodies.item(0)

    def engrave(text, x_face, yc, zc, length, y_dir, hflip=False, vflip=False):
        pi = base_comp.constructionPlanes.createInput()
        pi.setByOffset(base_comp.yZConstructionPlane, adsk.core.ValueInput.createByReal(x_face / 10))
        plane = base_comp.constructionPlanes.add(pi)
        plane.isLightBulbOn = False
        sk = base_comp.sketches.add(plane)
        sk.name = "Label " + text
        a = sk.modelToSketchSpace(pt(x_face, yc - y_dir * length / 2, zc))
        b = sk.modelToSketchSpace(pt(x_face, yc + y_dir * length / 2, zc))
        line = sk.sketchCurves.sketchLines.addByTwoPoints(a, b)
        line.isConstruction = True
        ti = sk.sketchTexts.createInput2(text, p["txt_h"] / 10)
        ti.setAsAlongPath(line, True, adsk.core.HorizontalAlignments.CenterHorizontalAlignment, 0)
        ti.isHorizontalFlip = hflip
        ti.isVerticalFlip = vflip
        st = sk.sketchTexts.add(ti)
        ei = base_comp.features.extrudeFeatures.createInput(st, adsk.fusion.FeatureOperations.CutFeatureOperation)
        ei.setSymmetricExtent(adsk.core.ValueInput.createByReal(2 * p["txt_depth"] / 10), True)
        ei.participantBodies = [base_body]
        ext = base_comp.features.extrudeFeatures.add(ei)
        ext.name = "Engrave " + text
        return sk

    lbl_z = -fl + (fl + pcb_top_rj - p["clr"]) / 2      # band below the jack openings
    engrave("KEYPAD", -w, (j2["y1"] + W) / 2 + 3, (pcb_top_rj + p["jack_h"]) / 2, 30, -1, vflip=True)
    engrave("DESK BOX", L + w, j1["yc"], lbl_z, 30, +1, hflip=True, vflip=True)
    engrave("5V USB", L + w, esp["yc"], lbl_z, 24, +1, hflip=True, vflip=True)

    # ---------- report ----------
    ant_x = esp["x0"]
    print("Outer size: %.1f x %.1f x %.1f mm" % (L + 2 * w, W + 2 * w, H + fl + p["lid_t"]))
    print("Antenna end at X=%.1f; relay frame ends at X=%.1f -> gap %.1f mm" % (ant_x, ix1 + ft, ant_x - (ix1 + ft)))
    print("J2 terminals end X=%.1f -> gap to antenna %.1f mm" % (j2["x1"], ant_x - j2["x1"]))
    print("Antenna Y from %.1f; front-row boards end Y=%.1f, level shifter Y=%.1f" % (esp["y0"], j2["y1"], ly1 + ft))
    print("USB-C centre Z=%.1f above floor; jack openings Z %.1f..%.1f" % (usb_zc, pcb_top_rj - p["clr"], pcb_top_rj + p["jack_h"] + p["clr"]))
