# (adapted from FSM/pnr/scripts/render_gds.py)
# KLayout batch script: render PNG views of a GDS, one per layer group.
#
#   klayout -b -r render_gds.py -rd gds=<file.gds> -rd lyp=<sky130A.lyp> -rd out=<dir>
#
# sky130 GDS layer numbers (layer/datatype): drawing = /20, via/contact = /44,
# pins = /16, labels = /5
import os
import pya

SKY130 = {
    "nwell": 64, "diff": 65, "poly": 66, "li1": 67,
    "met1": 68, "met2": 69, "met3": 70, "met4": 71, "met5": 72,
}
BOUNDARY = (235, 4)   # prBoundary: outline of each cell / the die

# name -> (set of GDS layer numbers to show, zoom box as fraction of die or None)
VIEWS = {
    "1_full_chip":      (None, None),                                   # everything
    "2_transistors":    ({64, 65, 66, 67}, None),                       # nwell, diff, poly, li1
    "3_signal_routing": ({68, 69, 70}, None),                           # met1-met3 + vias
    "4_power_grid":     ({68, 71, 72}, None),                           # met1 rails, met4/met5 straps
    "5_zoom_center":    (None, (0.45, 0.45, 0.55, 0.55)),               # all layers, middle 10%
    "6_zoom_cells":     ({64, 65, 66, 67, 68}, (0.49, 0.49, 0.51, 0.51)),  # transistors+met1, 2 %
}

gds, lyp, out = gds, lyp, out  # noqa: F821  (injected with -rd)
os.makedirs(out, exist_ok=True)

for name, (layers, zoom) in VIEWS.items():
    view = pya.LayoutView()
    view.set_config("background-color", "#ffffff")
    view.set_config("grid-visible", "false")
    view.set_config("text-visible", "false")     # thousands of net labels hide the layout
    view.load_layout(gds)
    view.load_layer_props(lyp)
    view.max_hier()                       # show inside every cell, down to transistors

    it = view.begin_layers()
    while not it.at_end():
        lp = it.current()
        src = (lp.source_layer, lp.source_datatype)
        # only real mask geometry: drawing (datatype 20), contacts/vias (44) and the die boundary.
        # Marker layers (area ids, pin/label purposes, Magic's own layers) would cover the die.
        shown = SKY130.values() if layers is None else layers
        lp.visible = src == BOUNDARY or (lp.source_layer in shown and lp.source_datatype in (20, 44)) \
            or (lp.source_layer in (67, 68, 69, 70, 71) and lp.source_datatype == 44 and layers is None)
        it.current().visible = lp.visible
        it.next()

    box = view.active_cellview().layout().top_cell().dbbox()
    if zoom:
        x0, y0, x1, y1 = zoom
        box = pya.DBox(box.left + box.width() * x0, box.bottom + box.height() * y0,
                       box.left + box.width() * x1, box.bottom + box.height() * y1)
    view.zoom_box(box.enlarged(box.width() * 0.03, box.height() * 0.03))

    path = os.path.join(out, name + ".png")
    view.save_image(path, 1600, 1600)
    print("wrote", path)
