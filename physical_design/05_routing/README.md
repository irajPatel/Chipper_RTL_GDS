# Stage 5: Routing, extraction and sign-off

**Input:** the placed design with the clock tree built (stage 4).
**Output:** the finished layout `final/gds/ringsec80_top.gds`, with DEF, SPEF (min/nom/max), the
gate netlist, LEF and LIB. Everything here comes from the **final run `runs/pnr_v4`**, the 4th
iteration (see §5.6).

| Folder content | What it is |
|---|---|
| `final/gds/ringsec80_top.gds` | **the chip layout** (Magic stream-out, 43 MB) |
| `final/def/`, `final/lef/`, `final/nl/`, `final/pnl/`, `final/sdc/` | routed DEF, block abstract (LEF), netlist, powered netlist, constraints |
| `final/spef/{min,nom,max}/` | extracted parasitics for 3 RC corners |
| `final/metrics.json/.csv` | every LibreLane metric of the final design |
| `librelane_steps/39…77-*` | log, `COMMANDS`, reports of every routing/sign-off step (DRC, LVS, antenna, STA, IR drop) |
| `sta_signoff/<corner>__<rc>.rpt` | our sign-off STA: **16 PVT corners × 3 RC corners = 48 runs** |
| `eco_diodes_suggested.json` | the 62 pins still violating antenna rules, ready for an ECO step (§5.7) |
| `images/` | KLayout renders of the routed DEF and the final GDS |
| `plots/` | sign-off heatmaps, Fmax per stage, run 1 → 4 comparison |

## 5.1 What LibreLane ran

| # | Step | What it did in this design |
|---|---|---|
| 39 | GlobalRouting | routes every net on a coarse grid (GCells). Usage **32.7 %, 0 overflow** (met1 41.9 %, met2 46.3 %, met3 8.9 %, met4 27.2 %, met5 0.5 %). Estimated wirelength 922 mm |
| 40 | CheckAntennas | 86 antenna-violating nets on the global route |
| 41 | RepairDesignPostGRT *(enabled by us)* | `repair_design -slew_margin 40 -cap_margin 40` with global-route wire RC: 705 slew-violating nets fixed with 495 buffers and 193 resized cells |
| 43 | HeuristicDiodeInsertion *(enabled by us)* | a diode on every net longer than 350 µm (~200 diodes) |
| 44 | RepairAntennas | `repair_antennas -iterations 10`: 16 more diodes + 1 layer-hop jumper |
| 46 | **DetailedRouting** | TritonRoute, 8 threads. DRC violations per iteration: 7,082 → 2,998 → 2,684 → 127 → **0**. Final: **664.5 mm of wire, 127,704 vias**, longest net 852 µm |
| 48 | CheckAntennas | **58 nets / 62 pins** still violate on the final wires (§5.5) |
| 54 | FillInsertion | fills the empty sites with `decap`/`fill` cells (68,148 cells, so the instance count jumps to 94,147) |
| 56 | RCX | `extract_parasitics` → SPEF at min/nom/max RC |
| 57 | STAPostPNR | 9 corners with SPEF, plus SDF/LIB per corner |
| 58 | IRDropReport | `analyze_power_grid` on VPWR/VGND |
| 59–64 | StreamOut (Magic + KLayout) + XOR | two GDS files, **0 XOR differences** |
| 65–68 | Magic DRC + KLayout DRC | **0 / 0** violations |
| 69–72 | SPICE extraction + **Netgen LVS** | **LVS clean**: 0 device, net, pin or property differences |
| 77 | ReportManufacturability | LVS ✅ DRC ✅ Antenna ❌ (58 nets) |

**Why 0 DRC on the first try:** the 40 % utilization chosen in stage 3 left enough tracks. met1/met2
are the busiest layers (cell pins plus short connections) at under 50 %. met3 is almost empty, so
there is room to raise utilization later.

## 5.2 Images

| Detailed routing | Detailed routing, centre 10 % |
|---|---|
| ![route](images/01_detailed_routing.png) | ![route zoom](images/01b_detailed_routing_zoom.png) |

| Final GDS (all metal layers) | GDS: transistor layers only |
|---|---|
| ![gds](images/gds/1_full_chip.png) | ![fe](images/gds/2_transistors.png) |

| Signal routing met1–met3 | Power grid: met1 rails + met4/met5 straps |
|---|---|
| ![sig](images/gds/3_signal_routing.png) | ![pdn](images/gds/4_power_grid.png) |

| GDS centre 10 % | GDS centre 2 %: real cell layouts |
|---|---|
| ![z](images/gds/5_zoom_center.png) | ![zz](images/gds/6_zoom_cells.png) |

The two dense regions seen in placement are visible in the GDS too. The top-right and bottom-left
corners hold only rails and filler, which is unused area (see §5.8).

## 5.3 Sign-off STA with extracted parasitics

Two independent analyses, using the same SPEF files:
1. **LibreLane `STAPostPNR`**: 3 PVT × 3 RC = 9 corners (`librelane_steps/57-openroad-stapostpnr/summary.rpt`).
2. **Ours** (`scripts/sta_stage.tcl STAGE=route`): **16 PVT × 3 RC = 48 corners** with `signoff.sdc`, propagated clock and `read_spef`.

Where they overlap, the results are identical to the last digit. For example ss 100 °C 1.60 V / max RC:
setup WS 7.5994 ns, 348 slew violations in both. That confirms our extension is correct.

### Final timing (WNS / TNS)

| Corner | RC | Setup WNS | Setup TNS | Hold WS | Hold TNS | Reg-to-reg Fmax | Tree skew / max latency |
|---|---|---|---|---|---|---|---|
| tt 25 °C 1.80 V | min / nom / max | +11.82 / **+11.71** / +11.62 ns | 0 | +0.186 / 0.188 / 0.191 ns | 0 | 170 MHz | 0.18 / 1.38 ns |
| **ss 100 °C 1.60 V** | min / nom / max | +7.97 / +7.77 / **+7.60 ns** | 0 | +0.65 ns | 0 | **84 MHz** | 0.30 / 2.39 ns |
| **ff −40 °C 1.95 V** | min / nom / max | +13.23 / +13.16 / +13.09 ns | 0 | **+0.023** / 0.025 / 0.027 ns | 0 | 267 MHz | 0.12 / 0.95 ns |
| ss −40 °C 1.60 V | nom | +6.30 ns | 0 | +0.70 ns | 0 | 73 MHz | |
| ss 100 °C 1.40 V | nom | +2.38 ns | 0 | +0.75 ns | 0 | 57 MHz | |
| ss −40 °C 1.44 V | nom | −1.97 ns | | +0.015 ns | | 46 MHz | |
| ss −40 °C 1.28 V | nom | −25.6 ns | | −3.7 ns | | 22 MHz | |

**Timing closure at 50 MHz:**
- **36 of 48** corner/RC combinations pass setup *and* hold.
- The 12 failures are all the **4 deep under-voltage corners (ss −40 °C at 1.28/1.35/1.40/1.44 V) × 3 RC**. They lie outside the 1.8 V ±10 % operating range (1.62–1.98 V) and failed from the very first pre-placement analysis.
- **Every corner from 1.60 V up passes**, with at least +6.3 ns of setup margin (32 % of the period).
- The worst real-range path is reg-to-reg `rxbuf[79] → u_enc.lfsr_k[37]`: the zero-seed guard from fix [I10], unchanged since placement.

![setup heatmap](plots/01_signoff_setup_heatmap.png)
![hold heatmap](plots/02_signoff_hold_heatmap.png)
![fmax heatmap](plots/03_signoff_fmax_heatmap.png)

### How timing evolved through the flow (same script, same SDC each time)

| Corner | pre-placement | post-placement | post-CTS | **post-route (nom RC)** |
|---|---|---|---|---|
| tt setup WNS | +13.03 | +13.34 | +12.35 | **+11.71 ns** |
| ss 100 °C 1.60 V setup WNS | +9.14 | +10.41 | +8.92 | **+7.77 ns** |
| ff 1.95 V hold WS | −0.021 | −0.020 | +0.147 | **+0.025 ns** |
| ss 100 °C 1.60 V Fmax | 92 MHz | 104 MHz | 93 MHz | **84 MHz** |

- Placement *gained* slack: it buffered the high-fanout nets.
- CTS cost about 1.5 ns at ss: real skew and latency.
- Routing cost about 1.2 ns more at ss. Extracted wires (coupling capacitance, real detours) are heavier than the placement-time Steiner estimate.
- Hold at ff went from +147 ps after CTS to +25 ps after routing: the post-route repair buffers changed the short paths. It still passes.

![all stages](plots/04_fmax_all_stages.png)
![lineage](../plots/05_fmax_hold_lineage.png)

## 5.4 Power and IR drop

| | Pre-layout (synthesis) | **Post-route (tt, 50 MHz)** |
|---|---|---|
| Total | 7.8 mW | **15.8 mW** |
| Internal | 7.3 mW | 11.4 mW |
| Switching | 0.5 mW | 4.3 mW |
| Leakage | < 1 µW | 0.4 µW |

The 2× increase is expected:
- the **clock tree** (374 buffers toggling every cycle);
- **real wire capacitance** (664 mm of wire), which raises switching power 8×;
- **4,430 timing-repair buffers**, 2,608 of them hold-delay cells.

Both numbers are *vectorless* (default activity), so they are only estimates. Real power needs a
gate-level simulation VCD.

**IR drop:** worst 0.58 mV on VPWR (0.03 %), all PDN shapes connected. That's negligible, but
optimistic: LibreLane warns `VSRC_LOC_FILES` is not set, so it assumes ideal supply points. It
needs re-checking once the block sits in a parent with real pads/bumps.

## 5.5 Physical verification

| Check | Tool | Result |
|---|---|---|
| Routing DRC | TritonRoute | **0** |
| DRC (sky130 full deck) | Magic | **0** |
| DRC | KLayout | **0** |
| GDS consistency | KLayout XOR (Magic GDS vs KLayout GDS) | **0 differences** |
| LVS | Netgen (layout SPICE vs powered netlist) | **clean** |
| Illegal overlaps / disconnected pins | Magic / OpenDB | 0 / 0 |
| Antenna | OpenROAD `check_antennas` | ❌ **58 nets / 62 pins** (worst P/R 5.26 on met3) |
| Max slew (0.75 ns, our SDC) | STA | 0 at tt/ff; **348 pins** at ss/max RC (marginal, see §5.7) |
| Max cap | STA | **0** |

## 5.6 The iteration story: runs 1 → 4

Real physical design is iterative. Each run changed a few settings based on the previous run's
reports. Every config is kept (`config_iter1/2/3.json`; `config.json` is run 4).

| | Run 1 `pnr` | Run 2 `pnr_v2` | Run 3 `pnr_v3` | **Run 4 `pnr_v4` (final)** |
|---|---|---|---|---|
| Change | defaults (40 % util) | post-GRT repair on, repair margins 30 %, heuristic diodes (90 µm), 10 antenna iterations | heuristic diodes **off**, post-GRT margin 40 % | heuristic diodes on at **350 µm**, hold margin 0.15 ns |
| Diodes | 161 | **7,140** | 139 | 215 |
| Antenna nets | 72 | **5** | 70 | 58 |
| Max-slew pins (ss/max) | 2,284 | 4,208 | 351 | **348** |
| Max-cap | 1 | 1 | 0 | **0** |
| Setup WNS (worst LibreLane corner) | 7.52 ns | 7.32 ns | 7.59 ns | **7.60 ns** |
| Hold WS (worst) | 105 ps | 100 ps | 10 ps | **23 ps** |
| DRC / LVS | clean | clean | clean | **clean** |

![iterations](plots/05_iterations.png)

**What we learned**
1. **Run 1:** antenna repair gave up after 3 iterations. Slew repair was sized for *estimated* wires.
2. **Run 2:** diodes everywhere fixed the antennas (5 left) but added 7,140 extra loads. 420 of the
   434 slew-violating nets carried those diodes. The diodes are inserted *after* the post-GRT slew
   repair, so nothing re-buffered them (`../iterations/iter2_slew_nets.txt`). The fix for one problem
   caused the other.
3. **Run 3:** without heuristic diodes, slew dropped 92 % (351). The antennas came back, because
   targeted repair runs **before** detailed routing and the router creates new long segments.
4. **Run 4:** diodes only on nets > 350 µm. Slew stays good (348), cap 0, antennas 58. That is the
   best balance the Classic flow allows. Antenna repair *after* detailed routing needs an ECO step.

## 5.7 Open items (honest status)

| Item | Severity | Why | Fix |
|---|---|---|---|
| **58 antenna nets** (P/R 1.0–5.3, mostly met3) | **must fix before tape-out** | Classic flow has no antenna repair after detailed routing | ECO: `Odb.InsertECODiodes` with the 62 pins in `eco_diodes_suggested.json`, then incremental detailed routing and re-sign-off (see below) |
| 348 max-slew pins at ss 100 °C / max RC | low | 0.75 ns is *our* margin; the sky130 library is characterized to ~1.5 ns, and timing passes with +7.6 ns | `RUN_POST_GRT_RESIZER_TIMING`, or stop the resizer from downsizing the flops to `dfxtp_1` (they drive most of the violating nets) |
| Hold margin 23 ps at ff 1.95 V | low | met at every corner, but thin | `PL_RESIZER_HOLD_SLACK_MARGIN` 0.2, or a post-route hold repair |
| Under-voltage corners (≤ 1.44 V, −40 °C) | out of spec | outside 1.8 V ±10 % | none needed; document the operating range |
| IR drop without real supply locations | info | `VSRC_LOC_FILES` unset | redo inside the parent design |

**ECO recipe for the antennas** (LibreLane 3 API; not run here):
```json
// add to a copy of config.json, then start from the routed state:
"INSERT_ECO_DIODES": [ { "target": "_18528_/D" }, ... ]      // from eco_diodes_suggested.json
```
```bash
librelane ... --run-tag pnr_v4_eco -i runs/pnr_v4/46-openroad-detailedrouting/state_out.json \
          -F Odb.InsertECODiodes config_eco.json
```
`InsertECODiodes` places and legalizes the diodes and reroutes the affected nets globally. Its
documentation says detailed routing must then be re-run, followed by fill, RCX, STA, DRC and LVS.
In the Classic flow, `Odb.InsertECODiodes` is not in the step list. It needs a custom flow
(`meta.substituting_steps` or a Python `SequentialFlow` subclass), as described in
[LIBRELANE_FLOW.md](../LIBRELANE_FLOW.md) §6.

## 5.8 What the numbers say about the design

| Metric | Value |
|---|---|
| Die | **671 × 682 µm = 0.458 mm²** |
| Cells (logic + buffers, no fill/tap) | ~19,800 (of 25,999 std cells; + 68,148 filler), 203 k µm², 46.4 % utilization |
| Flip-flops | 3,267 (32 % of logic area) |
| Clock | 50 MHz target, 84 MHz worst-case reg-to-reg at ss 100 °C 1.60 V (post-route) |
| Wire | 664 mm, 127,704 vias |
| Power | 15.8 mW at tt/50 MHz (vectorless) |

**Next PPA step:** global routing uses only 33 % of the resources and met3/met5 are nearly empty.
`FP_CORE_UTIL` 50–55 % would shrink the die by about 20–27 % at a small timing cost.

## 5.9 Reproduce

```bash
cd Chipper_RTL_GDS/physical_design
bash scripts/run_flow.sh pnr_v4                    # full flow with config.json (~32 min)
bash scripts/run_stage_sta.sh pnr_v4 route         # 48 sign-off STA runs -> sta_signoff/
bash scripts/render_stages.sh pnr_v4               # images/
python3 scripts/collect_pd.py pnr_v4 && python3 scripts/plot_pd.py pnr_v4
# open the final layout in the KLayout GUI:
librelane --docker-no-tty --dockerized --manual-pdk --pdk-root ~/.ciel \
          --run-tag pnr_v4 --flow OpenInKLayout config.json
```
