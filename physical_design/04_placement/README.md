# Stage 4: Placement (+ CTS) and post-placement STA

**Input:** the floorplan (stage 3).
**Output:** every cell at a legal site, high-fanout nets buffered, clock tree built, hold
fixed (`librelane_steps/37-openroad-resizertimingpostcts/ringsec80_top.def`).
All numbers are from the **final run `pnr_v4`** (iteration 4; see `05_routing/README.md` §5.6).
Its placement settings: repair margins 30 % (default 20) and hold margin 0.15 ns (default 0.1).

The brief only asked for "global and detailed placement". CTS and the post-CTS resizer are
kept in this folder too, because they *are* placement work: they insert and place cells
before routing. Their effect on timing is what makes post-placement STA meaningful.

| Folder content | What it is |
|---|---|
| `librelane_steps/28…38-*` | log, `COMMANDS`, config, metrics, DEF of each step |
| `sta_post_place/<corner>.rpt` | our STA after detailed placement: ideal clock, wire RC estimated from placement, **16 corners** |
| `sta_post_cts/<corner>.rpt` | our STA after CTS + hold repair: **propagated clock**, 16 corners |
| `images/` | KLayout renders (full die + 10 % zoom) |
| `plots/` | slack vs pre-placement, placement maps |

## 4.1 What LibreLane ran

| Step | OpenROAD command (from the step log) | Result |
|---|---|---|
| 28 GlobalPlacement | `global_placement -density 0.5 -timing_driven -routability_driven` | 14,470 movable cells spread over the core; 6,706 fixed (taps/endcaps) |
| 31 STAMidPNR | `sta/corner.tcl` (default corner only) | first look with wires |
| 32 RepairDesignPostGPL | `repair_design -slew_margin 30 -cap_margin 30` + I/O buffering | 626 slew-violating nets fixed: **601 buffers, 3,864 cells resized**, 3 input + 5 output buffers |
| 34 DetailedPlacement | `detailed_placement -max_displacement 500 100` + mirroring | legal, overlap-free; HPWL 532.8 mm |
| 35 CTS | `clock_tree_synthesis` (root `clkbuf_16`, buffers `clkbuf_8/4/2`) | 3,267 sinks → 337 clusters → **374 clock buffers**, ≥ 4 levels |
| 36 STAMidPNR-1 | | first propagated-clock timing |
| 37 ResizerTimingPostCTS | `repair_timing -setup` then `repair_timing -hold -hold_margin 0.15` | no setup violations; **2,315 hold endpoints → 2,608 hold buffers (+15.8 % area)** |
| 38 STAMidPNR-2 | | after hold repair |

### Global placement
- **Timing-driven:** inside the placer's Nesterov loop OpenROAD runs a virtual
  `repair_design` and re-weights critical nets. The log shows 73 fanout-violating nets
  buffered with ~720 virtual buffers ("keep resizer changes at 0.3").
- **Routability-driven:** the placer estimates routing congestion and inflates cells in hot
  spots. Overflowed tiles stayed at 0.4–0.6 % (0.37 % at the end), and global routing later
  had **0 overflow**.

### Why the cell area went *down* during repair
`design__instance__area`: 182,067 µm² (floorplan) → 166,003 µm² (after step 32).
`repair_design` resized 3,864 instances, mostly **downsizing**. Yosys/ABC maps every flop
to `dfxtp_2`, and many gates use drive 2. With real wire loads known, OpenROAD sees that
`_1` is enough. Flop area: 69.5k µm² → 65.4k µm² (3,267 × `dfxtp_1` = 20.0 µm² each).
So placement recovered more area than its 601 buffers cost.

### Why 2,608 hold buffers
The ring cipher is built from **register-to-register transfers with no logic in between**:
- the key moving stage to stage;
- shift registers in the UART and the tag FIFO;
- the 2-flop synchronizers.

Once a real clock tree exists, the capture flop's clock can arrive later than the launch
flop's, by up to ~0.1 ns of skew. A flop→flop path of ~0.3 ns at ff then has little hold
margin. LibreLane fixes every endpoint below `PL_RESIZER_HOLD_SLACK_MARGIN` (0.15 ns in run 4,
0.1 ns default in run 1). 2,315 endpoints got `dlygate4sd3_1` delay cells; all 2,608 hold
cells are this cell. Run 1 needed 1,778 cells at 0.1 ns. It costs +15.8 % area, the price of
a safe hold margin at the fast corner, and it was planned for in the 40 % utilization.
The margin was raised in run 4 because routing later eats into hold slack (§4.3, point 4).

Final mix (step 37 report): 3,267 flops, 10,818 logic, **3,935 timing-repair buffers**,
574 clock buffers + 88 clock inverters, 6,222 taps, 484 endcaps. Total **25,773 instances,
200,647 µm²**.

## 4.2 Images

| Global placement | Detailed placement |
|---|---|
| ![gpl](images/01_global_placement.png) | ![dpl](images/03_detailed_placement.png) |

| Detailed placement, centre 10 % | After CTS, centre 10 % |
|---|---|
| ![dplz](images/03b_detailed_placement_zoom.png) | ![ctsz](images/04b_after_cts_zoom.png) |

Placement maps from the DEF (`scripts/plot_pd.py`), coloured by cell role:

![map dpl](plots/04_map_detailed_placement.png)
![map cts](plots/05_map_post_cts.png)

The clock buffers (red) form an even grid of cluster drivers. The hold cells (purple)
sit in the register-heavy ring and FIFO regions.

## 4.3 Post-placement STA vs the pre-placement baseline

Same script (`scripts/sta_stage.tcl`) and same SDC for every stage, so only the netlist and
the parasitics change:

| | pre-placement (stage 2) | post-placement | post-CTS |
|---|---|---|---|
| Netlist | synthesis | after repair_design + DPL | after CTS + hold repair |
| Clock | ideal | ideal | **propagated** (real tree) |
| Wires | none | Steiner estimate × layer RC (`estimate_parasitics -placement`) | same |

| Corner | Setup WNS pre → place → CTS (ns) | Hold WS pre → place → CTS (ns) | Reg-to-reg Fmax pre → CTS |
|---|---|---|---|
| tt 25 °C 1.80 V | 13.03 → 13.34 → 12.35 | 0.096 → 0.098 → 0.356 | 166 → 190 MHz |
| **ss 100 °C 1.60 V** | **9.14 → 10.41 → 8.92** | 0.424 → 0.433 → 0.922 | 92 → 93 MHz |
| ff −40 °C 1.95 V | 14.05 → 14.26 → 13.58 | **−0.021 → −0.020 → +0.147** | 249 → 298 MHz |
| ss −40 °C 1.60 V | 6.64 → 8.74 → 7.62 | 0.438 → 0.430 → 0.909 | 75 → 81 MHz |
| ss −40 °C 1.44 V | −2.36 → +1.51 → +0.03 | | 45 → 50 MHz |
| ss −40 °C 1.28 V | −30.8 → −21.7 → −21.8 | 1.53 → 1.49 → −1.23 | 20 → 24 MHz |

| Design rules (tt) | pre | place | CTS |
|---|---|---|---|
| max-slew violations | 4,628 | **0** | 0 |
| max-cap violations | 27 | **0** | 0 |
| max-fanout violations | 73 | **0** | 205 (clock-tree nets, see below) |

![setup vs pre](plots/01_setup_vs_pre.png)
![hold vs pre](plots/02_hold_vs_pre.png)

**How to read it**
1. **Placement made setup better, not worse** (+1.3 ns at ss), even though wires are now
   included. The pre-placement worst paths were *unbuffered* high-fanout nets: `rst`
   drove 140 pins and `cs[2]` drove 132. `repair_design` splits them into buffer trees, and a
   buffer tree is faster than one weak gate driving 8 pF. This is why we didn't need
   AREA 3 synthesis.
2. **The critical path moved.**
   - Before: `cs[2] → st_err` (self-test compare).
   - After placement: `rxbuf[79] → u_enc.lfsr_k[*]`. That's the **zero-seed guard** we added
     in fix [I10]: `lfsr_k <= (seed_k == 80'd0) ? SEED_K : seed_k`. An 80-input OR chain
     (`or4`×5) feeds a 4-level fanout tree to 80 muxes, about 9.2 ns at ss.
3. **CTS costs ~1.5 ns of setup at ss.** The clock is now propagated, so the 0.25 ns
   uncertainty is paid on top of real skew. The I/O paths also see the ~1 ns insertion delay
   of the tree. That's why the worst setup path at ss after CTS is an I/O/reset path
   (WNS 8.92 ns), while reg-to-reg slack is 9.27 ns. The 374 clock buffers and 2,608 hold
   cells also add load.
4. **Hold is fixed** at every normal corner (ff 1.95 V: −21 ps → +147 ps). Routing later
   takes most of this back (+25 ps post-route, see stage 5), which is why run 4 uses a 0.15 ns
   hold margin instead of 0.1 ns.
   - Only ss −40 °C 1.28 V shows −1.23 ns (4 endpoints): at 1.28 V clock-buffer delays grow
     so much that the tree's skew exceeds the short flop→flop delay.
   - The resizer only repairs the 9 sign-off corners, and 1.28 V is outside the operating
     range. It's documented, not fixed.
5. **205 fanout "violations" after CTS** are clock-tree nets: CTS clusters up to ~25 sinks
   per buffer, and `max_fanout 10` from `impl.sdc` applies to them too. Slew and cap, the
   real electrical limits, are clean. `signoff.sdc` has no `max_fanout`.

### What LibreLane's own mid-PnR STA shows (and why we ran our own)
`librelane_steps/3x-openroad-stamidpnr*/` analyse **only the default corner
(nom_tt_025C_1v80)**. The ss/ff numbers in their `state_out.json` are copied forward from
step 12, so they never change. Step 31 (right after global placement) reports
**setup −7.3 ns and hold −16.9 ns** at tt. That's an artifact: the step propagates the
clock *before* CTS, so `clk` drives 3,267 flops directly (8.4 pF, 24 ns slew, 18 ns
"latency"). After CTS (step 36) tt is back to +12.28 ns setup and +0.059 ns hold. Our
16-corner runs fill the corner gap.

![LibreLane STA steps](../plots/06_librelane_sta_steps.png)

## 4.4 Reproduce

```bash
cd Chipper_RTL_GDS/physical_design
bash scripts/run_flow.sh pnr_v4                         # full flow; steps 28-38 are this stage
bash scripts/run_stage_sta.sh pnr_v4 "place cts"        # 32 OpenROAD runs -> sta_post_place/, sta_post_cts/
bash scripts/render_stages.sh pnr_v4                    # images/
python3 scripts/collect_pd.py pnr_v4 && python3 scripts/plot_pd.py pnr_v4
# one corner by hand (inside the LibreLane image):
STAGE=place ODB=runs/pnr_v4/34-openroad-detailedplacement/ringsec80_top.odb \
LIB=~/.ciel/sky130A/libs.ref/sky130_fd_sc_hd/lib/sky130_fd_sc_hd__ss_100C_1v60.lib CORNER=ss_100C_1v60 \
SDC=constraints/impl.sdc PERIOD=20 SIG_LAYERS="met2 met3" CLK_LAYERS="met4 met5" \
openroad -no_splash -exit scripts/sta_stage.tcl
```
