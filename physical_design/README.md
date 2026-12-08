# RingSec-80 physical design: synthesis → floorplan → placement → routing → GDS (sky130)

`ringsec80_top` (the PRESENT-80 ring cipher with UART, self-test and side-channel patches)
taken from the verified `synthesizable_rtl/` to a DRC/LVS-clean sky130 layout with LibreLane.

![final GDS](05_routing/images/gds/1_full_chip.png)

## Result (final run `pnr_v4`)

| | |
|---|---|
| Die | **671 × 682 µm = 0.458 mm²**, 40 % initial utilization (46 % after repair) |
| Cells | 14,470 from synthesis → ~19,800 with repair, clock and hold buffers (+ taps and filler) |
| Clock | 50 MHz target; post-route reg-to-reg Fmax **84 MHz** at ss 100 °C 1.60 V, 170 MHz at tt |
| Setup / hold | met at **all corners ≥ 1.60 V** (36 of 48 PVT×RC; the failing 12 are under-voltage ≤ 1.44 V at −40 °C) |
| DRC | Magic 0, KLayout 0, routing 0 |
| LVS / XOR | clean / 0 |
| Antenna | ❌ 58 nets left. Needs an ECO diode step after routing (`05_routing/README.md` §5.7) |
| Power | 15.8 mW at tt, 50 MHz (vectorless), IR drop 0.03 % |

## Folders

| Folder | Stage | Main content |
|---|---|---|
| [02_synthesis_sta/](02_synthesis_sta/README.md) | synthesis strategy, **every SDC line explained**, pre-placement STA at 16 corners | netlist, `sta/`, plots |
| [03_floorplan/](03_floorplan/README.md) | die/core sizing, taps, PDN, pin placement | step logs/DEFs, KLayout images |
| [04_placement/](04_placement/README.md) | global/detailed placement, repair, CTS, hold fix, post-placement + post-CTS STA | `sta_post_place/`, `sta_post_cts/`, images, placement maps |
| [05_routing/](05_routing/README.md) | global/detailed routing, antenna, RCX, **sign-off STA 16×3 corners**, DRC/LVS, iterations 1–4 | `final/` (GDS, DEF, SPEF, LEF, LIB), `sta_signoff/`, images |
| [LIBRELANE_FLOW.md](LIBRELANE_FLOW.md) | how config/RTL/SDC are ingested, the exact command of every step, how artifacts pass between steps | |
| `plots/` | cross-stage plots: slack, hold, Fmax, slew per stage, LibreLane STA steps, cell mix, runtime | |
| `csv/` | all data behind the plots: `stage_sta.csv` (96 STA runs), `librelane_sta.csv`, `flow_steps.csv`, `cell_classes.csv`, `signoff.csv`, `iterations.csv` | |
| `iterations/` | STA of run 1, slew analysis of run 2 | |
| `config.json` | final configuration (run 4); `config_iter1/2/3.json` = runs 1–3 | |
| `constraints/` | `impl.sdc` (synthesis + PnR), `signoff.sdc` | |
| `scripts/` | see below | |
| `runs/` | raw LibreLane runs `pnr`, `pnr_v2`, `pnr_v3`, `pnr_v4` (~1.7 GB each, re-creatable) | |

## Scripts

| Script | Does |
|---|---|
| `run_flow.sh <tag>` | full LibreLane Classic flow in Docker → `runs/<tag>/`, log in `logs/` |
| `run_stage_sta.sh <tag> [stages]` | OpenROAD STA at pre / place / cts / route, all 16 liberty corners (× 3 RC at route) |
| `sta_stage.tcl` | the STA script for one stage and corner (prints `METRIC` lines) |
| `slew_nets.tcl` | groups max-slew violations by net, driver, fanout and diodes |
| `render_stages.sh <tag>` | KLayout PNGs of every stage's DEF and the final GDS (`render_def.py`, `render_gds.py`, adapted from the FSM project) |
| `collect_pd.py <tag>` | copies logs/reports/DEFs into the stage folders, writes `csv/` |
| `plot_pd.py <tag>` | all plots from `csv/` |

## Reproduce everything

```bash
cd Chipper_RTL_GDS
make pnr          # LibreLane flow with physical_design/config.json -> runs/pnr_v4   (~32 min)
make pnr-sta      # 96 OpenROAD STA runs                                             (~4 min)
make pnr-report   # images + CSV + plots
```
