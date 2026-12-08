# How RingSec-80 goes through LibreLane

A technical breakdown of what happens between `bash scripts/run_flow.sh` and
`runs/pnr_v4/final/gds/ringsec80_top.gds`: what is read, which program runs each step with
which script, and how results pass from step to step. Everything below was checked against
the final run (`runs/pnr_v4/`; run 1 `runs/pnr/` for the first 40 steps, which are identical) and the LibreLane source (`~/LearnLibraLane/librelane/librelane/`).

Version: **LibreLane 3.0.0.dev39**, Docker image `ghcr.io/librelane/librelane:3.0.0.dev39`,
PDK `sky130A` (open_pdks 8afc834 via ciel in `~/.ciel`), library `sky130_fd_sc_hd`.

---

## 1. The command

```bash
librelane --docker-no-tty --dockerized --manual-pdk --pdk-root ~/.ciel \
          --run-tag pnr_v4 --overwrite config.json
```

| Flag | Effect |
|---|---|
| `--dockerized` | re-executes LibreLane inside the image; `$HOME` is mounted, so all paths stay valid |
| `--docker-no-tty` | no interactive terminal (needed for background runs/logging) |
| `--manual-pdk --pdk-root ~/.ciel` | use the PDK already on disk. Our shell's `PDK_ROOT` points to an empty folder, so it must be overridden |
| `--run-tag pnr_v4 --overwrite` | output to `runs/pnr_v4/`, replacing an older run with that tag (runs 1–3 are `pnr`, `pnr_v2`, `pnr_v3`) |
| *(no `--flow`)* | the default flow, **`Classic`** (`librelane/flows/classic.py`) |

Useful variants used in this project:
- `-T OpenROAD.STAPrePNR`: stop after a step. This is how the synthesis sweep ran 12 steps only.
- `-F <step>` / `-T <step>`: run a slice of the flow.
- `-c KEY=VALUE`: override one config variable for this run (e.g. `-c "SYNTH_STRATEGY=AREA 3"`).
- `--last-run --flow OpenInKLayout`: open the newest run's layout in the KLayout GUI.
- `-i state.json`: start from a saved state, e.g. a step's `state_out.json`.

---

## 2. How the inputs are ingested

### 2.1 Configuration layering
LibreLane builds one flat configuration (`runs/pnr_v4/resolved.json`) from 3 layers, later
layers winning:

1. **Variable defaults:** each `Step` class declares `config_vars` with defaults
   (e.g. `FP_CORE_UTIL=50` in `steps/openroad.py`).
2. **PDK / SCL defaults:** `config/pdk_compat.py` and the PDK's `libs.tech/librelane/`
   provide sky130 values: `STA_CORNERS` (9 IPVT corners), `PDN_VPITCH=153.6`,
   `FP_TAPCELL_DIST=13`, `MAX_FANOUT_CONSTRAINT=10`, the LIB/LEF/GDS paths, …
3. **Our `config.json`:**

```json
"DESIGN_NAME": "ringsec80_top",
"VERILOG_FILES": ["dir::../synthesizable_rtl/rtl/uart.sv", "...", "dir::../synthesizable_rtl/rtl/ringsec80_top.sv"],
"CLOCK_PORT": "clk", "CLOCK_PERIOD": 20.0,
"PNR_SDC_FILE": "dir::constraints/impl.sdc", "SIGNOFF_SDC_FILE": "dir::constraints/signoff.sdc",
"SYNTH_STRATEGY": "AREA 0",
"FP_SIZING": "relative", "FP_CORE_UTIL": 40, "FP_ASPECT_RATIO": 1, "PL_TARGET_DENSITY_PCT": 50,
"IO_PIN_ORDER_CFG": "dir::pin_order.cfg",
"DRT_THREADS": 8
```

`dir::` means "relative to the folder of config.json". It's resolved to an absolute path
in `resolved.json`. Every value is type-checked against the variable declaration (e.g.
`FP_SIZING` must be `absolute|relative`). Unknown keys produce a warning.

### 2.2 RTL
- `VERILOG_FILES` go to two steps:
  - `Verilator.Lint`, with LibreLane's cell black-boxes. Its 446 `TIMESCALEMOD` warnings come
    from those models and are harmless.
  - `Yosys.Synthesis`.
- Yosys reads the SystemVerilog through its native `read_verilog -sv`. LibreLane passes the
  defines `SYNTHESIS`, `__librelane__`, `__pnr__`, `PDK_sky130A`, `SCL_sky130_fd_sc_hd`.
  That's why the simulation-only checks in our RTL are wrapped in
  `ifndef SYNTHESIS / ifndef __librelane__`.

### 2.3 SDC
- `PNR_SDC_FILE` (`impl.sdc`) is used by synthesis-time STA and every OpenROAD PnR step.
  `SIGNOFF_SDC_FILE` (`signoff.sdc`) is used by `STAPostPNR`.
- Our SDC reads `$::env(CLOCK_PERIOD)`. That works because **every config variable is
  exported to the Tcl environment.** Each Tcl step writes `<step>/_env.tcl` with
  `set ::env(VAR) value` lines (70+ variables in `13-openroad-floorplan/_env.tcl`) and
  sources it before the tool script. One `CLOCK_PERIOD` in `config.json` therefore drives
  ABC, the SDC and all reports.
- After each OpenROAD step the SDC is written back out (`<step>/ringsec80_top.sdc`) and
  travels in the state like any other view.

### 2.4 Pin order
`IO_PIN_ORDER_CFG` makes the flow skip `OpenROAD.IOPlacement`/`GlobalPlacementSkipIO` and run
`Odb.CustomIOPlacement` (`openroad -python scripts/odbpy/io_place.py`) instead.

---

## 3. How a step executes

Each step is a Python class (`librelane/steps/*.py`). The base class `Step.start()` does
the same thing every time:

```
runs/pnr_v4/<NN>-<step-id>/
 ├── config.json        the subset of resolved config this step declares
 ├── state_in.json      paths of the input views + all metrics so far
 ├── _env.tcl           (Tcl steps) config exported as ::env(...)
 ├── COMMANDS           the exact command line(s) it ran          <- what we quote below
 ├── <tool>.log         the tool's stdout/stderr
 ├── <outputs>          ringsec80_top.odb/.def/.nl.v/.pnl.v/.sdc/.spef/.gds ...
 ├── or_metrics_out.json  metrics the tool emitted (OpenROAD)
 ├── runtime.txt
 └── state_out.json     state_in + the new views + updated metrics
```

Step kinds in this flow:

| Kind | Python base class | What actually runs |
|---|---|---|
| `Verilator.*` | `Step` | `verilator --lint-only --Wall ...` |
| `Yosys.*` | `YosysStep` | `yosys -y scripts/pyosys/<x>.py -- --config-in config.json ...` (Pyosys: Yosys driven from Python) |
| `OpenROAD.*` | `OpenROADStep(TclStep)` | `openroad -exit -no_splash -metrics or_metrics_out.json scripts/openroad/<x>.tcl` |
| `OpenROAD.STAPrePNR/PostPNR` | `MultiCornerSTA` | `sta -no_splash -exit scripts/openroad/sta/corner.tcl`, **one process per corner in parallel** |
| `Odb.*` | `OdbpyStep` | `openroad -exit -no_splash -python scripts/odbpy/<x>.py ...` (Python on the OpenDB API) |
| `Magic.*` | `MagicStep(TclStep)` | `magic -dnull -noconsole -rcfile sky130A.magicrc scripts/magic/<x>.tcl` |
| `KLayout.*` | `KLayoutStep` | `klayout -b -r scripts/klayout/<x>.py` / DRC deck |
| `Netgen.LVS` | `NetgenStep` | `netgen -batch source <commands>` → `lvs "<layout.spice> ringsec80_top" "<powered netlist> ringsec80_top" scripts/netgen/setup.tcl lvs.netgen.rpt -blackbox -json` |
| `Checker.*` | `MetricChecker` | **no program**: reads a metric from the state and fails/warns on a threshold |

The checkers are why the flow stops by itself on real problems. For example
`Checker.YosysUnmappedCells` fails if `design__instance_unmapped__count > 0`, and
`Checker.LVS` fails if `design__lvs_error__count > 0`.

---

## 4. How artifacts pass between steps: the State

The flow carries one **`State`** object: a dictionary `DesignFormat → file path` plus a
metrics dictionary.
- Each step declares `inputs` and `outputs`. For example `OpenROADStep` has
  `inputs = [ODB]` and `outputs = [ODB, DEF, SDC, NETLIST, POWERED_NETLIST]`.
- When a step finishes, its outputs **replace** those keys in the state. Everything else is
  passed through unchanged.
- The state is saved as `state_out.json` in every step folder. At the end it's copied to
  `runs/pnr_v4/final/` (`final/odb`, `final/def`, `final/gds`, `final/spef/{min,nom,max}`,
  `final/nl`, `final/pnl`, `final/sdf/<corner>`, `final/lib/<corner>`, `final/metrics.json`).

Example: `13-openroad-floorplan/state_in.json` contains only
`nl → 06-yosys-synthesis/ringsec80_top.nl.v`, `json_h` and 3 SDFs from step 12. The floorplan
step reads the netlist and creates the first `odb`. From then on the **OpenDB database
(`.odb`) is the main design view**: each OpenROAD step does `read_db` → modify → `write_db`,
and writes DEF/Verilog/SDC copies for humans and other tools.

| Format | Created by | Consumed by |
|---|---|---|
| `nl` (gate Verilog) | 06 Yosys.Synthesis; re-written by every OpenROAD step | Floorplan (first read), STA, LVS (as `pnl`) |
| `odb` | 13 Floorplan | every OpenROAD/Odb step |
| `def` | every OpenROAD step | Magic/KLayout stream-out, our KLayout renders |
| `sdc` | from `PNR_SDC_FILE`, re-written by each step | STA steps |
| `spef` (min/nom/max) | 54 OpenROAD.RCX | 55 STAPostPNR, our sign-off STA |
| `sdf` / `lib` per corner | 12 / 55 STA steps | gate-level simulation, using the block as a macro |
| `gds` | 57 Magic.StreamOut (primary) and 58 KLayout.StreamOut | 61 XOR (Magic vs KLayout), DRC |
| `mag` / `spice` | Magic steps | 69 Netgen.LVS |
| `lef` | 59 Magic.WriteLEF | instantiating the block in a parent design |

---

## 5. Stage by stage: what ran in `runs/pnr`

Paths shortened: `<ll>` = `.../site-packages/librelane`, `<run>` = `runs/pnr`.
The exact lines are in each step's `COMMANDS` file.

### Stage 2: synthesis and pre-placement STA (steps 01–12)

| # | Step | Command |
|---|---|---|
| 01 | Verilator.Lint | `verilator --lint-only --Wall --Wno-DECLFILENAME --Wno-EOFNEWLINE --top-module ringsec80_top _deps.vlt <rtl...>` |
| 02–04 | Checker.Lint* | metric checks on lint errors/warnings/timing constructs |
| 05 | Yosys.JsonHeader | `yosys -y <ll>/scripts/pyosys/json_header.py` (port list for later steps) |
| 06 | **Yosys.Synthesis** | `yosys -y <ll>/scripts/pyosys/synthesize.py -- --config-in config.json ...`. Not one `synth` command but an explicit Pyosys pass list: `read_verilog -sv` → `proc_*` → `hierarchy -check -top` → `flatten` → `opt`/`fsm`/`wreduce`/`alumacc`/`share`/`memory`/`memory_map` → `techmap` → `abc -fast` (generic) → `dfflibmap -liberty <lib>` → `abc` with `AREA_0.abc` (saved in the step folder) → `setundef`/`splitnets`/`insbuf` → `stat` → `reports/stat.rpt` |
| 07–09 | Checker.YosysUnmappedCells / SynthChecks / NetlistAssignStatements | no unmapped cells, no combinational loops, no `assign` (which PnR can't place) |
| 10 | OpenROAD.CheckSDCFiles | warns if PNR/SIGNOFF SDC are missing |
| 12 | **OpenROAD.STAPrePNR** | `sta -no_splash -exit <ll>/scripts/openroad/sta/corner.tcl`, ×3 corners (`nom_tt/ss/ff`) |

### Stage 3: floorplan (steps 13–27)

| # | Step | Command → key Tcl |
|---|---|---|
| 13 | **OpenROAD.Floorplan** | `openroad … <ll>/scripts/openroad/floorplan.tcl` → `initialize_floorplan -site unithd -utilization 40 -aspect_ratio 1 -core_space 10.88 10.88 5.52 5.52`, routing tracks from the PDK `config.tracks` |
| 14 | OpenROAD.DumpRCValues | `dump_rc.tcl` (layer RC table) |
| 16 | Odb.SetPowerConnections | `openroad -python <ll>/scripts/odbpy/power_utils.py set-power-connections` |
| 18 | OpenROAD.CutRows | `cut_rows.tcl` |
| 19 | **OpenROAD.TapEndcapInsertion** | `tapcell.tcl` → `tapcell -distance 13 -tapcell_master sky130_fd_sc_hd__tapvpwrvgnd_1 -endcap_master sky130_fd_sc_hd__decap_3` |
| 21 | **OpenROAD.GeneratePDN** | `pdn.tcl` → `pdngen` with `pdn_cfg.tcl` (met1 rails, met4/met5 straps from `PDN_*` variables) |
| 26 | **Odb.CustomIOPlacement** | `openroad -python <ll>/scripts/odbpy/io_place.py --config pin_order.cfg …` |
| 15,17,20,22–25,27 | | no-ops here (no macros, obstructions or template) |

### Stage 4: placement + CTS (steps 28–38)

| # | Step | Command → key Tcl |
|---|---|---|
| 28 | **OpenROAD.GlobalPlacement** | `gpl.tcl` → `global_placement -density 0.5 -timing_driven -routability_driven` |
| 29 | Odb.WriteVerilogHeader | power-aware Verilog header |
| 30 | Checker.PowerGridViolations | every cell connected to VPWR/VGND |
| 31 | OpenROAD.STAMidPNR | `sta/corner.tcl` in OpenROAD, default corner, wires from `estimate_parasitics -placement` |
| 32 | **OpenROAD.RepairDesignPostGPL** | `repair_design.tcl` → `buffer_ports`, `repair_design -slew_margin 20 -cap_margin 20`, `repair_tie_fanout` |
| 34 | **OpenROAD.DetailedPlacement** | `dpl.tcl` → `detailed_placement -max_displacement 500 100`, `optimize_mirroring`, `check_placement` |
| 35 | **OpenROAD.CTS** | `cts.tcl` → `clock_tree_synthesis -buf_list {clkbuf_8 clkbuf_4 clkbuf_2} -root_buf clkbuf_16 -sink_clustering_enable`, `repair_clock_nets`, `detailed_placement` |
| 36, 38 | OpenROAD.STAMidPNR | propagated-clock timing |
| 37 | **OpenROAD.ResizerTimingPostCTS** | `rsz_timing_postcts.tcl` → `repair_timing -setup -setup_margin 0.05`, `repair_timing -hold -hold_margin 0.1` |

### Stage 5: routing, extraction, sign-off (steps 39–77 in the final run `pnr_v4`)

Run 1 (`pnr`) had 75 steps. Our config turns on two optional steps (41, 43), so the numbers
after step 40 are shifted by up to 2 compared with run 1.

| # | Step | Command → key Tcl |
|---|---|---|
| 39 | **OpenROAD.GlobalRouting** | `grt.tcl` → `global_route -congestion_iterations 50 -verbose` (capacity reduced by `GRT_ADJUSTMENT 0.3`, congestion not allowed), `estimate_parasitics -global_routing` |
| 40, 48 | OpenROAD.CheckAntennas | `antenna_check.tcl` → `check_antennas` (40: on the global route, 48: on the final wires) |
| 41 | OpenROAD.RepairDesignPostGRT *(enabled by us)* | `repair_design.tcl` with global-route parasitics, `-slew_margin 40 -cap_margin 40` |
| 42 | Odb.DiodesOnPorts | no-op (`DIODE_ON_PORTS = none`) |
| 43 | Odb.HeuristicDiodeInsertion *(enabled by us)* | `openroad -python scripts/odbpy/diodes.py` – a diode on every net longer than `HEURISTIC_ANTENNA_THRESHOLD` (350 µm) |
| 44 | **OpenROAD.RepairAntennas** | sub-steps `1-diodeinsertion` (`repair_antennas -iterations 10`, plus layer-hopping jumpers in GRT) and `2-openroad-checkantennas` |
| 45 | OpenROAD.STAMidPNR | timing with global-route parasitics |
| 46 | **OpenROAD.DetailedRouting** | `drt.tcl` → `detailed_route -bottom_routing_layer met1 -top_routing_layer met5 -droute_end_iter 64 -or_seed 42` on 8 threads (TritonRoute) |
| 47 | Odb.RemoveRoutingObstructions | |
| 49 | Checker.TrDRC | fails if routing DRC ≠ 0 |
| 50–53 | Odb.ReportDisconnectedPins, ReportWireLength + checkers | |
| 54 | **OpenROAD.FillInsertion** | `fill.tcl` → `filler_placement {decap* fill*}` |
| 55 | Odb.CellFrequencyTables | cell-usage tables |
| 56 | **OpenROAD.RCX** | `rcx.tcl` → `extract_parasitics -ext_model_file <rules>`, ×3 (min/nom/max) → SPEF |
| 57 | **OpenROAD.STAPostPNR** | `sta/corner.tcl` × 9 corners (3 PVT × 3 RC) with `read_spef`; writes SDF and LIB per corner |
| 58 | OpenROAD.IRDropReport | `irdrop.tcl` → `analyze_power_grid -net VPWR/VGND` |
| 59 | **Magic.StreamOut** | `magic … scripts/magic/def/mag_gds.tcl` → GDS with the real cell layouts (primary GDS) |
| 60 | KLayout.StreamOut | `klayout -b -r scripts/klayout/stream_out.py` → a second GDS |
| 61 | Magic.WriteLEF | abstract LEF of the block |
| 63–64 | KLayout.XOR + Checker.XOR | the two GDS files must be identical |
| 65, 67 | **Magic.DRC** + Checker.MagicDRC | full sky130 DRC deck in Magic |
| 66, 68 | **KLayout.DRC** + Checker.KLayoutDRC | `klayout -b -r $KLAYOUT_DRC_RUNSET` (PDK sky130 deck) → `drc_violations.klayout.xml/json` |
| 69 | Magic.SpiceExtraction | extract a SPICE netlist from the GDS (`ext2spice`) |
| 70 | Checker.IllegalOverlap | |
| 71–72 | **Netgen.LVS** + Checker.LVS | `netgen -batch source …` → `lvs` of the extracted SPICE vs the powered Verilog netlist, rules `scripts/netgen/setup.tcl` |
| 73–76 | Checker.Setup/Hold/MaxSlew/MaxCap violations | read the STAPostPNR metrics |
| 77 | Misc.ReportManufacturability | summary `manufacturability.rpt` (DRC/LVS/antenna) |

---|---|---|
| 39 | **OpenROAD.GlobalRouting** | `grt.tcl` → `global_route -congestion_iterations 50 -verbose` (capacity reduced by `GRT_ADJUSTMENT 0.3`, congestion not allowed), `estimate_parasitics -global_routing` |
| 40, 46 | OpenROAD.CheckAntennas | `antenna_check.tcl` → `check_antennas` |
| 42 | **OpenROAD.RepairAntennas** | sub-steps `1-diodeinsertion` (`repair_antennas`, plus layer-hopping jumpers in GRT) and `2-openroad-checkantennas` |
| 43 | OpenROAD.STAMidPNR | timing with global-route parasitics |
| 44 | **OpenROAD.DetailedRouting** | `drt.tcl` → `detailed_route -bottom_routing_layer met1 -top_routing_layer met5 -droute_end_iter 64 -or_seed 42` on 8 threads (TritonRoute) |
| 45 | Odb.RemoveRoutingObstructions | |
| 47 | Checker.TrDRC | fails if routing DRC ≠ 0 |
| 48–51 | Odb.ReportDisconnectedPins, ReportWireLength + checkers | |
| 52 | **OpenROAD.FillInsertion** | `fill.tcl` → `filler_placement {decap* fill*}` |
| 53 | Odb.CellFrequencyTables | cell-usage tables |
| 54 | **OpenROAD.RCX** | `rcx.tcl` → `extract_parasitics -ext_model_file <rules>`, ×3 (min/nom/max) → SPEF |
| 55 | **OpenROAD.STAPostPNR** | `sta/corner.tcl` × 9 corners (3 PVT × 3 RC) with `read_spef`; writes SDF and LIB per corner |
| 56 | OpenROAD.IRDropReport | `irdrop.tcl` → `analyze_power_grid -net VPWR/VGND` |
| 57 | **Magic.StreamOut** | `magic … scripts/magic/def/mag_gds.tcl` → GDS with the real cell layouts (primary GDS) |
| 58 | KLayout.StreamOut | `klayout -b -r scripts/klayout/stream_out.py` → a second GDS |
| 59 | Magic.WriteLEF | abstract LEF of the block |
| 61–62 | KLayout.XOR + Checker.XOR | the two GDS files must be identical |
| 63, 65 | **Magic.DRC** + Checker.MagicDRC | full sky130 DRC deck in Magic |
| 64, 66 | **KLayout.DRC** + Checker.KLayoutDRC | `klayout -b -r $KLAYOUT_DRC_RUNSET` (PDK sky130 deck) → `drc_violations.klayout.xml/json` |
| 67 | Magic.SpiceExtraction | extract a SPICE netlist from the GDS (`ext2spice`) |
| 68 | Checker.IllegalOverlap | |
| 69–70 | **Netgen.LVS** + Checker.LVS | `netgen -batch source …` → `lvs` of the extracted SPICE vs the powered Verilog netlist, rules `scripts/netgen/setup.tcl` |
| 71–74 | Checker.Setup/Hold/MaxSlew/MaxCap violations | read the STAPostPNR metrics |
| 75 | Misc.ReportManufacturability | summary `manufacturability.rpt` (DRC/LVS/antenna) |

---

## 6. Where our own scripts plug in

LibreLane's flow is complete. We added scripts only to **see more** of it, not to change it:

| Script | Hooks into | Why |
|---|---|---|
| `scripts/run_flow.sh` | `librelane` CLI | one reproducible command + console log in `logs/` |
| `scripts/sta_stage.tcl` + `run_stage_sta.sh` | reads the step outputs: `06…nl.v`, `34…odb`, `37…odb`, `final/odb` + `final/spef/*` | LibreLane's mid-PnR STA covers only the default corner, and the sign-off STA covers 9 corners. We analyse **all 16** liberty corners at 4 stages (and × 3 RC at sign-off) with one script, so stages are directly comparable |
| `scripts/render_def.py`, `render_gds.py` (from the FSM project) | KLayout in the same image, LEF/DEF map + `.lyp` from the PDK | PNGs of every stage |
| `scripts/collect_pd.py` | every `state_out.json`, `runtime.txt`, report | copies artifacts into the stage folders, writes the CSVs |
| `scripts/plot_pd.py` | the CSVs | comparison plots |

Things that are hooks *inside* LibreLane, and how we would use them:
- **Config overrides per step:** any variable a step declares can be set in `config.json`
  (e.g. `PL_RESIZER_HOLD_SLACK_MARGIN`, `GRT_ADJUSTMENT`, `PDN_VPITCH`).
- **Replacing or removing steps:** `config.json` may contain
  `"meta": {"version": 3, "flow": "Classic", "substituting_steps": {"<Step.Id>": "<Other.Id>" | null}}`
  (`Meta` dataclass in `librelane/config/config.py`). `null` removes a step. A custom step is
  a Python class that subclasses e.g. `OpenROADStep`, returns your Tcl from `get_script_path()`,
  and registers with `@Step.factory.register()`.
- **Python API:** the same flow can be run without the CLI.
  ```python
  from librelane.flows import Flow
  Classic = Flow.factory.get("Classic")
  flow = Classic("config.json", design_dir=".", pdk_root="~/.ciel", pdk="sky130A")
  final_state = flow.start(tag="pnr")
  print(final_state.metrics["timing__setup__ws"])
  ```
  Single steps too: `from librelane.steps import OpenROAD; OpenROAD.CTS(config, state_in=...)`.

---

## 7. Mapping to the project folders

| Folder | LibreLane steps | Plus our analysis |
|---|---|---|
| `02_synthesis_sta/` | 01–12 | 16-corner pre-placement STA |
| `03_floorplan/` | 13–27 | KLayout renders |
| `04_placement/` | 28–38 | 16-corner STA after DPL and after CTS, placement maps |
| `05_routing/` | 39–77 + `final/` | 48-run sign-off STA (16 PVT × 3 RC), DRC/LVS summary, GDS renders |
