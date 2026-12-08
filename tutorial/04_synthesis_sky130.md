# 4. Synthesis in sky130 with LibreLane

Goal: turn `synthesizable_rtl/` into a `sky130_fd_sc_hd` gate netlist, and find the
synthesis settings that give the best area and the best speed.
Full numbers and plots: [results/synth_results/SYNTH_REPORT.md](../results/synth_results/SYNTH_REPORT.md).

## 4.1 Setup (`synth/`)

```
synth/
├── config.json              DESIGN_NAME, VERILOG_FILES, CLOCK_PERIOD 20, SDC files, SYNTH_STRATEGY
├── constraints/impl.sdc     clock + I/O + false paths (used by synthesis and STA)
├── constraints/signoff.sdc
└── scripts/
    ├── run_synth_sweep.sh   15 LibreLane runs
    ├── sta_corner.tcl       OpenSTA script for one netlist at one corner
    ├── run_sta_corners.sh   every netlist × 16 corners
    ├── collect_synth.py     -> results/synth_results/csv/*.csv
    └── plot_synth.py        -> results/synth_results/plots/*.png
```

LibreLane runs in Docker exactly as in the FSM project. Note `--manual-pdk --pdk-root ~/.ciel`:
the shell's `PDK_ROOT` points to an empty folder.

```bash
librelane --docker-no-tty --dockerized --manual-pdk --pdk-root $HOME/.ciel \
          --run-tag syn_area_0_20ns -T OpenROAD.STAPrePNR -c "SYNTH_STRATEGY=AREA 0" config.json
```

`-T OpenROAD.STAPrePNR` stops the flow after pre-layout STA. That gives 12 steps:
lint → Yosys synthesis → unmapped-cell / latch / assign checks → SDC check → STA at 3 corners.

## 4.2 The SDC, line by line

| Line | Why |
|---|---|
| `create_clock -period $period` | period read from `CLOCK_PERIOD`: one source of truth |
| `set_clock_uncertainty 0.25` | jitter + skew margin before a clock tree exists |
| `set_input_delay / set_output_delay = 20 % of period` | the outside world uses part of the cycle |
| `set_false_path -from {uart_rx secure_en}` | **asynchronous inputs**: each goes through a 2-flop synchronizer, so pin → first flop is not a real timing path. Without this, STA reports fake violations |
| `rst_n` keeps its input delay | async reset: recovery/removal on the 4 synchronizer flops is still checked |
| `set_timing_derate ±5 %` | on-chip variation |

## 4.3 What synthesis produced (default AREA 0)

- **14,470 cells, 174,282 µm²** of cell area (about 0.17 mm²; die size comes later in floorplanning).
- **3,267 flip-flops** (`dfxtp_2`) = **40 % of the area**, the same in every strategy.
- 0 latches, 0 unmapped cells, 0 lint errors.
- 453 lint warnings: 446 are `TIMESCALEMOD` from LibreLane's own cell black-box models
  (harmless, see ERROR_LOG #12).

## 4.4 Experiment 1: the 9 synthesis strategies

`SYNTH_STRATEGY` selects an ABC script: `AREA 0–3` optimize for area, `DELAY 0–4` for delay.

![strategy trade-off](../results/synth_results/plots/01_strategy_area_fmax.png)

| | Area | Fmax ss 100°C 1.60 V |
|---|---|---|
| AREA 0 (default) | 174.3 k µm² | 92 MHz |
| AREA 2 (smallest) | 173.0 k (−0.7 %) | 79 MHz |
| AREA 3 (fastest at ss) | 194.6 k (+11.7 %) | 119 MHz (+30 %) |
| DELAY 4 (fastest at tt) | 187.1 k (+7.4 %) | 110 MHz |

**Lessons**
1. The "DELAY" names do not guarantee speed. DELAY 0–3 are bigger *and* slower than AREA 0.
2. AREA 3 and DELAY 4 are fast because they are the only scripts that insert **buffers**
   (769 / 1,961). This design has high-fanout control nets.
3. There is little to gain in area: flops (40 %) and the XOR-heavy S-box/P-layer logic are fixed.

## 4.5 Experiment 2: tighter clock target

AREA 0 and DELAY 0 were rerun at 10, 7 and 5 ns. **All netlists came out bit-identical.**
LibreLane passes `-D <period>` to ABC, but those scripts only use it in `retime`, which
does nothing unless flops are given to ABC (`SYNTH_ABC_DFF`). So for this flow the clock
target does not steer mapping; only power changes, linearly with frequency.

![clock sweep](../results/synth_results/plots/09_clock_sweep.png)

**Lesson:** always check that a knob actually changed something. Here the cell counts
were identical to the last digit.

---
Previous: [3. Verification](03_verification.md) · Next: [5. STA at all corners](05_sta_all_corners.md)
