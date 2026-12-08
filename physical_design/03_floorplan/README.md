# Stage 3: Floorplanning

**Input:** synthesized netlist (stage 2) + `config.json` + `pin_order.cfg`.
**Output:** a die with placement rows, tap/endcap cells, power grid and I/O pins, but
no logic placed yet (`librelane_steps/26-odb-customioplacement/ringsec80_top.def`).

| Folder content | What it is |
|---|---|
| `librelane_steps/13…27-*` | log, `COMMANDS`, config, metrics and DEF of every floorplan step |
| `librelane_steps/13-openroad-floorplan/ringsec80_top.def` | die, core, 242 rows |
| `librelane_steps/19-openroad-tapendcapinsertion/…def` | + 6,222 tap cells, 484 endcaps |
| `librelane_steps/21-openroad-generatepdn/…def` | + power grid (`V*-grid-errors.rpt` = 0 violations) |
| `librelane_steps/26-odb-customioplacement/…def` | + the 9 signal pins |
| `images/` | KLayout renders of each step |

## 3.1 What LibreLane ran

| Step | Tool / script | What it does |
|---|---|---|
| 13 Floorplan | `openroad floorplan.tcl` → `initialize_floorplan` | die + core from utilization, rows of `unithd` sites, routing tracks |
| 14 DumpRCValues | `openroad dump_rc.tcl` | prints per-layer R/C used later for wire estimation |
| 16 SetPowerConnections | `openroad -python power_utils.py` | connects every cell's VPWR/VGND/VPB/VNB to the global nets |
| 18 CutRows | `openroad cut_rows.tcl` | removes row segments under macros/obstructions (none here) |
| 19 TapEndCapInsertion | `openroad tapcell.tcl` → `tapcell` | well taps + row-end caps |
| 21 GeneratePDN | `openroad pdn.tcl` → `pdngen` | met1 rails, met4/met5 straps, vias |
| 26 CustomIOPlacement | `openroad -python io_place.py` | pins at the sides given in `pin_order.cfg` |

Steps 15, 17, 20, 22–25 and 27 are no-ops for this design: there are no macros, no
obstructions and no DEF template. 24/25 are skipped because a pin order file is given.
Their folders exist anyway, because every LibreLane step gets a directory.

## 3.2 Die / core sizing

```json
"FP_SIZING": "relative", "FP_CORE_UTIL": 40, "FP_ASPECT_RATIO": 1, "PL_TARGET_DENSITY_PCT": 50
```

`initialize_floorplan -site unithd -utilization 40 -aspect_ratio 1 -core_space 10.88 10.88 5.52 5.52`

| Quantity | Value | How it follows |
|---|---|---|
| Cell area (synthesis) | 174,282 µm² | from stage 2 |
| Core area | **659.6 × 658.2 µm = 434,201 µm²** | 174,282 / 0.40, square |
| Core margin | 10.88 µm bottom/top, 5.52 µm left/right | 4 rows × 2.72 µm, 12 sites × 0.46 µm (PDK defaults `BOTTOM/LEFT_MARGIN_MULT`) |
| **Die** | **671.1 × 681.8 µm = 0.458 mm²** | core + margins |
| Rows | 242 rows × 1,434 sites | 658.2 / 2.72, 659.6 / 0.46 |
| Utilization | 40.1 % (logic) → 41.9 % with taps/endcaps | |

**Why 40 % utilization (lower than the FSM's ~50 %):**
1. **Routing demand.**
   - The PRESENT P-layer is a bit permutation (bit *i* → bit 16·i mod 63). It is pure wiring
     that crosses the whole 64-bit datapath, ×8 ring stages, ×3 rings (enc/dec/secure).
   - The remanence OR tree and the 80-bit key buses add long nets.
   - XOR-heavy logic has many pins per cell area.
2. **Room for what the flow adds later.** Design-repair buffers (~1,300 after placement, ~500 more after global routing), the clock
   tree (~300 buffers for 3,267 flops), hold cells and antenna diodes all need free sites.
   Squeezing would force detours, longer wires and slower timing.
3. **The result confirms the choice.** Global routing used **32.7 % of the routing resources
   with 0 overflow**. 50 % would probably also route; 40 % gives a first run that closes
   without iterations. Shrinking is the next experiment (see §3.7).

**Aspect ratio 1:** no macros or pad ring force a shape. A square minimizes the average
wire length for a "sea of cells" and gives equal H/V routing.

**`PL_TARGET_DENSITY_PCT 50`:** the global placer's target local density. It's set slightly
above the 42 % utilization so cells spread evenly over the whole core instead of
clustering. Clusters would cause local congestion, and the leftover whitespace is shared.

## 3.3 Tap and endcap cells

`tapcell -distance 13 -tapcell_master sky130_fd_sc_hd__tapvpwrvgnd_1 -endcap_master sky130_fd_sc_hd__decap_3`

- **6,222 well taps**, one every 13 µm in each row (checkerboard). sky130 `hd` cells have
  no built-in substrate/well contacts, and the latch-up rule needs a tap within ~15 µm of
  every transistor. `FP_TAPCELL_DIST = 13` is the PDK default with margin.
- **484 endcaps** (242 rows × 2 ends) terminate the n-well/p-implant at row ends, so
  the outermost logic cell doesn't violate well-edge rules.

![taps](images/02_tap_endcap.png)
![taps zoom](images/02b_tap_endcap_zoom.png)

## 3.4 Power distribution network (PDN)

PDK defaults, kept on purpose (resolved values in `logs/pnr_v4_resolved.json`):

| Layer | Direction | Width | Pitch | Offset | Role |
|---|---|---|---|---|---|
| met1 | horizontal | 0.48 µm (cell rail) | 2.72 µm (every row) | – | follows the cell VPWR/VGND rails |
| **met4** | vertical | 1.6 µm | **153.6 µm** | 16.32 µm | 5 VPWR + 5 VGND straps |
| **met5** | horizontal | 1.6 µm | **153.18 µm** | 16.65 µm | 5 VPWR + 5 VGND straps |

- **Why these values:**
  - At 7.8 mW (≈ 4.3 mA at 1.8 V, vectorless) the current density is low. Straps every
    ~150 µm keep the IR drop small; the IR-drop report is in stage 5.
  - Thicker or denser straps would only take routing tracks away from signals.
- **No core ring** (`PDN_CORE_RING = false`). This block is meant to be integrated as an IP
  or macro. The parent (e.g. the Caravel user area) connects its own grid to our met4/met5
  straps, which are exported as `VPWR`/`VGND` pins on met4/met5 (see the DEF `PINS`).
  A ring is only needed when the block is the top level with pads.
- **Check:** `checker-powergridviolations` = 0 unconnected cells. `VPWR/VGND-grid-errors.rpt`
  are empty.

![pdn](images/03_pdn.png)
![pdn corner](images/03b_pdn_zoom_corner.png)

## 3.5 Pin placement (`pin_order.cfg`)

```
#N  clk rst_n                      (met2, top edge)
#W  uart_rx secure_en              (met3, left edge)
#E  uart_tx                        (met3, right edge)
#S  busy selftest_done selftest_pass remanence_alarm   (met2, bottom edge)
```

| Pin | Edge | Position (µm) | Why there |
|---|---|---|---|
| `clk`, `rst_n` | N | x = 167.7, 503.0 | global nets; one edge keeps them away from the I/O data pins |
| `uart_rx`, `secure_en` | W | y = 170.3, 510.3 | inputs, on the opposite side from the outputs |
| `uart_tx` | E | y = 340.3 | the serial output, mid-edge |
| status outputs | S | x = 84–587 | the 4 flags together: one connector in a test board or a parent design |

- Vertical edges use **met3** pins, horizontal edges **met2** (PDK `FP_IO_HLAYER/VLAYER`).
  Those are the lowest layers whose preferred direction leaves the edge.
- With only 9 signal pins on a 0.46 mm² die, pin density doesn't matter. The order was
  chosen to make a parent's top-level routing clean.

![io](images/04_io_pins.png)

## 3.6 Floorplan image

![rows](images/01_floorplan_rows.png)

Green/blue stripes = the 242 placement rows; the grey frame = die vs core margin.

## 3.7 What could be tuned next

| Knob | Now | Try | Expected |
|---|---|---|---|
| `FP_CORE_UTIL` | 40 | 50–55 | die −20…−27 %; watch the GRT overflow and the post-route slack |
| `PDN_*PITCH` | 153 µm | – | not needed at 8 mW |
| `PDN_CORE_RING` | off | on | only if this becomes a top level with pads |

## 3.8 Reproduce

```bash
cd Chipper_RTL_GDS/physical_design
bash scripts/run_flow.sh pnr_v4                 # full flow; steps 13-27 are this stage
bash scripts/render_stages.sh pnr_v4            # KLayout PNGs -> images/
# floorplan only:
librelane --docker-no-tty --dockerized --manual-pdk --pdk-root ~/.ciel \
          --run-tag fp_only --to OpenROAD.GeneratePDN config.json
# open the floorplan interactively:
librelane --docker-no-tty --dockerized --manual-pdk --pdk-root ~/.ciel \
          --last-run --flow OpenInKLayout config.json
```
