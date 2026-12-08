# Error log: every error hit in Chipper_RTL_GDS, and its fix

Newest last. "Type" says whether it was a **design** problem (fixed in the RTL),
a **flow** problem (tool setup or constraints) or a **script** bug.

| # | Step | Error (as printed) | Type | Root cause | Fix |
|---|---|---|---|---|---|
| 1 | Yosys read (native) | `present80_ring.sv:99: ERROR: syntax error, unexpected TOK_ID` | design | Yosys' built-in SV reader has no `return` in functions | functions in assignment form (`f = ...;`), per-stage generate loop (I1) |
| 2 | Yosys read (native) | `present80_stage2_nexys4_top.sv:54: ERROR: syntax error ... expecting ',' or '='` | design | `parameter string MEM_FILE` | removed together with the ROM (I7) |
| 3 | Yosys read (slang) | `error: hierarchical reference to unknown module instance 'U_ST' is not allowed` | design | the board top reads `U_ST.K[i]` inside another module | `idle_secret` output port on every ring (I8) |
| 4 | Yosys read (slang) | `error: unsupported operation on a memory variable` | design | the same references, on unpacked arrays (`logic [79:0] K [S]`) | packed arrays (I2) + ports (I8) |
| 5 | cocotb, random power-up | `%Error: present80_ring.sv:257: Assertion failed ... PRE mismatch at stage 0` at t = 0 | design (sim-only) | assertion checked before the first reset, on random register values | assertion armed after the first reset (I4) |
| 6 | run_suite.py | whole run stopped at the first failing configuration | script | cocotb ends a failed simulation with `SystemExit`, which `except Exception` does not catch | `except (Exception, SystemExit)` |
| 7 | run_suite.py | `Failed to import module test_asic_extras: No module named 'test_asic_extras'` | script | the cocotb runner rebuilds `PYTHONPATH` from `sys.path`, so `extra_env` is ignored | insert the folders into `sys.path` |
| 8 | yosys_check.sh | `awk: command not found`, `sed: command not found` | script | the LibreLane image has no awk/sed | container only runs Yosys; Python parses the logs on the host |
| 9 | yosys_check.sh (slang) | simulation-only block (`was_reset`, `$error`) showed up in synthesis | flow | slang does not define `SYNTHESIS`; LibreLane passes `__librelane__` instead | guard with both `` `ifndef SYNTHESIS `` and `` `ifndef __librelane__ `` |
| 10 | make lint | `%Warning-PROCASSINIT: ... 'was_reset'` | design (sim-only) | a simulation-only flag must start at 0 even with random init | local `verilator lint_off PROCASSINIT` |
| 11 | review | 80-bit LFSR taps 80, 79, 77, 47 | design | `scripts/check_lfsr.py`: polynomial **not primitive** | taps 80, 79, 43, 42 (I11) |
| 12 | LibreLane lint | `[Checker.LintWarnings] 453 Lint warnings found` (446 × `TIMESCALEMOD`) | flow (harmless) | LibreLane adds sky130 cell black-box models without `` `timescale `` next to our files that have one | none needed. The other 7 are unused-signal / empty-pin style warnings |
| 13 | sta_corner.tcl | `Error: path end objects do not have a arrival property.` | script | OpenSTA keeps arrival on path *points*, not on the path end | `get_property [lindex [get_property $p points] end] arrival` |
| 14 | sta_stage.tcl (OpenROAD, `STAGE=pre`) | `Error: sta_stage.tcl, 25 ORD-2010` | script | unlike `sta`, `openroad` can't link a Verilog netlist without a technology | `read_lef` the tech LEF + cell LEF before `read_verilog` |
| 15 | collect_pd.py | mid-PnR STA steps copied into `05_routing/`; stage folders 430 MB | script | a name-based step→stage map missed `openroad-stamidpnr*`; Magic `.mag` views and 12 MB STA logs copied whole | stage by position (floorplan / globalplacement / globalrouting boundaries); skip `.mag`; truncate text > 3 MB (head + tail + pointer to the full file) |
| 16 | slew_nets.tcl | `invalid command name "grt::get_net_wire_length"` | script | not exported in this OpenROAD build (2025-06-12) | dropped the wire-length column |
| 17 | PnR run 1 (`pnr`) | `manufacturability.rpt`: **Antenna Failed, 72 nets / 80 pins** (P/R up to 8.35 on met3) | flow | `RepairAntennas` gave up after `GRT_ANTENNA_ITERS = 3` (`GRT-0243 Unable to repair antennas on net with diodes`) | run 2: 10 iterations + heuristic diode insertion → 5 nets |
| 18 | PnR run 1 | `Checker.MaxSlewViolations`: 2,284 at max_ss_100C_1v60 | flow | placement repair used *estimated* wires (+20 % margin); extracted max-RC wires are heavier; flops were downsized to `dfxtp_1` | run 2: post-GRT repair on, margins 30 % |
| 19 | PnR run 2 (`pnr_v2`) | slew got **worse**: 4,208 violations; 420 of 434 violating nets carry diodes | flow | heuristic diode insertion put **7,140** diodes (vs 161) on long nets, *after* the post-GRT repair had run, so nobody re-buffered the extra load | run 3: heuristic insertion off, keep 10 targeted antenna iterations, post-GRT repair margin 40 % |
| 20 | STAMidPNR step 31 | setup −7.3 ns, hold (removal) **−16.9 ns** at tt | not an error | LibreLane's mid-PnR STA propagates the clock *before* CTS: `clk` drives 3,267 flops directly (8.4 pF, 24 ns slew) | none; gone after CTS (step 36: +12.3 / +0.06 ns) |
| 21 | PnR run 3 (`pnr_v3`) | antennas back to **70 nets**; hold WS only +10 ps | flow | without heuristic diodes only `RepairAntennas` remains, and it runs *before* detailed routing, so the router's final long segments are never checked again | run 4: heuristic diodes only on nets > 350 µm (`HEURISTIC_ANTENNA_THRESHOLD`), hold margin 0.15 ns → 58 nets, slew 348, hold +23 ps. Remaining antennas need `Odb.InsertECODiodes` after routing (`05_routing/eco_diodes_suggested.json`) |
| 22 | run_stage_sta.sh | 4 pre-placement reports "without metrics", then old numbers | script (my use) | `... | head -1` closed the pipe: the Docker client died of SIGPIPE but the container kept running, so I read stale reports from run 1 while the new ones were being written | never pipe a long job into `head`; `docker wait <id>`, then check every report is newer than the job start |

## Things that looked like errors but are expected (pre-layout)

| Report | Value | Why it is expected |
|---|---|---|
| max slew violations | ~5,000 | synthesis does not buffer high-fanout nets (`rst`, `fr_l`, FSM state). OpenROAD `repair_design` fixes them during placement |
| max fanout violations | 73 | same nets; the SDC asks for max fanout 10 |
| hold violations at ff_*_1v95 | 3 endpoints, −21 ps | no clock tree yet; CTS + hold repair in PnR add delay buffers |
| setup fails below 1.44 V on ss | e.g. 19.7 MHz at ss_n40C_1v28 | deep low-voltage corners, outside the normal 1.8 V ±10% operating range |
