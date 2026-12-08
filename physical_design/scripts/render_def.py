# KLayout batch script: render a DEF (any flow stage) to PNG using the sky130 LEFs.
#
#   klayout -b -r render_def.py -rd def=<x.def> -rd out=<x.png> -rd pdk=<.../sky130A> [-rd zoom=x0,y0,x1,y1]
#
# zoom: optional window as fractions of the die (e.g. 0.45,0.45,0.55,0.55 = centre 10 %).
# Adapted from FSM/pnr/scripts/render_def.py (same layer map and colours).
#
# Uses the same LEF/DEF layer map (sky130A.map) and colours (sky130A.lyp) as LibreLane's KLayout steps.
import pya

pdk = pdk        # noqa: F821  (injected with -rd)
tech_dir = f"{pdk}/libs.tech/klayout/tech"
lef_dir = f"{pdk}/libs.ref/sky130_fd_sc_hd"

tech = pya.Technology()
tech.load(f"{tech_dir}/sky130A.lyt")
opt = tech.load_layout_options
cfg = opt.lefdef_config
cfg.map_file = f"{tech_dir}/sky130A.map"
cfg.macro_resolution_mode = 1                 # cell geometry from the LEF abstracts
cfg.read_lef_with_def = False
cfg.produce_cell_outlines = True              # draw each standard cell's boundary
cfg.lef_files = [f"{lef_dir}/techlef/sky130_fd_sc_hd__nom.tlef", f"{lef_dir}/lef/sky130_fd_sc_hd.lef"]

view = pya.LayoutView()
view.set_config("background-color", "#ffffff")
view.set_config("grid-visible", "false")
view.set_config("text-visible", "false")      # labels clutter small layouts
view.load_layout(globals()["def"], opt, f"{tech_dir}/sky130A.lyt")   # "def" is a Python keyword
view.load_layer_props(f"{tech_dir}/sky130A.lyp")

# KLayout does not draw DEF ROWs (the placement sites); add them so floorplans are visible.
import re
cv = view.active_cellview()
ly, top = cv.layout(), cv.layout().top_cell()
text = open(globals()["def"]).read()
dbu_def = int(re.search(r"UNITS DISTANCE MICRONS (\d+)", text).group(1))
scale = 1.0 / (dbu_def * ly.dbu)              # DEF units -> layout database units
rows = re.findall(r"^ROW \S+ (\S+) (-?\d+) (-?\d+) \S+ DO (\d+) BY (\d+) STEP (\d+) (\d+)", text, re.M)
if rows:
    row_h = 2720                              # sky130_fd_sc_hd "unithd" site: 0.46 x 2.72 um
    l_even, l_odd = ly.layer(250, 0), ly.layer(251, 0)
    for k, (site, x, y, nx, ny, sx, sy) in enumerate(rows):
        x, y, nx, sx = int(x), int(y), int(nx), int(sx)
        box = pya.Box(int(x * scale), int(y * scale), int((x + nx * sx) * scale), int((y + row_h) * scale))
        top.shapes(l_even if k % 2 == 0 else l_odd).insert(box)
    for li, color in ((l_even, 0xC8E6C9), (l_odd, 0xE3F2FD)):
        lp = pya.LayerPropertiesNode()
        lp.source = f"{ly.get_info(li).layer}/0@1"
        lp.fill_color = lp.frame_color = color
        lp.dither_pattern = 0
        lp.name = "DEF rows"
        view.insert_layer(view.begin_layers(), lp)
view.add_missing_layers()
view.max_hier()
view.zoom_fit()
z = globals().get("zoom")
if z:
    x0, y0, x1, y1 = (float(v) for v in z.split(","))
    b = top.dbbox()
    view.zoom_box(pya.DBox(b.left + b.width() * x0, b.bottom + b.height() * y0,
                           b.left + b.width() * x1, b.bottom + b.height() * y1))
view.save_image(out, 1600, 1600)     # noqa: F821
print("wrote", out)                   # noqa: F821
